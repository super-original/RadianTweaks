#!/bin/zsh
# Checks the Apple Passwords extension cryptography/protocol, page.js isolated protocol,
# and the anonymous-pipe apple-passwords bridge without Radian.
set -euo pipefail
cd "${0:A:h}/.."

# 1. SRP-6a + AES-GCM + AppleHelper protocol test via bun.
build/bun/bun-1.4.5 - <<'JS'
import assert from "node:assert/strict";
import { webcrypto } from "node:crypto";
globalThis.crypto ??= webcrypto;

const sent = [];
const listeners = { msg: [], disc: [] };
let mockCaps = { shouldUseBase64: true, canFillOneTimeCodes: true, secretSessionVersion: 1 };
let mockPin = "482913";
let saveReply = { STATUS: 0 };
let interruptQuery = null;

// RFC 5054 3072-bit prime & generator
const N = BigInt(
  "0x" +
    "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7EDEE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3BE39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF6955817183995497CEA956AE515D2261898FA051015728E5A8AAAC42DAD33170D04507A33A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864D87602733EC86A64521F2B18177B200CBBE117577A615D6C770988C0BAD946E208E24FA074E5AB3143DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF",
);
const G = 5n;
const mod = (a, m) => ((a % m) + m) % m;
const powmod = (b, e, m) => {
  let r = 1n;
  b = mod(b, m);
  while (e > 0n) {
    if (e & 1n) r = mod(r * b, m);
    b = mod(b * b, m);
    e >>= 1n;
  }
  return r;
};
const bi2bytes = (n) => {
  if (n === 0n) return new Uint8Array([0]);
  const a = [];
  while (n > 0n) { a.unshift(Number(n & 0xffn)); n >>= 8n; }
  return new Uint8Array(a);
};
const bytes2bi = (a) => a.reduce((n, b) => (n << 8n) | BigInt(b), 0n);
const pad = (a, len) => {
  if (a.length >= len) return a.slice(a.length - len);
  const out = new Uint8Array(len);
  out.set(a, len - a.length);
  return out;
};
const sha = async (...parts) => {
  const arrs = parts.map((p) => (p instanceof Uint8Array ? p : new TextEncoder().encode(String(p))));
  const out = new Uint8Array(arrs.reduce((s, a) => s + a.length, 0));
  let off = 0;
  for (const a of arrs) { out.set(a, off); off += a.length; }
  return new Uint8Array(await crypto.subtle.digest("SHA-256", out));
};
const b64e = (a) => Buffer.from(a).toString("base64");
const b64d = (s) => new Uint8Array(Buffer.from(s, "base64"));

let srv = null;
const ser = (b, prefix = true) => (mockCaps.shouldUseBase64 ? b64e(b) : (prefix ? "0x" : "") + Buffer.from(b).toString("hex"));
const deser = (s) => (mockCaps.shouldUseBase64 ? b64d(s) : new Uint8Array(Buffer.from(s.replace(/^0x/, ""), "hex")));

globalThis.chrome = {
  runtime: {
    lastError: null,
    connectNative(name) {
      assert.equal(name, "com.apple.passwordmanager");
      listeners.msg = [];
      listeners.disc = [];
      return {
        onMessage: { addListener: (fn) => listeners.msg.push(fn) },
        onDisconnect: { addListener: (fn) => listeners.disc.push(fn) },
        postMessage: (msg) => void handleMock(msg),
        disconnect: () => {},
      };
    },
  },
};

const emit = (m) => listeners.msg.forEach((fn) => fn(m));

