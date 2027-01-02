const assert = require('node:assert/strict');
const vm = require('node:vm');
const script = require('node:fs').readFileSync('src/dylib/Patches/SearchRouter/submit.js', 'utf8');
const url = 'https://chatgpt.com/?rt=test', prompt = 'why + 日本?';

function page(href = url, provider = 'chat') {
    let time = 0, observer, next = 0;
    const timers = new Map(), listeners = {};
    const result = { search: true, instant: true, clicks: 0, copies: 0, text: '', profile: 'Test', disabled: false };
    const node = { getClientRects: () => [1], getAttribute: () => null };
    const profile = { ...node, get textContent() { return result.profile; } };
    profile.ariaLabel = 'Google Account Test';
    const send = { ...node, get disabled() { return result.disabled; }, click() { result.clicks++; } };
    const picker = { ...node, get innerText() { return result.instant ? 'Instant' : 'Thinking'; }, dispatchEvent() {} };
    const tools = { ...node, click() { result.open = true; observer(); } };
    const item = { ...node, innerText: provider === 'gemini' ? 'Search Google' : 'Web search', click() { result.search = true; observer(); } };
    const scope = { querySelector(s) {
        if (s.includes('attachment')) return result.attachment;
        if (s.includes('Select ChatGPT model')) return picker;
        if (s.includes('Deselect')) return result.search;
        return tools;
    }, querySelectorAll: () => [send] };
    const editor = { ...node, isContentEditable: true, get innerText() { return result.text; },
        focus() {}, closest: () => scope, querySelector: () => result.search ? {innerText:'Web search'} : null };
    const location = new URL(href);
    const window = { addEventListener(name, fn, {signal}) { listeners[name] = () => !signal.aborted && fn({isTrusted:true}); } };
    window.navigation = {addEventListener: window.addEventListener};
    const context = {
        window, top: window, location, history: { replaceState() { location.href = location.origin + location.pathname; } },
        getSelection: () => ({removeAllRanges(){}, addRange(){}}), AbortController, KeyboardEvent: class {}, HTMLTextAreaElement: class {}, performance: { now: () => time },
        MutationObserver: class { observe() {} constructor(fn) { observer = fn; } disconnect() { observer = null; } },
        setTimeout(fn, ms) { timers.set(++next, {fn, at: time + ms}); return next; },
        clearTimeout(id) { timers.delete(id); },
        document: { ...window, body: { append() { result.copies++; } }, createElement: () => ({style:{},remove(){}}),
            createRange: () => ({selectNodeContents(){},collapse(){}}),
            querySelector: s => s.includes('Google Account') ? profile : s.includes('add-menu-web-search') ? item : result.busy, execCommand(cmd, _, text) { result.text = text; },
            querySelectorAll: s => s === 'button' || s.includes('menuitemcheckbox') ? [item] : s.includes('profile') || s.includes('user-menu') ? [profile] : result.two ? [editor,editor] : [editor] }
    };
    const start = vm.runInNewContext('(' + script + ')', context);
    result.start = () => start(provider === 'chat' ? url : href, prompt);
    result.event = name => listeners[name]();
    result.change = () => observer?.();
    result.tick = ms => {
        const until = time + ms;
        for (;;) {
            const job = [...timers].sort((a,b) => a[1].at - b[1].at)[0];
            if (!job || job[1].at > until) break;
            time = job[1].at; timers.delete(job[0]); job[1].fn();
        }
        time = until;
    };
    return result;
}

let p = page();
p.start(); p.tick(149); assert.equal(p.text, '');
p.tick(100); assert.equal(p.text, prompt); assert.equal(p.clicks, 0);
p.tick(300); p.start(); p.change(); p.tick(20000); assert.equal(p.clicks, 1);
for (const href of ['https://chatgpt.com/', 'https://example.org/?rt=test', url + '2']) {
    p = page(href); p.start(); p.tick(20000); assert.equal(p.text, '');
}
for (const event of ['keydown', 'pointerdown', 'beforeinput', 'pagehide', 'rt-cancel-search']) {
    p = page(); p.start(); p.tick(200); p.event(event); p.tick(20000); assert.equal(p.clicks, 0);
}
for (const change of [{ text: 'my draft' }, { profile: 'Other' }, { disabled: true }, { two: true }, { busy: true }, { attachment: true }]) {
    p = page(); p.start(); p.tick(220); Object.assign(p, change); p.change(); p.tick(20000); assert.equal(p.clicks, 0);
}
p = page(); p.start(); p.tick(100); p.text = 'restored'; p.change(); p.tick(20000);
assert.equal(p.text, prompt); assert.equal(p.clicks, 1); assert.equal(p.copies, 1);
for (const [provider, address] of [['chat',url],['claude','https://claude.ai/new?rt=test'],['gemini','https://gemini.google.com/app?rt=test']]) {
    p = page(address, provider); p.search = false; p.start(); p.tick(1000);
    assert.ok(p.open && p.search, provider); assert.equal(p.clicks, 1, provider);
}
p = page(); p.instant = false; p.start(); p.tick(1000); assert.equal(p.clicks, 0);
p.instant = true; p.change(); p.tick(500); assert.equal(p.clicks, 1);
p = page(); p.profile = 'Loading profile'; p.start(); p.tick(500); assert.equal(p.text, '');
p.profile = 'Test'; p.change(); p.tick(600); assert.equal(p.clicks, 1);
p = page(); p.start(); p.tick(600); p.event('currententrychange'); p.tick(150);
assert.equal(p.text, ''); assert.equal(p.clicks, 1);
p = page(); p.start(); p.tick(600); p.text = 'different draft'; p.event('currententrychange'); p.tick(1500);
assert.equal(p.text, 'different draft');
p = page(); p.start(); p.tick(600); p.event('beforeinput'); p.event('currententrychange'); p.tick(1500);
assert.equal(p.text, prompt);
console.log('✓ Provider controls, readiness, cancellation, draft cleanup and single submission');
