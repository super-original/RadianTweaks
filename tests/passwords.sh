#!/bin/zsh
# Tests that pages reach the passwords tweak in the test copy of Radian, alongside passkeys,
# with a stand-in for apple-passwords. Run by make test.
# Pass --idle to also wait for a real minute and check shutdown and restart.
set -uo pipefail
cd "${0:A:h}/.."
scripts/test-copy || exit 1
source scripts/test-env
rm -f $RADIANPATCH_HOME/safe-mode.plist $RADIANPATCH_HOME/cli/RadianControl.sock

# This one can press a real Return, which programs can't.
make -s build/Inspect.dylib || exit 1
cp build/Inspect.dylib $RADIANPATCH_HOME/.new && mv -f $RADIANPATCH_HOME/.new $RADIANPATCH_HOME/RadianTweaks.dylib
export RADIANTWEAKS_APPLE_PASSWORDS=$test/apple-passwords
cleanup() {
  rm -f $RADIANTWEAKS_APPLE_PASSWORDS
  defaults delete $RADIANTWEAKS_DOMAIN passwordsAutoCode 2>/dev/null || true
  defaults delete $RADIANTWEAKS_DOMAIN passwordsIdle 2>/dev/null || true
  defaults delete $RADIANTWEAKS_DOMAIN passwords 2>/dev/null || true
  defaults delete $RADIANTWEAKS_DOMAIN passkeys 2>/dev/null || true
  defaults delete $RADIANTWEAKS_DOMAIN commandLine 2>/dev/null || true
  rm -rf $RADIANPATCH_HOME/passwords
}
trap cleanup EXIT

defaults write $RADIANTWEAKS_DOMAIN passwords -bool YES
defaults write $RADIANTWEAKS_DOMAIN passwordsIdle -bool $([[ ${1:-} == --idle ]] && echo YES || echo NO)
defaults write $RADIANTWEAKS_DOMAIN passwordsAutoCode -bool NO
defaults write $RADIANTWEAKS_DOMAIN passkeys -bool YES
defaults write $RADIANTWEAKS_DOMAIN commandLine -bool YES

saved_file=$test/passwords-saved.json
rm -f $saved_file
cat >$RADIANTWEAKS_APPLE_PASSWORDS <<S
#!/usr/bin/env python3
import json, os, sys

assert len(sys.argv) == 3 and sys.argv[1] == "--bridge"
with open(os.path.join(sys.argv[2], "test.pid"), "w") as out:
    print(os.getpid(), file=out)
state = "needs_pin"

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

send({"ready": True})
send({"event": "state", "state": state})

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    mid, action = msg.get("id"), msg.get("action")
    if action == "status":
        send({"id": mid, "ok": True, "state": state})
    elif action == "requestChallenge":
        state = "unlocked"
        send({"event": "state", "state": state})
        send({"id": mid, "ok": True, "state": state})
    elif action == "getLogins":
        send({"id": mid, "ok": True, "requiresAuth": False, "logins": [{"username": "alice@example.com", "sites": ["localhost"]}]})
    elif action == "getPassword":
        send({"id": mid, "ok": True, "credential": {"username": "alice@example.com", "password": "s3cr3t-password", "sites": ["localhost"]}})
    elif action == "getOneTimeCodes":
        send({"id": mid, "ok": True, "entries": [{"source": "totp", "username": "alice@example.com", "domain": "localhost", "code": ""}], "requiresAuth": True})
    elif action == "readOneTimeCode":
        send({"id": mid, "ok": True, "entries": [{"source": "totp", "username": "alice@example.com", "domain": "localhost", "code": "654321"}]})
    elif action == "launchPasswordsApp":
        send({"id": mid, "ok": True})
    elif action == "saveLogin":
        with open("$saved_file", "w") as out:
            json.dump({"url": msg.get("url"), "username": msg.get("username"), "password": msg.get("password")}, out)
        send({"id": mid, "ok": True, "confirmed": True})
    elif action == "lock":
        state = "needs_pin"
        send({"id": mid, "ok": True, "state": state})
    else:
        send({"id": mid, "ok": False, "error": f"unknown {action}"})
S
chmod +x $RADIANTWEAKS_APPLE_PASSWORDS

python3 -I - $RADIANPATCH_APP $RADIANPATCH_HOME $test/passwords.log $saved_file "${1:-}" <<'P'
import http.server, json, os, subprocess, sys, threading, time

app, home, log_path, saved_file = sys.argv[1:5]

page = b'''<!doctype html><title>Passwords</title><script>
const say = (text) => fetch('/say', { method: 'POST', body: text, keepalive: true });
addEventListener('pageshow', async () => {
  let reads = 0;
  console.debug(Object.defineProperty(new Error(), 'name', { get() { reads++; return 'Error'; } }));
  await say('hidden ' + (reads > 1 ? 'it can' : 'ok'));

  const passkeyReady = await PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable();
  await say('coexist ' + (passkeyReady ? 'ok' : 'passkeys missing'));
  await say('loaded ok');
});
</script>
<form id="login-form">
  <input id="user" aria-label="Login Username" type="text" autocomplete="username">
  <input id="pw" aria-label="Login Password" type="password" autocomplete="current-password">
</form>
<form id="two-step-form">
  <input id="email" aria-label="Step Email" type="email" autocomplete="username">
</form>
<div id="otp-wrap">
  <input id="otp0" aria-label="OTP 1" maxlength="1" inputmode="numeric"><input maxlength="1" inputmode="numeric"><input maxlength="1" inputmode="numeric">
  <input maxlength="1" inputmode="numeric"><input maxlength="1" inputmode="numeric"><input maxlength="1" inputmode="numeric">
</div>
<form id="save-form" onsubmit="event.preventDefault(); say('submitted ok')">
  <input id="save-user" aria-label="Save Username" type="text" autocomplete="username">
  <input id="save-pw" aria-label="Save Password" type="password" autocomplete="new-password">
  <button type="submit">Save Login</button>
</form>'''