async function handleMock(msg) {
  sent.push(msg);
  if (msg.cmd === 14) return emit({ cmd: 14, capabilities: mockCaps });
  if (msg.cmd === 2 && msg.msg.QID === "m0") {
    const pake = JSON.parse(Buffer.from(msg.msg.PAKE, "base64").toString());
    const salt = crypto.getRandomValues(new Uint8Array(16));
    const b = bytes2bi(crypto.getRandomValues(new Uint8Array(32)));
    const x = bytes2bi(await sha(salt, await sha(`${pake.TID}:${mockPin}`)));
    const v = powmod(G, x, N);
    const k = bytes2bi(await sha(bi2bytes(N), pad(bi2bytes(G), 384)));
    const B = mod(k * v + powmod(G, b, N), N);
    srv = { tid: pake.TID, A: deser(pake.A), salt, b, v, B };
    return emit({
      cmd: 2,
      payload: { PAKE: b64e(new TextEncoder().encode(JSON.stringify({ TID: srv.tid, MSG: 1, PROTO: 1, s: ser(salt), B: ser(bi2bytes(B)) }))) },
    });
  }
  if (msg.cmd === 2 && msg.msg.QID === "m2") {
    const pake = JSON.parse(Buffer.from(msg.msg.PAKE, "base64").toString());
    const u = bytes2bi(await sha(pad(srv.A, 384), pad(bi2bytes(srv.B), 384)));
    const S = powmod(mod(bytes2bi(srv.A) * powmod(srv.v, u, N), N), srv.b, N);
    const K = bytes2bi(await sha(bi2bytes(S)));
    const hN = await sha(bi2bytes(N)), hg = await sha(pad(bi2bytes(G), 384));
    const xored = hN.map((v, i) => v ^ hg[i]);
    const expectedM = await sha(xored, await sha(srv.tid), srv.salt, srv.A, bi2bytes(srv.B), pad(bi2bytes(K), 32));
    if (Buffer.compare(Buffer.from(deser(pake.M)), Buffer.from(expectedM)) !== 0) {
      return emit({ cmd: 2, payload: { PAKE: b64e(new TextEncoder().encode(JSON.stringify({ TID: srv.tid, MSG: 3, ErrCode: 1 }))) } });
    }
    srv.key = await crypto.subtle.importKey("raw", pad(bi2bytes(K), 32).slice(0, 16), "AES-GCM", false, ["encrypt", "decrypt"]);
    const hamk = await sha(srv.A, expectedM, pad(bi2bytes(K), 32));
    return emit({
      cmd: 2,
      payload: { PAKE: b64e(new TextEncoder().encode(JSON.stringify({ TID: srv.tid, MSG: 3, ErrCode: 0, HAMK: ser(hamk, false) }))) },
    });
  }
  if (msg.cmd === 4 && interruptQuery) {
    const fn = interruptQuery;
    interruptQuery = null;
    return fn();
  }
  if (msg.cmd === 6 && saveReply === null) return;
  if (msg.cmd === 4 || msg.cmd === 5 || msg.cmd === 6 || msg.cmd === 16 || msg.cmd === 17) {
    const smsg = JSON.parse(msg.payload.SMSG);
    const raw = deser(smsg.SDATA);
    const ivIn = raw.slice(raw.length - 16), ctIn = raw.slice(0, raw.length - 16);
    const pt = JSON.parse(new TextDecoder().decode(await crypto.subtle.decrypt({ name: "AES-GCM", iv: ivIn }, srv.key, ctIn)));
    let respObj = { STATUS: 0 };
    if (msg.cmd === 4) {
      assert.equal(pt.ACT, 5);
      respObj = { STATUS: 0, RequiresUserAuthenticationToFill: true, Entries: [{ USR: "alice@example.com", sites: ["example.com"] }] };
    } else if (msg.cmd === 5) {
      assert.equal(pt.ACT, 2);
      assert.equal(pt.USR, "alice@example.com");
      respObj = { STATUS: 0, Entries: [{ USR: "alice@example.com", PWD: "pw!" }] };
    } else if (msg.cmd === 6) {
      assert.equal(pt.ACT, 4);
      assert.equal(pt.NPWD, "newpw");
      respObj = saveReply;
    } else if (msg.cmd === 16) {
      respObj = { STATUS: 0, RequiresUserAuthenticationToFill: true, Entries: [{ source: "totp", username: "alice@example.com", domain: "example.com" }] };
    } else if (msg.cmd === 17) {
      respObj = { STATUS: 0, Entries: [{ source: "totp", username: "alice@example.com", domain: "example.com", code: "123456" }] };
    }
    const ivOut = crypto.getRandomValues(new Uint8Array(16));
    const ctOut = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv: ivOut }, srv.key, new TextEncoder().encode(JSON.stringify(respObj))));
    const combined = new Uint8Array(ivOut.length + ctOut.length);
    combined.set(ivOut, 0);
    combined.set(ctOut, ivOut.length);
    return emit({ cmd: msg.cmd, payload: { SMSG: JSON.stringify({ TID: srv.tid, SDATA: ser(combined) }) } });
  }
}

