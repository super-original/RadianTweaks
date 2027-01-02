// One main-frame evaluation per native request. No page receives a prompt by URL.
(url, prompt) => {
    const providers = {
        'https://chatgpt.com/': ['#prompt-textarea, [contenteditable="true"][aria-label^="Ask ChatGPT"]', 'button[aria-label="Open profile menu"]', '[data-testid="send-button"], button[aria-label="Send prompt"], button[aria-label="Send"]'],
        'https://gemini.google.com/app': ['rich-textarea .ql-editor[contenteditable="true"]', 'a[aria-label^="Google Account"]', 'button[aria-label="Send message"], button[aria-label="Send"]'],
        'https://claude.ai/new': ['[contenteditable="true"][aria-label="Write your prompt to Claude"]', '[data-testid="user-menu-button"]', '[data-testid="chat-input-send"]']
    };
    const home = location.origin + location.pathname;
    if (window !== top || !providers[home] || location.href !== url || !prompt.trim()) return;
    const [editorSelector, accountSelector, sendSelector] = providers[home];
    const chat = home === 'https://chatgpt.com/', gemini = home === 'https://gemini.google.com/app';
    const events = new AbortController(), options = { capture: true, signal: events.signal };
    const observer = new MutationObserver(schedule);
    let timer, deadline, scheduled, candidate, owner, ready, editing = false, started = false;
    let menuOpened = false, selected = false, closing = false, lastPower = Infinity;
    let previous;

    function stop() {
        events.abort();
        observer.disconnect();
        clearTimeout(timer);
        clearTimeout(deadline);
        clearTimeout(scheduled);
    }
    function schedule() {
        if (!scheduled && !events.signal.aborted) scheduled = setTimeout(check, 16);
    }
    function visible(root, selector) {
        const nodes = [...root.querySelectorAll(selector)].filter(node => node.getClientRects().length);
        return nodes.length === 1 ? nodes[0] : null;
    }
    function enabled(node) {
        return node && !node.disabled && node.getAttribute('aria-disabled') !== 'true' && node.getAttribute('aria-busy') !== 'true';
    }
    function copyButton(label, text, bottom) {
        if (!document.body) return;
        const button = document.createElement('button');
        button.textContent = label;
        button.style.cssText = 'position:fixed;bottom:' + bottom + 'px;right:24px;z-index:2147483647;padding:10px 16px;background:#252525;color:white;border-radius:22px';
        button.onclick = async () => { await navigator.clipboard.writeText(text); button.remove(); };
        document.body.append(button);
        setTimeout(() => button.remove(), 30000);
        return button;
    }
    function manual() {
        stop();
        if (location.origin + location.pathname === home) copyButton('Copy search prompt', prompt, 24);
    }
    function key(node, key) {
        node.dispatchEvent(new KeyboardEvent('keydown', {key, code: key, bubbles: true, cancelable: true}));
    }
    // The visible label is authoritative. ChatGPT sometimes reports medium
    // while its Instant slider is already at zero.
    function instant(scope) {
        const picker = scope.querySelector('button[aria-label="Select ChatGPT model"]');
        if (!enabled(picker)) return false;
        if (picker.getAttribute('aria-expanded') !== 'true') {
            if (/\bInstant$/i.test(picker.innerText.trim())) return true;
            if (!menuOpened) { menuOpened = true; key(picker, 'Enter'); }
            return false;
        }
        if (!menuOpened || closing) return false;
        const menu = document.getElementById(picker.getAttribute('aria-controls'));
        const power = menu?.querySelector('[role="menuitem"][aria-label="Power"]');
        const level = power?.querySelector('[role="slider"]')?.getAttribute('aria-valuenow');
        if (level === '0') { closing = true; key(power, 'Escape'); }
        else if (/^[1-9]$/.test(level) && Number(level) < lastPower) {
            lastPower = Number(level);
            key(power, 'ArrowLeft');
        } else if (menu && !power && !selected) {
            const option = [...menu.querySelectorAll('[role="menuitemradio"]')].find(item =>
                /^(Instant|GPT-6)$/.test(item.innerText.trim()) && enabled(item));
            if (option) { selected = true; option.click(); }
        }
        return false;
    }
    const hint = editor => editor.querySelector('[data-system-hint-type="search"]');
    let openedTools = false, choseTool = false;
    function tools(editor, scope) {
        if (chat && !instant(scope)) return false;
        if (chat ? hint(editor) : gemini ? scope.querySelector('button[aria-label="Deselect Search Google"]') : choseTool) return true;
        const button = scope.querySelector(chat ? 'button[aria-label="Add files and more"]' :
            gemini ? 'button[aria-label="Upload & tools"]' : '[data-testid="chat-input-attach"]');
        if (!enabled(button)) return false;
        if (!openedTools) {
            openedTools = true;
            button.click();
            return false;
        }
        const item = chat ? [...document.querySelectorAll('button')].find(b => b.getClientRects().length && /^Web search(\n|$)/i.test(b.innerText)) :
            gemini ? [...document.querySelectorAll('[role="menuitemcheckbox"]')].find(b => b.innerText.trim() === 'Search Google') :
            document.querySelector('[data-testid="add-menu-web-search"]');
        if (!enabled(item) || choseTool) return false;
        choseTool = true;
        if (item.getAttribute('aria-checked') === 'true') key(item, 'Escape');
        else item.click();
        if (!chat && !gemini) schedule();
        return false;
    }
    function read(editor) {
        const text = editor instanceof HTMLTextAreaElement ? editor.value : editor.innerText;
        const pill = chat && hint(editor);
        return (pill && text.startsWith(pill.innerText) ? text.slice(pill.innerText.length) : text).trim();
    }
    function replace(editor, text, signal = events.signal) {
        editing = true;
        try {
            editor.focus();
            if (signal.aborted) return;
            if (editor instanceof HTMLTextAreaElement) {
                Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value').set.call(editor, text);
                editor.dispatchEvent(new Event('input', { bubbles: true }));
            } else {
                const range = document.createRange(), selection = getSelection();
                range.selectNodeContents(editor);
                if (text) range.collapse(false);
                selection.removeAllRanges();
                selection.addRange(range);
                document.execCommand(text ? 'insertText' : 'delete', false, text);
            }
        } finally { editing = false; }
    }
    // Some editors rehydrate the last sent draft after switching conversations.
    // Clear only our own exact text after a confirmed navigation, and only until
    // the user begins editing. Let the editor update its own draft store.
    function watchRestore() {
        const cleanup = new AbortController();
        const opts = {capture: true, signal: cleanup.signal};
        const end = () => cleanup.abort();
        const clear = () => {
            if (cleanup.signal.aborted || document.hidden || location.origin + location.pathname !== home) return;
            const editor = visible(document, editorSelector);
            const profile = gemini ? document.querySelector(accountSelector) : visible(document, accountSelector);
            if (editor && profile === owner.profile && enabled(profile) && accountLabel(profile) === owner.label &&
                read(editor) === prompt.trim() && !document.querySelector('[data-message-author-role="user"], [data-testid="stop-button"]')) {
                replace(editor, '', cleanup.signal);
                end();
            }
        };
        for (const name of ['pagehide', 'rt-cancel-search']) window.addEventListener(name, end, opts);
        document.addEventListener('beforeinput', e => { if (e.isTrusted && !editing) end(); }, opts);
        window.navigation?.addEventListener('currententrychange', () => {
            if (location.origin + location.pathname === home) {
                for (const delay of [100, 400, 1200]) setTimeout(clear, delay);
            }
        }, opts);
        setTimeout(end, 60000);
    }
    function accountLabel(profile) {
        return gemini ? profile?.ariaLabel : profile?.innerText?.trim() || profile?.textContent.trim() || profile?.parentElement?.innerText?.trim();
    }
    function check() {
        scheduled = undefined;
        if (events.signal.aborted || document.hidden) return;
        if (!started) {
            if (location.href !== url) return stop();
            history.replaceState(history.state, '', location.pathname);
            started = true;
        }
        if (location.origin + location.pathname !== home || document.querySelector('[data-message-author-role="user"], [data-testid="stop-button"]')) return stop();
        const editor = visible(document, editorSelector);
        const profile = gemini ? document.querySelector(accountSelector) : visible(document, accountSelector);
        const label = accountLabel(profile);
        const stable = editor && enabled(profile) && label && !/loading profile/i.test(label + profile.textContent);
        const same = item => item && item.editor === editor && item.profile === profile && item.label === label;
        if (owner && (!stable || !same(owner))) return stop();
        if (!stable) { candidate = null; return; }
        const scope = editor.closest(gemini ? 'fieldset' : 'form') || editor.parentElement;
        if (!scope || scope.querySelector('[data-testid="attachment"], [data-testid^="attachment-preview"], [data-testid*="file-preview"], button[aria-label^="Remove file"], button[aria-label^="Remove image"]')) return manual();
        if (!owner) {
            if (!same(candidate)) {
                candidate = { editor, profile, label, at: performance.now() };
                clearTimeout(timer);
                timer = setTimeout(schedule, 150);
                return;
            }
            if (performance.now() - candidate.at < 150) return;
            if (!(editor instanceof HTMLTextAreaElement) && !editor.isContentEditable) return manual();
            const draft = read(editor);
            if (draft) {
                if (previous !== undefined || openedTools) return manual();
                previous = draft;
                if (draft !== prompt) copyButton('Copy previous draft', draft, 76);
                replace(editor, '');
                return schedule();
            }
            if (!tools(editor, scope)) return;
            owner = candidate;
            replace(editor, prompt);
            return schedule();
        }
        if (read(editor) !== prompt.trim()) return manual();
        if (!tools(editor, scope)) { ready = null; return; }
        const send = visible(scope, sendSelector);
        if (!enabled(send)) { ready = null; return; }
        if (ready?.send !== send) {
            ready = { send, at: performance.now() };
            clearTimeout(timer);
            timer = setTimeout(schedule, 250);
            return;
        }
        if (performance.now() - ready.at < 250) return;
        stop();
        watchRestore();
        send.click();
    }
    for (const event of ['pointerdown', 'keydown', 'beforeinput']) {
        document.addEventListener(event, e => { if (e.isTrusted && !editing) stop(); }, options);
    }
    for (const event of ['pagehide', 'popstate', 'rt-cancel-search']) window.addEventListener(event, stop, options);
    document.addEventListener('visibilitychange', () => { if (started && document.hidden) stop(); else schedule(); }, options);
    observer.observe(document, { subtree: true, childList: true, characterData: true, attributes: true,
        attributeFilter: ['disabled', 'aria-disabled', 'aria-busy', 'aria-expanded', 'aria-valuenow', 'aria-checked', 'hidden', 'contenteditable', 'style', 'class'] });
    deadline = setTimeout(manual, 15000);
    check();
}
