#!/bin/zsh
# Tests the radian command on a hidden test copy of Radian and pages of its own. Run by make test.
set -uo pipefail
cd "${0:A:h}/.."
scripts/test-copy || exit 1
source scripts/test-env
export RT_BACKGROUND=covered  # agents use it while another app is fullscreen
cp build/Inspect.dylib $RADIANPATCH_HOME/.new && mv -f $RADIANPATCH_HOME/.new $RADIANPATCH_HOME/RadianTweaks.dylib
rm -f $RADIANPATCH_HOME/{safe-mode.plist,cli/RadianControl.sock}
defaults write $RADIANTWEAKS_DOMAIN commandLine -bool YES
$RADIANPATCH_APP/Contents/MacOS/Radian --isolated-profile -showsSidebar '<false/>' >$test/command-line.log 2>&1 & pid=$!
trap 'close_copy $pid; exit 1' INT TERM
for _ in {1..60}; do [[ -S $RADIANPATCH_HOME/cli/RadianControl.sock ]] && break; sleep 0.25; done
python3 -I - $RADIANPATCH_HOME <<'P'
import http.server, json, os, subprocess, sys, threading, time
home, failed, asked = sys.argv[1], 0, []

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def do_GET(self):
        name = self.path.strip('/'); asked.append(name)
        body = f'<!doctype html><title>Title {name}</title><h1>Page {name}</h1><img src="/picture-{name}"><button onclick="document.title=\'pressed\'">Press</button><input aria-label="Name">'.encode()
        self.send_response(200 if name != 'favicon.ico' else 404); self.send_header('Content-Type', 'text/html'); self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)
server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
site = f'http://127.0.0.1:{server.server_port}/'

def radian(*words, code=0, text=None):
    """What the command prints. Its messages too, if it's meant to fail."""
    ran = subprocess.run([home + '/bin/radian', *words], input=text, stdin=None if text else subprocess.DEVNULL, capture_output=True, text=True, timeout=120)
    if ran.returncode != code: raise AssertionError(f'radian {words[0]} ended with {ran.returncode}: {ran.stdout[-300:]}{ran.stderr[-300:]}')
    return ran.stdout + (ran.stderr if code else '')
def tabs(): return {tab['url'].removeprefix(site): tab for tab in json.loads(radian('tabs', '--flat', '--json'))}
def until(check):
    for _ in range(40):
        if check(): return True
        time.sleep(0.1)
    return False
def test(title):
    def run(check):
        global failed
        try: problem = None if check() else 'no'
        except Exception as error: problem = str(error) or repr(error)
        print(f'✗ {title}: {problem}' if problem else f'✓ {title}')
        failed |= problem is not None
    return run

@test('it has help, and knows its own commands')
def _(): return 'radian script' in radian('--help') and 'Did you mean `radian snapshot`' in radian('snapshto', code=1)

@test('a script opens pages, reads them and closes them')
def _():
    said = radian('script', '--close', text=f"return await withTabs(['{site}a', '{site}b'], pages => Promise.all(pages.map(p => p.locator('h1').allTexts())))")
    return 'Page a' in said and 'Page b' in said and until(lambda: not {'a', 'b'} & tabs().keys())

@test('it clicks and types in a tab that isn\'t showing')
def _():
    radian('tabs', 'open', site + 'shown', '--activate')
    opened = radian('open', site + 'c', '--read')
    radian('find', 'role', 'button', 'click', '--name', 'Press'); radian('find', 'label', 'Name', 'fill', 'Someone')
    right = 'pressed' in radian('get', 'title') and 'Someone' in radian('get', 'value', 'input')
    return right and 'Page c' in opened and 'picture-c' in asked and tabs()['shown'].get('active')

@test('--lean leaves out pictures')
def _(): radian('open', site + 'lean', '--lean'); radian('wait', '500'); return 'lean' in asked and 'picture-lean' not in asked