const { AppleHelper, State } = await import("./src/passwords/extension/apple.js");

for (const useBase64 of [true, false]) {
  mockCaps = { shouldUseBase64: useBase64, canFillOneTimeCodes: true, secretSessionVersion: 1 };
  const helper = new AppleHelper();
  await helper.connect();
  assert.equal(helper.state, State.NeedsPin);
  await helper.requestChallenge();
  const beforePin = sent.length;
  for (const pin of ["12345", "12345x", "1234567"]) await assert.rejects(() => helper.verifyPin(pin));
  assert.equal(sent.length, beforePin);
  if (!helper.hasChallenge) await helper.requestChallenge();
  await assert.rejects(() => helper.verifyPin("000000"), /Incorrect code/);
  assert.equal(helper.hasChallenge, false);
  await helper.requestChallenge();
  await helper.verifyPin(mockPin);
  assert.equal(helper.state, State.Unlocked);
  const iv = crypto.getRandomValues(new Uint8Array(16));
  const tag = await crypto.subtle.encrypt({ name: "AES-GCM", iv }, srv.key, new Uint8Array());
  await assert.rejects(() => helper.session.decrypt(new Uint8Array([...iv, ...new Uint8Array(tag)])));
  const url = "https://example.com/login";
  const beforeInvalid = sent.length;
  await assert.rejects(() => helper.getLogins(-1, url));
  await assert.rejects(() => helper.getLogins(1, "http://example.com"));
  await assert.rejects(() => helper.getLogins(1, "https://alice@example.com/login"));
  assert.equal(sent.length, beforeInvalid);
  const logins = await helper.getLoginNamesForURL(1, url);
  assert.equal(logins[0].username, "alice@example.com");
  assert.deepEqual(await helper.getLogins(1, url), { logins, requiresAuth: true });
  const cred = await helper.getPasswordForLoginName(1, url, "alice@example.com");
  assert.equal(cred.password, "pw!");
  const otps = await helper.getOneTimeCodes(1, "https://example.com/2fa");
  assert.equal(otps.requiresAuth, true);
  const filledOtp = await helper.readOneTimeCode(1, "https://example.com/2fa", "alice@example.com");
  assert.equal(filledOtp[0].code, "123456");
  const save = () => helper.saveLogin(1, "https://example.com/signup", "bob", "newpw");
  for (const [reply, confirmed] of [[{ STATUS: 0 }, true], [{ STATUS: 3 }, false], [{}, false]]) {
    saveReply = reply;
    assert.deepEqual(await save(), { confirmed });
  }
  const beforeExpired = sent.length;
  await assert.rejects(() => helper.getLogins(1, url, Date.now() - 1), /expired/i);
  assert.equal(sent.length, beforeExpired);

  const savePort = helper.port;
  saveReply = null;
  const realTimeout = globalThis.setTimeout;
  let sawSaveTimer = false;
  globalThis.setTimeout = (fn, ms, ...args) => {
    if (ms === 3000) { sawSaveTimer = true; return realTimeout(fn, 0, ...args); }
    return realTimeout(fn, ms, ...args);
  };
  try {
    assert.deepEqual(await save(), { confirmed: false });
    assert.equal(sawSaveTimer, true);
  } finally {
    globalThis.setTimeout = realTimeout;
  }
  assert.equal(helper.port, savePort);
  assert.equal(helper.ready, true);

  for (const interrupt of [() => emit({ cmd: 9 }), () => emit({ cmd: 10 }), () => helper.lock()]) {
    if (!helper.ready) {
      await helper.requestChallenge();
      await helper.verifyPin(mockPin);
    }
    interruptQuery = interrupt;
    await assert.rejects(() => helper.getLogins(1, url));
    assert.equal(helper.state, State.NeedsPin);
    assert.equal(helper.ready, false);
  }
  helper.cancelChallenge();
  await helper.requestChallenge();
  await helper.verifyPin(mockPin);
  interruptQuery = () => emit({ cmd: "invalid" });
  await assert.rejects(() => helper.getLogins(1, url), /invalid helper response/i);
  assert.equal(helper.port, undefined);
  assert.equal(helper.state, State.Disconnected);

  // Generic helper exit must stay Disconnected so unlock can retry, not permanent NoHelper.
  await helper.connect();
  globalThis.chrome.runtime.lastError = { message: "Native host has exited." };
  listeners.disc.forEach((fn) => fn());
  globalThis.chrome.runtime.lastError = null;
  assert.equal(helper.state, State.Disconnected);
}
console.log("✓ SRP-6a + AES-GCM + AppleHelper protocol checks (base64 & hex)");
JS

