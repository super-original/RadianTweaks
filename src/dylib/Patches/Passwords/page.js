// Runs in an isolated page world before the page's own scripts. Detects login/OTP fields and reports
// geometry/state to Radian's native AppKit popover without ever rendering UI or receiving credential lists.
(send, onReply) => {
  if (typeof onReply !== "function") return;
  if (!window.isSecureContext) return;
  if (location.protocol !== "https:" && !["localhost", "127.0.0.1", "[::1]", "::1"].includes(location.hostname)) return;

  const everPassword = new WeakSet();
  const editedFields = new WeakSet();
  const fieldEditSeq = new WeakMap();
  const fieldIds = new WeakMap();
  const autofilledFields = new WeakMap(); // el -> { value, editedAfter }
  const valueSetter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")?.set;

  let nextEditSeq = 0;
  let activeField = null;
  let activeFieldId = null;
  let activeKind = null;
  let panelOpen = false;
  let panelHasSelection = false;
  let announced = false; // whether Passwords.m knows about the active field
  let isFilling = false;
  let disabled = false;
  let lastSaved = { key: null, at: 0 };
  let lastSavedBurst = new WeakMap();

  const idForField = (el) => {
    let id = fieldIds.get(el);
    if (!id) {
      id = crypto.randomUUID();
      fieldIds.set(el, id);
    }
    return id;
  };

  const isVisiblyUnobscured = (el) => {
    if (!(el instanceof HTMLInputElement)) return false;
    if (el.disabled || el.readOnly || !el.isConnected) return false;
    const rect = el.getBoundingClientRect();
    if (rect.width <= 12 || rect.height <= 10) return false;
    if (rect.bottom <= 0 || rect.right <= 0 || rect.top >= innerHeight || rect.left >= innerWidth) return false;
    let cur = el;
    while (cur && cur instanceof Element) {
      const style = getComputedStyle(cur);
      if (style.display === "none" || style.visibility !== "visible") return false;
      if (parseFloat(style.opacity || "1") < 0.99) return false;
      if (cur === el && style.pointerEvents === "none") return false;
      cur = cur.parentElement;
    }
    return true;
  };

  const attrBlob = (el) => {
    let labels = "";
    try {
      if (el.labels?.length) labels = Array.from(el.labels, (l) => l.textContent || "").join(" ");
      const lb = el.getAttribute("aria-labelledby");
      if (lb) {
        const root = el.getRootNode?.() || document;
        labels += " " + lb.split(/\s+/).map((id) => (root.getElementById ? root.getElementById(id) : document.getElementById(id))?.textContent || "").join(" ");
      }
    } catch {}
    return [el.name, el.id, el.getAttribute("aria-label"), el.placeholder, el.getAttribute("autocomplete"), labels]
      .filter(Boolean)
      .join(" ");
  };

  const OTP_HINT = /\b(otp|one[\s-]?time|verification|2fa|mfa|totp|sms[\s-]?code|auth(?:entication)?[\s-]?code|security[\s-]?code|passcode)\b/i;
  const NON_LOGIN_HINT = /\b(search|find|filter|query|lookup|tag|tags|mention|comment|reply|message|chat|post|caption|note|subject|topic|recipient|address|street|city|state|zip|postal|country|first[\s-]?name|last[\s-]?name|surname|full[\s-]?name|company|title|url|website|coupon|promo|voucher|gift[\s-]?card|amount|quantity|qty|price|card[\s-]?number|cvv|cvc|expiry|routing|iban|invoice|order|tracking|keyword)\b/i;
  const LOGIN_CTX = /log[\s_-]?in|sign[\s_-]?in|auth|session|sso|oauth|account|idp|passport/i;
  const SIGNUP_CTX = /\b(sign[\s-]?up|register|create[\s_-]?account|set[\s_-]?password|join)\b/i;
  const NEW_PW_HINT = /\b(new[\s_-]?pass(?:word)?|confirm[\s_-]?pass(?:word)?|repeat[\s_-]?pass(?:word)?|retype[\s_-]?pass(?:word)?|create[\s_-]?pass(?:word)?|choose[\s_-]?pass(?:word)?|verify[\s_-]?pass(?:word)?|re[\s-]?enter[\s_-]?pass(?:word)?)\b/i;

  const isOtpField = (el) => {
    const ac = (el.getAttribute("autocomplete") || "").toLowerCase();
    if (ac.includes("one-time-code")) return true;
    const max = parseInt(el.getAttribute("maxlength") || "0", 10);
    if (max === 1 && (el.inputMode === "numeric" || el.type === "tel" || el.type === "number")) return true;
    if (el.type === "password" || el.type === "email" || everPassword.has(el)) return false;
    return OTP_HINT.test(attrBlob(el));
  };

  const isRegistrationContext = (el) => {
    const scope = el.form || el.getRootNode?.() || document;
    if (el.form && SIGNUP_CTX.test(el.form.getAttribute("action") || "")) return true;
    if (/\/(sign[\s_-]?up|register|create[\s_-]?account|join)(?:\/|$)/i.test(location.pathname)) return true;
    return Array.from(scope.querySelectorAll?.('button, input[type="submit"]') || []).some((b) =>
      SIGNUP_CTX.test(b.textContent || b.value || ""),
    );
  };

  const isNewPasswordField = (el) => {
    const ac = (el.getAttribute("autocomplete") || "").toLowerCase();
    if (ac.includes("new-password")) return true;
    if (ac.includes("current-password")) return false;
    if (NEW_PW_HINT.test(attrBlob(el))) return true;
    if (isRegistrationContext(el)) return true;
    const scope = el.form || el.getRootNode?.() || document;
    const pwInputs = scope.querySelectorAll
      ? Array.from(scope.querySelectorAll('input[type="password"]')).filter(isVisiblyUnobscured)
      : [];
    if (pwInputs.length >= 2) return pwInputs.indexOf(el) > 0;
    return false;
  };

  const hasVisiblePassword = (el) => {
    const scope = el?.form || el?.getRootNode?.() || document;
    const list = scope.querySelectorAll ? Array.from(scope.querySelectorAll('input[type="password"]')) : [];
    if (list.some(isVisiblyUnobscured)) return true;
    if (!el?.form && scope !== document) return Array.from(document.querySelectorAll('input[type="password"]')).some(isVisiblyUnobscured);
    return false;
  };

  const isSearchLike = (el) => {
    const role = (el.getAttribute("role") || "").toLowerCase();
    if (role === "searchbox" || role === "combobox") return true;
    if ((el.type || "").toLowerCase() === "search") return true;
    if ((el.getAttribute("enterkeyhint") || "").toLowerCase() === "search") return true;
    const aac = (el.getAttribute("aria-autocomplete") || "").toLowerCase();
    return aac === "list" || aac === "both" || aac === "inline";
  };

  const strongIdentity = (el) => {
    const t = (el.type || "text").toLowerCase();
    const ac = (el.getAttribute("autocomplete") || "").toLowerCase();
    if (ac.includes("username") || ac.includes("email") || ac.includes("webauthn")) return true;
    if (t === "email") return true;
    return /\b(e[\s-]?mail|sign[\s-]?in[\s-]?id|log[\s-]?in[\s-]?id|user[\s-]?id|username|passkey)\b/i.test(attrBlob(el));
  };

  const loginContext = (el) => {
    if (LOGIN_CTX.test(location.hostname + location.pathname)) return true;
    const form = el.form;
    if (form && LOGIN_CTX.test(form.getAttribute("action") || "")) return true;
    const scope = form || document;
    return Array.from(scope.querySelectorAll('button, input[type="submit"]')).some((b) =>
      /\b(sign[\s-]?in|log[\s-]?in|continue|next)\b/i.test(b.textContent || b.value || ""),
    );
  };

  const classify = (el) => {
    if (!isVisiblyUnobscured(el)) return null;
    if (isOtpField(el)) return "otp";
    if (el.type === "password" || everPassword.has(el)) {
      everPassword.add(el);
      return "password";
    }
    if (isSearchLike(el)) return null;
    const t = (el.type || "text").toLowerCase();
    if (!["text", "email", "tel", ""].includes(t)) return null;
    if (strongIdentity(el)) return "username";
    const blob = attrBlob(el);
    if (NON_LOGIN_HINT.test(blob)) return null;
    if (hasVisiblePassword(el)) {
      const inputs = Array.from((el.form || el.getRootNode?.() || document).querySelectorAll("input")).filter(isVisiblyUnobscured);
      const pwIndex = inputs.findIndex((i) => i.type === "password" || everPassword.has(i));
      const myIndex = inputs.indexOf(el);
      if (pwIndex > 0 && myIndex >= 0 && myIndex < pwIndex) return "username";
    }
    if (/\b(user|login|account|acct|member|signin|sign_in|userid)\b/i.test(blob) && loginContext(el)) return "username";
    return null;
  };

  const isExistingPassword = (i) =>
    !isOtpField(i) && (i.type === "password" || everPassword.has(i)) && !isNewPasswordField(i);

  const findPair = (anchor) => {
    const scope = anchor.form || anchor.getRootNode?.() || document;
    const all = Array.from(scope.querySelectorAll("input")).filter(isVisiblyUnobscured);
    let pw = isExistingPassword(anchor) ? anchor : all.find(isExistingPassword) || null;
    if (!pw && !anchor.form && scope !== document) {
      pw = Array.from(document.querySelectorAll('input[type="password"]')).find((i) => isVisiblyUnobscured(i) && isExistingPassword(i)) || null;
    }
    let user = classify(anchor) === "username" ? anchor : null;
    if (!user && pw) {
      const pwIdx = all.indexOf(pw);
      const candidates = all.slice(0, pwIdx >= 0 ? pwIdx : all.length).filter((i) => i !== pw && classify(i) === "username");
      user = candidates[candidates.length - 1] || null;
    }
    return { user, pw };
  };

  const findOtpBoxes = (anchor) => {
    const max = parseInt(anchor.getAttribute("maxlength") || "0", 10);
    if (max !== 1) return [anchor];
    let node = anchor.parentElement;
    for (let depth = 0; node && depth < 4; depth++, node = node.parentElement) {
      const boxes = Array.from(node.querySelectorAll("input")).filter(
        (i) => isVisiblyUnobscured(i) && parseInt(i.getAttribute("maxlength") || "0", 10) === 1,
      );
      if (boxes.length >= 4 && boxes.length <= 8) return boxes;
    }
    return [anchor];
  };

  const setInputValue = (el, val) => {
    if (!el || val == null) return;
    const str = String(val);
    if (valueSetter) valueSetter.call(el, str);
    else el.value = str;
    autofilledFields.set(el, { value: str, editedAfter: false });
    el.dispatchEvent(new Event("input", { bubbles: true, composed: true }));
    el.dispatchEvent(new Event("change", { bubbles: true, composed: true }));
  };

  const shouldOfferForField = (el, kind, force = false) => {
    if (isFilling || !el || !kind) return false;
    if (kind === "password") return !el.value.length;
    if (kind === "otp") return !findOtpBoxes(el).some((b) => b.value.length > 0);
    if (force) return true;
    const tracked = autofilledFields.get(el);
    if (tracked && !tracked.editedAfter) return false;
    const { pw } = findPair(el);
    if (pw && pw.value.length > 0 && el.value.length > 0) return false;
    return true;
  };

  const geometry = (el) => {
    const r = el.getBoundingClientRect();
    const vv = window.visualViewport;
    const ox = vv?.offsetLeft || 0;
    const oy = vv?.offsetTop || 0;
    return {
      rect: { x: r.left - ox, y: r.top - oy, width: r.width, height: r.height },
      viewport: { width: vv?.width || innerWidth, height: vv?.height || innerHeight },
    };
  };

  const emit = (kind, payload = {}) => {
    send(JSON.stringify({ id: crypto.randomUUID(), kind, ...payload }));
  };

  const dismiss = () => {
    panelOpen = false;
    panelHasSelection = false;
    // Scrolling and resizing call this many times a second.
    if (activeFieldId && announced) emit("dismiss", { fieldId: activeFieldId });
    announced = false;
  };

  const notifyFocus = (el, kind, force = false) => {
    if (disabled || document.hidden || !shouldOfferForField(el, kind, force)) {
      dismiss();
      return;
    }
    activeField = el;
    activeFieldId = idForField(el);
    activeKind = kind;
    announced = true;
    const { pw } = findPair(el);
    emit("focus", {
      fieldId: activeFieldId,
      field: kind,
      isNewPassword: kind === "password" && isNewPasswordField(el),
      hasPasswordField: !!pw,
      hasValue: el.value.length > 0,
      value: kind === "username" ? el.value : "",
      inputVersion: nextEditSeq,
      force,
      ...geometry(el),
    });
  };

  // Persistent isolated-world channels driven directly by Passwords.m.
  onReply("__panel", (detail) => {
    panelOpen = !!detail?.open;
    panelHasSelection = !!detail?.hasSelection;
  });

  onReply("__lock", () => {
    panelOpen = false;
    panelHasSelection = false;
  });

  onReply("__state", (detail) => {
    if (typeof detail?.enabled !== "boolean") return;
    disabled = !detail.enabled;
    if (disabled) {
      dismiss();
    }
  });

  onReply("__refresh", (detail) => {
    if (disabled || document.hidden || !activeField || !activeKind) return;
    if (detail?.fieldId && detail.fieldId !== activeFieldId) return;
    if (!isVisiblyUnobscured(activeField)) {
      dismiss();
      return;
    }
    notifyFocus(activeField, activeKind, !!detail?.force);
  });

  onReply("__fill", (detail) => {
    if (disabled || document.hidden || !detail || typeof detail !== "object") return;
    const field = activeField && activeFieldId === detail.fieldId ? activeField : null;
    if (!field || !isVisiblyUnobscured(field)) return;
    if (typeof detail.inputVersion !== "number" || detail.inputVersion !== nextEditSeq) return;

    if (detail.kind === "username") {
      if (typeof detail.username !== "string" || !detail.username) return;
      const { user } = findPair(field);
      const target = user || (activeKind === "username" ? field : null);
      if (!target || !isVisiblyUnobscured(target)) return;
      isFilling = true;
      try {
        setInputValue(target, detail.username);
      } finally {
        isFilling = false;
      }
      return;
    }

    if (detail.kind === "password") {
      if (typeof detail.password !== "string" || !detail.password) return;
      const { user, pw } = findPair(field);
      isFilling = true;
      try {
        if (user && typeof detail.username === "string" && isVisiblyUnobscured(user)) {
          setInputValue(user, detail.username);
        }
        if (pw && pw.isConnected && (pw.type === "password" || everPassword.has(pw)) && !isNewPasswordField(pw) && isVisiblyUnobscured(pw)) {
          everPassword.add(pw);
          setInputValue(pw, detail.password);
        }
      } finally {
        isFilling = false;
      }
      return;
    }

    if (detail.kind === "otp") {
      if (typeof detail.code !== "string" || !detail.code) return;
      const boxes = findOtpBoxes(field);
      if (boxes.some((b) => b.value.length > 0)) return;
      isFilling = true;
      try {
        if (boxes.length > 1) {
          const chars = detail.code.replace(/\s+/g, "").split("");
          boxes.forEach((box, i) => {
            if (chars[i] != null && isVisiblyUnobscured(box)) setInputValue(box, chars[i]);
          });
          boxes[Math.min(chars.length, boxes.length) - 1]?.focus();
        } else {
          setInputValue(field, detail.code);
        }
      } finally {
        isFilling = false;
      }
    }
  });

  const maybeSave = (scope) => {
    if (disabled) return;
    const root = scope && (scope.elements || scope.querySelectorAll) ? scope : document;
    const all = root.elements
      ? Array.from(root.elements).filter((el) => el instanceof HTMLInputElement)
      : Array.from(root.querySelectorAll("input"));

    const newPwFields = all.filter((i) => !isOtpField(i) && (i.type === "password" || everPassword.has(i)) && isNewPasswordField(i) && i.value);
    if (newPwFields.length >= 2 && new Set(newPwFields.map((i) => i.value)).size > 1) return;

    const pwCandidates = all.filter((i) => {
      if (isOtpField(i) || !(i.type === "password" || everPassword.has(i)) || !i.value || !editedFields.has(i)) return false;
      const tracked = autofilledFields.get(i);
      return !tracked || tracked.value !== i.value;
    });
    if (!pwCandidates.length) return;

    const newCandidates = pwCandidates.filter(isNewPasswordField);
    const pool = newCandidates.length ? newCandidates : pwCandidates;
    const pw = pool.reduce((best, cur) => ((fieldEditSeq.get(cur) || 0) >= (fieldEditSeq.get(best) || 0) ? cur : best));

    let container = pw;
    if (root === document) {
      for (let depth = 0; depth < 3; depth++) {
        const parent = container.parentElement;
        if (!parent || parent === document.body || parent === document.documentElement) break;
        container = parent;
      }
    }
    const pwIdx = all.indexOf(pw);
    const prior = all
      .slice(0, pwIdx >= 0 ? pwIdx : all.length)
      .reverse()
      .filter((i) => i !== pw && i.value && !everPassword.has(i) && !isOtpField(i) &&
        ["text", "email", "tel", ""].includes((i.type || "text").toLowerCase()) &&
        (strongIdentity(i) || !NON_LOGIN_HINT.test(attrBlob(i))));
    const user =
      prior.find((i) => strongIdentity(i) && (root !== document || container.contains(i))) ||
      prior.find((i) => strongIdentity(i)) ||
      prior.find((i) => root !== document || container.contains(i));

    const username = user ? user.value : "";
    const password = pw.value;
    if (typeof username !== "string" || username.length > 1024 ||
        typeof password !== "string" || !password || password.length > 4096) return;

    const now = Date.now();
    const prevBurst = lastSavedBurst.get(pw) || 0;
    if (now - prevBurst < 500) return;
    lastSavedBurst.set(pw, now);

    // Send immediately before navigation can destroy the document; hash asynchronously for dedup only.
    emit("save", { username, password });
    if (crypto.subtle?.digest) {
      const data = new TextEncoder().encode(`${username}\0${password}`);
      void crypto.subtle.digest("SHA-256", data).then((buf) => {
        const key = Array.from(new Uint8Array(buf), (b) => b.toString(16).padStart(2, "0")).join("");
        lastSaved = { key, at: Date.now() };
      }).catch(() => {});
    }
  };

  addEventListener("input", (event) => {
    if (!event.isTrusted || disabled || document.hidden || isFilling) return;
    const el = event.composedPath?.()[0] || event.target;
    if (!(el instanceof HTMLInputElement)) return;
    const seq = ++nextEditSeq;
    fieldEditSeq.set(el, seq);
    editedFields.add(el);
    const tracked = autofilledFields.get(el);
    if (tracked) tracked.editedAfter = true;
    if (el.type === "password" && !isOtpField(el)) everPassword.add(el);
    if (el !== activeField) return;
    if (activeKind === "username") {
      emit("update", {
        fieldId: activeFieldId,
        value: el.value,
        hasValue: el.value.length > 0,
        inputVersion: seq,
        ...geometry(el),
      });
    } else if (el.value.length > 0) {
      dismiss();
    } else {
      notifyFocus(el, activeKind, true);
    }
  }, true);

  addEventListener("focusin", (event) => {
    if (disabled || isFilling || !document.hasFocus()) return;
    const el = event.composedPath?.()[0] || event.target;
    const kind = classify(el);
    if (!kind) {
      dismiss();
      activeField = null;
      activeFieldId = null;
      activeKind = null;
      return;
    }
    notifyFocus(el, kind, false);
  }, true);

  addEventListener("focusout", () => {
    setTimeout(() => {
      let current = document.activeElement;
      while (current?.shadowRoot?.activeElement) current = current.shadowRoot.activeElement;
      if (current !== activeField) {
        dismiss();
        if (document.hasFocus()) {
          activeField = null;
          activeFieldId = null;
          activeKind = null;
        }
      }
    }, 80);
  }, true);

  addEventListener("keydown", (event) => {
    if (!event.isTrusted) return;
    if (event.key === "Enter" && !panelHasSelection) {
      const el = event.composedPath?.()[0] || event.target;
      if (el instanceof HTMLInputElement && !isOtpField(el) && (el.type === "password" || everPassword.has(el))) {
        maybeSave(el.form || document);
      }
    }
    if (event.key === "Escape") {
      if (panelOpen) {
        event.preventDefault();
        event.stopPropagation();
      }
      dismiss();
      return;
    }
    if (!panelOpen) {
      if (event.key === "ArrowDown" && activeField && activeKind) {
        const el = event.composedPath?.()[0] || event.target;
        if (el === activeField) {
          event.preventDefault();
          notifyFocus(activeField, activeKind, true);
        }
      }
      return;
    }
    if (event.key === "ArrowDown" || event.key === "ArrowUp") {
      event.preventDefault();
      emit("key", { fieldId: activeFieldId, key: event.key });
      return;
    }
    if (event.key === "Enter" && panelHasSelection) {
      event.preventDefault();
      event.stopPropagation();
      emit("key", { fieldId: activeFieldId, key: "Enter" });
    }
  }, true);

  addEventListener("submit", (event) => {
    if (!event.isTrusted) return;
    maybeSave(event.target);
  }, true);

  addEventListener("click", (event) => {
    if (!event.isTrusted) return;
    const target = event.composedPath?.()[0] || event.target;
    if (activeField && target === activeField && activeKind && !panelOpen) {
      notifyFocus(activeField, activeKind, false);
    } else if (activeField && target instanceof Node && target !== activeField) {
      dismiss();
    }
    if (target instanceof Element) {
      // For pages that sign you in without submitting a form. Every button is a submit button unless it says otherwise,
      // so one that doesn't say has to read like one, or "Show password" would save a password you're still typing.
      const btn = target.closest('button, input[type="submit"]');
      if (btn && btn.type === "submit") {
        const label = `${btn.value || ""} ${btn.textContent} ${btn.getAttribute("aria-label") || ""}`;
        const isExplicit = btn.form && btn.hasAttribute("type");
        if (!/show|hide|reveal|forgot|reset|toggle/i.test(label) &&
            (isExplicit || /log.?in|sign.?(in|up|on)|register|continue|next|submit|create|join|save|change|update/i.test(label))) {
          maybeSave(btn.form || document);
        }
      }
    }
  }, true);

  addEventListener("scroll", (event) => {
    if (!activeField) return;
    if (event.target === document || (event.target instanceof Node && event.target.contains(activeField))) dismiss();
  }, true);

  window.visualViewport?.addEventListener?.("scroll", dismiss);
  window.visualViewport?.addEventListener?.("resize", dismiss);
  addEventListener("resize", dismiss);
  addEventListener("blur", dismiss);
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "hidden") dismiss();
  }, true);
  addEventListener("visibilitychange", () => {
    if (document.visibilityState === "hidden") dismiss();
  }, true);
  addEventListener("pagehide", dismiss);
}