@test('close closes its tab for good')
def _(): radian('close'); return until(lambda: not {'c', 'lean'} & tabs().keys())

@test('it makes folders, and pins, moves and closes tabs')
def _():
    radian('tabs', 'open', site + 'd', site + 'e', site + 'f')
    ids = {url: tab['id'] for url, tab in tabs().items()}
    radian('groups', 'create', ids['d'], ids['e'], '--name', 'Test'); radian('tabs', 'pin', ids['f'])
    group = json.dumps(json.loads(radian('tabs', '--json')))
    pinned = radian('pinned')
    radian('groups', 'rename', 'Test', 'Other'); radian('groups', 'delete', 'Other'); radian('tabs', 'close', ids['f'])
    return '"Test"' in group and 'Test' in pinned and site + 'f' in pinned and until(lambda: not {'d', 'e', 'f'} & tabs().keys())

@test('it says what happens')
def _():
    listen = subprocess.Popen([home + '/bin/radian', 'events', 'tab.opened'], stdout=subprocess.PIPE, text=True)
    lines = []; threading.Thread(target=lambda: lines.extend(iter(listen.stdout.readline, '')), daemon=True).start()
    time.sleep(1); radian('tabs', 'open', site + 'g')
    try: return until(lambda: any(site + 'g' in line for line in lines))
    finally: listen.terminate()

@test('it reads history')
def _(): return until(lambda: 'Title d' in radian('history'))

@test('it runs what\'s in Radian\'s menus')
def _(): before = len(json.loads(radian('windows', '--json'))); radian('run', 'newWindow'); return until(lambda: len(json.loads(radian('windows', '--json'))) == before + 1)

@test('private windows are left out')
def _():
    before = radian('windows', '--json'); radian('run', 'newPrivateWindow'); time.sleep(1)
    return radian('windows', '--json') == before

@test('it refuses what Radian doesn\'t have')
def _(): return 'no folder' in radian('groups', 'close', 'Nothing', code=1) and 'no tab' in radian('tabs', 'close', 'tab-1', code=1)

def apart(on): subprocess.run(['defaults', 'write', os.environ['RADIANTWEAKS_DOMAIN'], 'agentFolder', '-bool', 'YES' if on else 'NO'], check=True); time.sleep(0.5)

@test('kept apart, agents only see tabs they opened, in their own folder')
def _():
    radian('tabs', 'open', site + 'mine', '--activate'); mine = tabs()['mine']['id']
    apart(True)
    hidden = not tabs() and 'no tab' in radian('tabs', 'close', mine, code=1) and 'opened' in radian('here', code=1)
    refused = [radian(*words, code=1) for words in (['history'], ['pinned'], ['run', 'closeTab'])]
    radian('open', site + 'theirs')
    filed = until(lambda: '"Agents"' in radian('tabs') and tabs()['theirs']['pin'] == 'row') and tabs().keys() == {'theirs'}
    targets = radian('cdp', 'Target.getTargets')
    radian('close')
    gone = until(lambda: not tabs())
    apart(False)
    there = tabs()
    return hidden and all('own tabs' in said for said in refused) and filed and 'theirs' in targets and site + 'mine' not in targets and gone and there['mine']['active'] and 'theirs' not in there

if os.path.exists(home + '/bin/radiantweaks'):
    @test('turning the tweak off closes everything')
    def _():
        subprocess.run([home + '/bin/radiantweaks', 'off', 'commandLine'], check=True, capture_output=True)
        left = lambda: [name for name in ('RadianControl.sock', 'Chromium', 'session.json') if os.path.exists(f'{home}/cli/{name}')]
        return until(lambda: not left()) and 'Settings > Tweaks > Agents > Command Line' in radian('tabs', code=2)
sys.exit(failed)
P
failed=$?
close_copy $pid
for key in commandLine agentFolder agentTabs agentFolders; do defaults delete $RADIANTWEAKS_DOMAIN $key 2>/dev/null; done
exit $failed