# 2. page.js native-popover protocol checks (no DOM menu or credential lists in page).
build/bun/bun-1.4.5 - <<'JS'
import assert from "node:assert/strict";
import fs from "node:fs";

const listeners = new Map();
const addEventListener = (type, fn) => {
  if (!listeners.has(type)) listeners.set(type, []);
  listeners.get(type).push(fn);
};
const removeEventListener = (type, fn) => {
  const list = listeners.get(type);
  if (list) listeners.set(type, list.filter((f) => f !== fn));
};
const dispatchEvent = (ev) => {
  for (const fn of [...(listeners.get(ev.type) || [])]) fn(ev);
};

class Node {}
class Element extends Node {
  constructor(tag = "div") {
    super();
    this.tagName = tag.toUpperCase();
    this.children = [];
    this.attrs = {};
    this.style = { setProperty(k, v) { this[k] = v; } };
    this.isConnected = true;
    this.parentElement = null;
  }
  append(...nodes) {
    for (const n of nodes) {
      if (n && typeof n === "object") n.parentElement = this;
      this.children.push(n);
    }
  }
  contains(other) {
    if (other === this) return true;
    return this.children.some((c) => c instanceof Element && c.contains(other));
  }
  setAttribute(k, v) { this.attrs[k] = String(v); }
  getAttribute(k) { return this.attrs[k] ?? null; }
  addEventListener() {}
  dispatchEvent(ev) {
    dispatchEvent(Object.assign(ev, { target: this, composedPath: () => [this] }));
  }
  closest(sel) { return sel === "form" ? this.form || null : null; }
  getBoundingClientRect() { return { left: 20, top: 40, right: 240, bottom: 72, width: 220, height: 32 }; }
  querySelectorAll(sel) {
    const out = [];
    const walk = (n) => {
      for (const c of n.children) {
        if (!(c instanceof Element)) continue;
        if (sel === "input" && c.tagName === "INPUT") out.push(c);
        else if (sel === 'input[type="password"]' && c.tagName === "INPUT" && c.type === "password") out.push(c);
        else if (sel.includes("button") && (c.tagName === "BUTTON" || (c.tagName === "INPUT" && c.type === "submit"))) out.push(c);
        walk(c);
      }
    };
    walk(this);
    return out;
  }
}
class HTMLInputElement extends Element {
  constructor(attrs = {}) {
    super("input");
    this.attrs = { ...attrs };
    this.type = attrs.type || "text";
    this.name = attrs.name || "";
    this.id = attrs.id || "";
    this.placeholder = attrs.placeholder || "";
    this.inputMode = attrs.inputmode || "";
    this._value = "";
    this.disabled = false;
    this.readOnly = false;
    this.form = null;
  }
  get value() { return this._value; }
  set value(v) { this._value = String(v); }
  focus() {
    globalThis.document.activeElement = this;
    dispatchEvent({ type: "focusin", target: this, composedPath: () => [this] });
  }
}

const docEl = new Element("html");
let customStyleOverride = null;
Object.assign(globalThis, {
  window: globalThis,
  isSecureContext: true,
  location: { protocol: "https:", hostname: "example.com", pathname: "/login" },
  innerWidth: 1280,
  innerHeight: 800,
  Node,
  Element,
  HTMLInputElement,
  Event: class { constructor(t, o = {}) { this.type = t; Object.assign(this, o); } },
  getComputedStyle: (el) => customStyleOverride?.(el) || ({
    display: "block", visibility: "visible", opacity: "1", pointerEvents: "auto",
  }),
  addEventListener,
  removeEventListener,
  dispatchEvent,
  document: {
    addEventListener,
    removeEventListener,
    visibilityState: "visible",
    hidden: false,
    documentElement: docEl,
    body: docEl,
    activeElement: null,
    hasFocus: () => true,
    querySelectorAll: (sel) => docEl.querySelectorAll(sel),
    getElementById: () => null,
    createElement: (tag) => new Element(tag),
  },
});