said, events = {}, {k: threading.Event() for k in ('loaded', 'submitted')}
class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def answer(self, body=b''):
        self.send_response(200); self.send_header('Content-Type', 'text/html'); self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)
    def do_GET(self):
        self.answer(page)
    def do_POST(self):
        name, _, result = self.rfile.read(int(self.headers['Content-Length'])).decode().partition(' ')
        said[name] = result
        self.answer()
        if name in events: events[name].set()

server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()

radian = subprocess.Popen([app + '/Contents/MacOS/Radian', '--isolated-profile'], stdout=open(log_path, 'w'), stderr=subprocess.STDOUT)
print(radian.pid, file=open(log_path + '.pid', 'w'))
def rcli(*args):
    return subprocess.run([home + '/bin/radian', *args], capture_output=True, text=True, timeout=30)
def press_return():
    subprocess.run(['notifyutil', '-p', 'com.radiantweaks.test.return'], stdout=subprocess.DEVNULL)
for _ in range(80):
    if os.path.exists(os.path.join(home, 'cli', 'RadianControl.sock')): break
    time.sleep(0.25)
opened = rcli('tabs', 'open', f'http://localhost:{server.server_port}/login', '--activate')
if opened.returncode: print(opened.stdout, opened.stderr)

if events['loaded'].wait(25):
    rcli('here')
    # Verify synthetic JS keydown cannot trigger autofill
    rcli('click', '#user')
    time.sleep(0.3)
    rcli('eval', "dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }))")
    time.sleep(0.3)
    # Return unlocks, but one from a program doesn't fill, because the program could then read the password
    press_return()
    time.sleep(1.2)
    rcli('press', 'Enter')
    time.sleep(0.5)
    stolen = json.loads(rcli('--json', 'eval', 'document.getElementById("pw").value').stdout)['data']['result']
    said['program'] = 'ok' if stolen == '' else 'it filled ' + stolen
    press_return()
    time.sleep(0.7)
    vals = json.loads(rcli('--json', 'eval', '[document.getElementById("user").value, document.getElementById("pw").value]').stdout)['data']['result']
    said['autofill'] = 'ok' if vals == ['alice@example.com', 's3cr3t-password'] else str(vals)
    # Confirm no DOM popover was injected into the page
    pop_count = json.loads(rcli('--json', 'eval', 'document.querySelectorAll("[popover]").length').stdout)['data']['result']
    said['nodom'] = 'ok' if pop_count == 0 else str(pop_count)

    # Two-step login fills only username
    rcli('click', '#email')
    time.sleep(0.3)
    press_return()
    time.sleep(0.6)
    email_val = json.loads(rcli('--json', 'eval', 'document.getElementById("email").value').stdout)['data']['result']
    said['twostep'] = 'ok' if email_val == 'alice@example.com' else str(email_val)

    # Six-box OTP widget
    rcli('click', '#otp0')
    time.sleep(0.3)
    press_return()
    time.sleep(0.5)
    otp_val = json.loads(rcli('--json', 'eval', 'Array.from(document.querySelectorAll("#otp-wrap input")).map(b => b.value).join("")').stdout)['data']['result']
    said['otp'] = 'ok' if otp_val == '654321' else str(otp_val)

    # Save password on submit
    rcli('find', 'label', 'Save Username', 'fill', 'newuser@example.com')
    rcli('find', 'label', 'Save Password', 'fill', 'newpass99')
    rcli('find', 'role', 'button', 'click', '--name', 'Save Login')
    events['submitted'].wait(10)
    for _ in range(30):
        if os.path.exists(saved_file): break
        time.sleep(0.1)
    if os.path.exists(saved_file):
        data = json.load(open(saved_file))
        said['save'] = 'ok' if data.get('username') == 'newuser@example.com' and data.get('password') == 'newpass99' else str(data)

if sys.argv[5] == '--idle' and said.get('save') == 'ok':
    def helper_pid():
        with open(os.path.join(home, 'passwords', 'test.pid')) as f:
            return int(f.read())

    pid = helper_pid()
    start = time.monotonic()
    while time.monotonic() - start < 70:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            break
        time.sleep(0.2)
    elapsed = time.monotonic() - start
    said['idle'] = 'ok' if 59 <= elapsed < 70 else f'waited {elapsed:.1f}s'
    rcli('eval', 'document.getElementById("login-form").reset()')
    rcli('click', '#user')
    time.sleep(0.5)
    dormant = helper_pid() == pid
    press_return()
    time.sleep(1.2)
    said['restart'] = 'ok' if dormant and helper_pid() != pid else 'unexpected helper lifetime'

failed = 0
for name, title in {
    'hidden': "a page can't tell that Radian listens to it",
    'coexist': 'passwords and passkeys run together',
    'autofill': 'a page unlocks and autofills username and password',
    'program': "a program can't fill a password",
    'nodom': 'no popover DOM enters the page',
    'twostep': 'a two-step login fills only the username',
    'otp': 'a verification code fills a six-box widget',
    'save': 'typing a new password and submitting saves it',
    **({'idle': 'the helper quits one minute after the last use',
        'restart': 'only choosing Passwords starts a new helper'} if sys.argv[5] == '--idle' else {}),
}.items():
    result = said.get(name, 'no answer')
    print(f'✓ {title}' if result == 'ok' else f'✗ {title}: {result}')
    failed |= result != 'ok'
sys.exit(failed)
P
failed=$?
close_copy $(<$test/passwords.log.pid); rm -f $test/passwords.log.pid $saved_file
exit $failed