const messages = [];
const replyHandlers = new Map();
const install = (0, eval)(fs.readFileSync("src/dylib/Patches/Passwords/page.js", "utf8"));
install((raw) => messages.push(JSON.parse(raw)), (id, fn) => {
  if (fn) replyHandlers.set(id, fn);
  else replyHandlers.delete(id);
});

const press = (field, key) => {
  let prevented = false;
  dispatchEvent({ type: "keydown", isTrusted: true, key, target: field, composedPath: () => [field], preventDefault() { prevented = true; }, stopPropagation() {} });
  return prevented;
};
const typeInto = (field, value) => {
  field.value = value;
  field.dispatchEvent(new Event("input", { isTrusted: true }));
};
const makeForm = (title, ...fields) => {
  const form = new Element("form");
  const button = new Element("button");
  button.textContent = title;
  button.type = "submit";
  for (const field of fields) field.form = form;
  form.append(...fields, button);
  docEl.append(form);
  return form;
};

// Search field must be ignored
const searchBox = new HTMLInputElement({ type: "search", placeholder: "Search" });
docEl.append(searchBox);
searchBox.focus();
assert.equal(messages.length, 0);

// Concealed field must be ignored
const hiddenWrap = new Element("div");
const hiddenUser = new HTMLInputElement({ autocomplete: "username" });
hiddenWrap.append(hiddenUser);
docEl.append(hiddenWrap);
customStyleOverride = (el) => el === hiddenWrap ? { display: "block", visibility: "visible", opacity: "0.2" } : null;
hiddenUser.focus();
assert.equal(messages.length, 0);
customStyleOverride = null;

// Login focus reports geometry & no DOM nodes are created
const beforeNodes = docEl.children.length;
const user = new HTMLInputElement({ autocomplete: "username" });
const pw = new HTMLInputElement({ type: "password", autocomplete: "current-password" });
const loginForm = makeForm("Log In", user, pw);
const afterFormNodes = docEl.children.length;
user.focus();
assert.equal(docEl.children.length, afterFormNodes);
const focusMsg = messages.at(-1);
assert.equal(focusMsg.kind, "focus");
assert.equal(focusMsg.field, "username");
assert.equal(focusMsg.hasPasswordField, true);
assert.equal(focusMsg.rect.width, 220);

// Enter does not preventDefault when native panel is closed; ArrowDown re-requests focus with force=true
assert.equal(press(user, "Enter"), false);
assert.equal(press(user, "ArrowDown"), true);
assert.equal(messages.at(-1).kind, "focus");
assert.equal(messages.at(-1).force, true);
replyHandlers.get("__panel")({ open: true, hasSelection: false });
assert.equal(press(user, "ArrowDown"), true);
assert.equal(messages.at(-1).kind, "key");
assert.equal(messages.at(-1).key, "ArrowDown");
assert.equal(press(user, "Enter"), false);
replyHandlers.get("__panel")({ open: true, hasSelection: true });
assert.equal(press(user, "Enter"), true);
assert.equal(messages.at(-1).key, "Enter");

// Matching inputVersion fills username + password
replyHandlers.get("__fill")({ kind: "password", fieldId: focusMsg.fieldId, username: "a@b.c", password: "pw!", inputVersion: focusMsg.inputVersion });
assert.equal(user.value, "a@b.c");
assert.equal(pw.value, "pw!");

// Stale inputVersion after trusted user edit must NOT overwrite
typeInto(user, "");
typeInto(pw, "");
user.focus();
const staleFocus = messages.at(-1);
assert.equal(staleFocus.kind, "focus");
typeInto(user, "typed-by-user");
replyHandlers.get("__fill")({ kind: "password", fieldId: staleFocus.fieldId, username: "a@b.c", password: "pw!", inputVersion: staleFocus.inputVersion });
assert.equal(user.value, "typed-by-user");
assert.equal(pw.value, "");

// Untrusted submit must NOT save; trusted submit with changed password saves
typeInto(pw, "new-secret");
const beforeSubmit = messages.filter((m) => m.kind === "save").length;
dispatchEvent({ type: "submit", target: loginForm, isTrusted: false });
assert.equal(messages.filter((m) => m.kind === "save").length, beforeSubmit);
dispatchEvent({ type: "submit", target: loginForm, isTrusted: true });
const saved = messages.filter((m) => m.kind === "save");
assert.equal(saved.length, beforeSubmit + 1);
assert.equal(saved.at(-1).password, "new-secret");

// Registration form marks password fields as new-password and refuses existing password fills
const regUser = new HTMLInputElement({ type: "email" });
const regPw = new HTMLInputElement({ type: "password", "aria-label": "New Password" });
const regConfirm = new HTMLInputElement({ type: "password", "aria-label": "Confirm Password" });
makeForm("Sign Up", regUser, regPw, regConfirm);
regUser.focus();
const regMsg = messages.at(-1);
assert.equal(regMsg.hasPasswordField, false);
replyHandlers.get("__fill")({ kind: "password", fieldId: regMsg.fieldId, username: "a@b.c", password: "old", inputVersion: regMsg.inputVersion });
assert.equal(regPw.value, "");
assert.equal(regConfirm.value, "");
regPw.focus();
assert.equal(messages.at(-1).isNewPassword, true);

// Change password mismatched confirmation does NOT save; matching saves new password
const oldPw = new HTMLInputElement({ type: "password", autocomplete: "current-password" });
const changedPw = new HTMLInputElement({ type: "password", "aria-label": "New Password" });
const confirmPw = new HTMLInputElement({ type: "password", "aria-label": "Confirm Password" });
const changeUser = new HTMLInputElement({ autocomplete: "username" });
const changeForm = makeForm("Change Password", changeUser, oldPw, changedPw, confirmPw);
changeUser.value = "a@b.c";
typeInto(oldPw, "old-secret");
typeInto(changedPw, "changed-secret");
typeInto(confirmPw, "mismatch");
const beforeChange = messages.filter((m) => m.kind === "save").length;
dispatchEvent({ type: "submit", target: changeForm, isTrusted: true });
assert.equal(messages.filter((m) => m.kind === "save").length, beforeChange);
typeInto(confirmPw, "changed-secret");
dispatchEvent({ type: "submit", target: changeForm, isTrusted: true });
assert.equal(messages.filter((m) => m.kind === "save").at(-1).password, "changed-secret");

// 6-box OTP widget fill
const otpWrap = new Element("div");
const boxes = Array.from({ length: 6 }, () => new HTMLInputElement({ maxlength: "1", inputmode: "numeric" }));
otpWrap.append(...boxes);
docEl.append(otpWrap);
boxes[0].focus();
const otpFocus = messages.at(-1);
assert.equal(otpFocus.field, "otp");
replyHandlers.get("__fill")({ kind: "otp", fieldId: otpFocus.fieldId, code: "918273", inputVersion: otpFocus.inputVersion });
assert.equal(boxes.map((b) => b.value).join(""), "918273");

// __state disables & re-enables cleanly on the same document
replyHandlers.get("__state")({ enabled: false });
const countOff = messages.length;
const u2 = new HTMLInputElement({ autocomplete: "username" });
docEl.append(u2);
u2.focus();
assert.equal(messages.length, countOff);
replyHandlers.get("__state")({ enabled: true });
u2.focus();
assert.equal(messages.at(-1).kind, "focus");

// Masked OTP field must classify as otp, never pair/save as password
const maskedOtp = new HTMLInputElement({ type: "password", autocomplete: "one-time-code" });
const maskedOtpForm = makeForm("Verify", maskedOtp);
maskedOtp.focus();
assert.equal(messages.at(-1).field, "otp");
typeInto(maskedOtp, "654321");
const beforeMaskedOtpSave = messages.filter((m) => m.kind === "save").length;
dispatchEvent({ type: "submit", target: maskedOtpForm, isTrusted: true });
assert.equal(messages.filter((m) => m.kind === "save").length, beforeMaskedOtpSave);

// Email input with "Email address" placeholder must still be saved as username
const addrEmail = new HTMLInputElement({ type: "email", autocomplete: "username", placeholder: "Email address" });
const addrPw = new HTMLInputElement({ type: "password", autocomplete: "current-password" });
const addrForm = makeForm("Sign In", addrEmail, addrPw);
addrEmail.value = "person@example.com";
typeInto(addrPw, "hunter22");
dispatchEvent({ type: "submit", target: addrForm, isTrusted: true });
assert.equal(messages.filter((m) => m.kind === "save").at(-1).username, "person@example.com");

// Focusing a non-login field must dismiss WITH the previous fieldId before clearing it
const reopenUser = new HTMLInputElement({ autocomplete: "username" });
const reopenPw = new HTMLInputElement({ type: "password", autocomplete: "current-password" });
makeForm("Log In", reopenUser, reopenPw);
reopenUser.focus();
const prevFieldId = messages.at(-1).fieldId;
searchBox.focus();
assert.equal(messages.at(-1).kind, "dismiss");
assert.equal(messages.at(-1).fieldId, prevFieldId);

// Trusted click on already-focused field after dismissal reopens panel; __refresh re-emits focus
reopenUser.focus();
const clickFieldId = messages.at(-1).fieldId;
dispatchEvent({ type: "scroll", target: document });
assert.equal(messages.at(-1).kind, "dismiss");
const afterScroll = messages.length;
dispatchEvent({ type: "scroll", target: document });
assert.equal(messages.length, afterScroll);
dispatchEvent({ type: "click", isTrusted: true, target: reopenUser, composedPath: () => [reopenUser] });
assert.equal(messages.at(-1).kind, "focus");
assert.equal(messages.at(-1).fieldId, clickFieldId);
replyHandlers.get("__refresh")({ fieldId: clickFieldId, force: true });
assert.equal(messages.at(-1).kind, "focus");
assert.equal(messages.at(-1).fieldId, clickFieldId);

// visualViewport offsets and size adjust reported geometry (pinch zoom)
globalThis.visualViewport = { offsetLeft: 10, offsetTop: 15, width: 640, height: 400, addEventListener() {} };
reopenUser.focus();
assert.equal(messages.at(-1).rect.x, 10);
assert.equal(messages.at(-1).rect.y, 25);
assert.deepEqual(messages.at(-1).viewport, { width: 640, height: 400 });
delete globalThis.visualViewport;

// visibilitychange -> hidden sends dismiss
document.visibilityState = "hidden";
dispatchEvent({ type: "visibilitychange", target: document });
assert.equal(messages.at(-1).kind, "dismiss");

console.log("✓ page.js native-popover protocol, classification, stale-edit, OTP, and save checks");
JS

# 3. The real thing, with a browser that's installed. Apple's helper answers before it's unlocked. GitHub's machines have none set up.
[[ -z ${CI:-} ]] || exit 0
python3 -I - $PWD/build/apple-passwords <<'PY'
import json, subprocess, sys, tempfile, threading

helper = sys.argv[1]
assert subprocess.run([helper, "--bridge"], capture_output=True, timeout=5).returncode == 2

with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as folder:
    bridge = subprocess.Popen([helper, "--bridge", folder + "/passwords"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    giving_up = threading.Timer(60, bridge.kill)
    giving_up.start()
    said = []

    def answer(to):
        for line in iter(bridge.stdout.readline, b""):
            said.append(json.loads(line))
            if to(said[-1]): return said[-1]
        sys.exit(f"✗ apple-passwords stopped: {said}")

    if "missing" in answer(lambda each: "ready" in each or "missing" in each):
        print("? no browser that Apple has approved is installed, so the bridge wasn't tested")
        sys.exit()
    def ask(line):
        bridge.stdin.write(line + b"\n")
        bridge.stdin.flush()
    ask(b'{"id": 1, "action": "status"}')
    status = answer(lambda each: each.get("id") == 1)
    assert status["ok"] and status["state"] == "needs_pin" and "capabilities" in status, status
    ask(b'{"id": 2, "action": "nope"}')
    assert answer(lambda each: each.get("id") == 2)["ok"] is False
    ask(b"{not-json}")
    assert answer(lambda each: "id" not in each and "event" not in each)["ok"] is False
    bridge.stdin.close()
    assert bridge.wait(timeout=10) == 0
    giving_up.cancel()
print("✓ a hidden browser gets an answer from Apple's helper")
PY
