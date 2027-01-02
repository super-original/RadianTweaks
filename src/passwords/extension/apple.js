// Based on iCloud Passwords for Firefox by au2001 (https://github.com/au2001/icloud-passwords-firefox), under the
// Apache License 2.0 in LICENSE. Rewritten without its dependencies, and changed to answer Radian instead of a popup.

// Talks to Apple's com.apple.passwordmanager native helper using SRP-6a (RFC 5054 3072-bit) + AES-GCM.

const APPLE_HOST = "com.apple.passwordmanager";
const BROWSER_NAME = "Chrome";
const CLIENT_VERSION = "1.0";
const CHALLENGE_TTL_MS = 3 * 60_000;
const AUTH_TIMEOUT_MS = 60_000;

// RFC 5054 Appendix A 3072-bit group.
const GROUP_PRIME = BigInt(
  "0x" +
    "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7EDEE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3BE39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF6955817183995497CEA956AE515D2261898FA051015728E5A8AAAC42DAD33170D04507A33A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864D87602733EC86A64521F2B18177B200CBBE117577A615D6C770988C0BAD946E208E24FA074E5AB3143DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF",
);
const GROUP_PRIME_BYTES = 384;
const GROUP_GENERATOR = 5n;

export const Command = {
  END: 0,
  HANDSHAKE: 2,
  GET_LOGIN_NAMES_FOR_URL: 4,
  GET_PASSWORD_FOR_LOGIN_NAME: 5,
  SET_PASSWORD_FOR_LOGIN_NAME_URL: 6,
  LAUNCH_PASSWORDS_APP: 13,
  GET_CAPABILITIES: 14,
  ONE_TIME_CODE_AVAILABLE: 15,
  GET_ONE_TIME_CODES: 16,
  DID_FILL_ONE_TIME_CODE: 17,
  DID_CANCEL_PIN_PAIRING: 19,
};

const QueryId = {
  [Command.GET_LOGIN_NAMES_FOR_URL]: "CmdGetLoginNames4URL",
  [Command.GET_PASSWORD_FOR_LOGIN_NAME]: "CmdGetPassword4LoginName",
  [Command.GET_ONE_TIME_CODES]: "CmdGetOneTimeCodes",
  [Command.DID_FILL_ONE_TIME_CODE]: "CmdDidFillOneTimeCode",
};

const Action = { SEARCH: 2, MAYBE_ADD: 4, GHOST_SEARCH: 5 };
const QueryStatus = { Success: 0, NoResults: 3 };
const SecretSessionVersion = { SRPWithRFCVerification: 1 };
const MSGType = { ClientKeyExchange: 0, ServerKeyExchange: 1, ClientVerification: 2, ServerVerification: 3 };

export const State = {
  Disconnected: "disconnected",
  NeedsPin: "needs_pin",
  Unlocked: "unlocked",
  NoHelper: "no_helper",
};

const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", { fatal: true });
const MAX_REPLY_BYTES = 64 * 1024;
const MAX_PAKE_LENGTH = 16384;

export function isAllowedOriginUrl(raw) {
  if (typeof raw !== "string" || raw.length > 2048 || /[\s\x00-\x1f\x7f-\x9f]/.test(raw)) return false;
  try {
    const u = new URL(raw);
    if (u.username || u.password || !u.hostname) return false;
    return u.protocol === "https:" ||
      (u.protocol === "http:" && ["localhost", "127.0.0.1", "[::1]", "::1"].includes(u.hostname));
  } catch {
    return false;
  }
}

export function isValidTabId(value) {
  return Number.isInteger(value) && value > 0;
}

export function isValidUsername(value) {
  return typeof value === "string" && value.length <= 1024 && !/[\x00-\x1f\x7f-\x9f]/.test(value);
}

export function isValidPassword(value) {
  return typeof value === "string" && value.length > 0 && value.length <= 4096 && !value.includes("\0");
}

export function isValidPin(value) {
  return typeof value === "string" && /^\d{6}$/.test(value);
}

function validateTarget(tabId, url) {
  if (!isValidTabId(tabId)) throw new Error("invalid tabId");
  if (!isAllowedOriginUrl(url)) throw new Error("disallowed url");
}

function isObject(value) {
  return value !== null && typeof value === "object" && Object.getPrototypeOf(value) === Object.prototype;
}

function checkReplySize(text) {
  if (text.length > MAX_REPLY_BYTES || encoder.encode(text).length > MAX_REPLY_BYTES) {
    throw new Error("oversized reply");
  }
}

function parseObject(text) {
  try {
    if (typeof text === "string") {
      checkReplySize(text);
      const obj = JSON.parse(text);
      if (isObject(obj)) return obj;
    }
  } catch {}
  throw new Error("invalid helper response");
}

function parseReplyBytes(bytes) {
  if (bytes.byteLength > MAX_REPLY_BYTES) throw new Error("oversized reply");
  return parseObject(decoder.decode(bytes));
}

function parsePake(reply) {
  const raw = reply.payload?.PAKE;
  if (typeof raw !== "string" || !raw.length || raw.length > MAX_PAKE_LENGTH) throw new Error("invalid handshake");
  const pake = parseReplyBytes(base64ToBytes(raw));
  if (typeof pake.MSG !== "number" && typeof pake.MSG !== "string") throw new Error("invalid handshake");
  return pake;
}

class HelperTimeout extends Error {}

function hexToBytes(hex) {
  if (hex.startsWith("0x")) hex = hex.slice(2);
  if (hex.length % 2) hex = "0" + hex;
  const out = new Uint8Array(hex.length / 2);
  for (let i = 0; i < out.length; i++) out[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  return out;
}

function bytesToHex(bytes) {
  let out = "";
  for (const b of bytes) out += b.toString(16).padStart(2, "0");
  return out;
}

function base64ToBytes(text) {
  if (!/^[A-Za-z0-9+/]+={0,2}$/.test(text)) throw new Error("invalid base64");
  const bin = atob(text);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

function bytesToBase64(bytes) {
  let bin = "";
  for (const b of bytes) bin += String.fromCharCode(b);
  return btoa(bin);
}

function concatBytes(...parts) {
  let total = 0;
  for (const part of parts) total += part.length;
  const out = new Uint8Array(total);
  let offset = 0;
  for (const part of parts) {
    out.set(part, offset);
    offset += part.length;
  }
  return out;
}

function bigIntToBytes(n) {
  if (n === 0n) return new Uint8Array([0]);
  const out = [];
  while (n > 0n) {
    out.unshift(Number(n & 0xffn));
    n >>= 8n;
  }
  return new Uint8Array(out);
}

function bytesToBigInt(bytes) {
  let n = 0n;
  for (const b of bytes) n = (n << 8n) | BigInt(b);
  return n;
}

function padBytes(bytes, length) {
  if (bytes.length >= length) return bytes.slice(bytes.length - length);
  const out = new Uint8Array(length);
  out.set(bytes, length - bytes.length);
  return out;
}

function constantTimeEqual(a, b) {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a[i] ^ b[i];
  return diff === 0;
}

async function sha256(...inputs) {
  const data = concatBytes(...inputs.map((item) => (item instanceof Uint8Array ? item : encoder.encode(String(item)))));
  return new Uint8Array(await crypto.subtle.digest("SHA-256", data));
}

function randomBytes(count) {
  const bytes = new Uint8Array(count);
  crypto.getRandomValues(bytes);
  return bytes;
}

function mod(a, n) {
  const r = a % n;
  return r < 0n ? r + n : r;
}

function powmod(base, exp, n) {
  if (exp < 0n) throw new Error("negative exponent");
  base = mod(base, n);
  let result = 1n;
  while (exp > 0n) {
    if (exp & 1n) result = mod(result * base, n);
    base = mod(base * base, n);
    exp >>= 1n;
  }
  return result;
}

export class SRPSession {
  constructor(shouldUseBase64 = false) {
    this.shouldUseBase64 = !!shouldUseBase64;
    this.username = this.serialize(randomBytes(16));
    this.clientPrivateKey = bytesToBigInt(randomBytes(32));
    this.serverPublicKey = undefined;
    this.salt = undefined;
    this.sharedKey = undefined;
  }

  clear() {
    if (this.salt instanceof Uint8Array) this.salt.fill(0);
    this.salt = undefined;
    this.serverPublicKey = undefined;
    this.sharedKey = undefined;
    this.clientPrivateKey = 0n;
  }

  get clientPublicKeyBytes() {
    return bigIntToBytes(powmod(GROUP_GENERATOR, this.clientPrivateKey, GROUP_PRIME));
  }

  get serverPublicKeyBytes() {
    return bigIntToBytes(this.serverPublicKey);
  }

  serialize(bytes, prefix = true) {
    return this.shouldUseBase64 ? bytesToBase64(bytes) : (prefix ? "0x" : "") + bytesToHex(bytes);
  }

  deserialize(str) {
    if (typeof str !== "string" || !str.length || str.length > MAX_REPLY_BYTES) throw new Error("invalid data");
    if (this.shouldUseBase64) return base64ToBytes(str);
    if (!/^(?:0x)?[a-fA-F0-9]+$/.test(str)) throw new Error("invalid hex");
    return hexToBytes(str);
  }

  setServerPublicKey(serverPublicKey, saltBytes) {
    if (serverPublicKey <= 0n || serverPublicKey >= GROUP_PRIME) throw new Error("invalid server key");
    if (!(saltBytes instanceof Uint8Array) || saltBytes.length === 0) throw new Error("invalid salt");
    this.serverPublicKey = serverPublicKey;
    this.salt = saltBytes;
  }

  async setSharedKey(pin) {
    const A = this.clientPublicKeyBytes;
    const B = this.serverPublicKeyBytes;
    const u = bytesToBigInt(await sha256(padBytes(A, GROUP_PRIME_BYTES), padBytes(B, GROUP_PRIME_BYTES)));
    if (u === 0n) throw new Error("invalid SRP state");
    const k = bytesToBigInt(await sha256(bigIntToBytes(GROUP_PRIME), padBytes(bigIntToBytes(GROUP_GENERATOR), GROUP_PRIME_BYTES)));
    const x = bytesToBigInt(await sha256(this.salt, await sha256(`${this.username}:${pin}`)));
    const base = mod(this.serverPublicKey - mod(k * powmod(GROUP_GENERATOR, x, GROUP_PRIME), GROUP_PRIME), GROUP_PRIME);
    const S = powmod(base, this.clientPrivateKey + u * x, GROUP_PRIME);
    const key = bytesToBigInt(await sha256(bigIntToBytes(S)));
    if (!this.salt) throw new Error("Apple Passwords locked.");
    this.sharedKey = key;
  }

  async computeM() {
    const hN = await sha256(bigIntToBytes(GROUP_PRIME));
    const hg = await sha256(padBytes(bigIntToBytes(GROUP_GENERATOR), GROUP_PRIME_BYTES));
    const hI = await sha256(this.username);
    const xored = new Uint8Array(hN.length);
    for (let i = 0; i < hN.length; i++) xored[i] = hN[i] ^ hg[i];
    return sha256(
      xored,
      hI,
      this.salt,
      this.clientPublicKeyBytes,
      this.serverPublicKeyBytes,
      padBytes(bigIntToBytes(this.sharedKey), 32),
    );
  }

  async computeHMAC(m) {
    return sha256(this.clientPublicKeyBytes, m, padBytes(bigIntToBytes(this.sharedKey), 32));
  }

  async _aesKey() {
    if (this.sharedKey === undefined) throw new Error("not unlocked");
    const raw = padBytes(bigIntToBytes(this.sharedKey), 32).slice(0, 16);
    return crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["encrypt", "decrypt"]);
  }

  async encrypt(obj) {
    const key = await this._aesKey();
    const iv = randomBytes(16);
    const ct = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv }, key, encoder.encode(JSON.stringify(obj))));
    return concatBytes(ct, iv);
  }

  async decrypt(bytes) {
    if (!(bytes instanceof Uint8Array) || bytes.length <= 32) throw new Error("invalid ciphertext");
    const key = await this._aesKey();
    const iv = bytes.slice(0, 16);
    const ct = bytes.slice(16);
    return new Uint8Array(await crypto.subtle.decrypt({ name: "AES-GCM", iv }, key, ct));
  }
}

function jsonToBase64(obj) {
  return bytesToBase64(encoder.encode(JSON.stringify(obj)));
}

function challengeError(message) {
  const error = new Error(message);
  error.code = "challenge_reissued";
  return error;
}

function replyEntries(entries) {
  return Array.isArray(entries) ? entries.filter(isObject) : [];
}

function remainingTime(deadlineMs) {
  if (!Number.isFinite(deadlineMs) || deadlineMs <= 0) return Infinity;
  const remaining = deadlineMs - Date.now();
  if (remaining <= 0) throw new Error("Request expired.");
  return remaining;
}

function normalizeOtpEntries(entries) {
  return replyEntries(entries)
    .map((entry) => ({
      source: typeof entry.source === "string" ? entry.source : "",
      username: typeof entry.username === "string" ? entry.username : "",
      domain: typeof entry.domain === "string" ? entry.domain : "",
      code: typeof entry.code === "string" || Number.isFinite(entry.code) ? String(entry.code) : "",
    }))
    .filter((entry) => entry.code || entry.source || entry.domain || entry.username);
}

export class AppleHelper {
  constructor() {
    this.port = undefined;
    this.session = undefined;
    this.capabilities = undefined;
    this.state = State.Disconnected;
    this._waiters = new Map();
    this._challengeAt = 0;
    this._challengeGen = 0;
    this._challengePending = undefined;
    this._connectPending = undefined;
    this._lock = Promise.resolve();
    this.onStateChange = () => {};
    this.onOneTimeCodeAvailable = () => {};
  }

  _withLock(fn, deadlineMs) {
    const gen = this._challengeGen;
    const run = this._lock.then(() => {
      remainingTime(deadlineMs);
      if (gen !== this._challengeGen) throw new Error("Apple Passwords locked.");
      return fn();
    });
    this._lock = run.then(() => {}, () => {});
    return run;
  }

  _setState(next) {
    if (this.state === next) return;
    this.state = next;
    try {
      this.onStateChange(next);
    } catch {}
  }

  get ready() {
    return !!(this.port && this.session?.sharedKey !== undefined && this.state === State.Unlocked);
  }

  get hasChallenge() {
    return (
      this.state === State.NeedsPin &&
      this.session?.serverPublicKey !== undefined &&
      this.session?.salt !== undefined &&
      Date.now() - this._challengeAt < CHALLENGE_TTL_MS
    );
  }

  _rejectWaiters(error) {
    for (const entry of this._waiters.values()) {
      if (entry.timer) clearTimeout(entry.timer);
      entry.reject(error);
    }
    this._waiters.clear();
  }

  _retirePort(error) {
    const port = this.port;
    this.port = undefined;
    this.capabilities = undefined;
    this._resetSession(error);
    try {
      port?.disconnect();
    } catch {}
    this._setState(State.Disconnected);
  }

  _send(cmd, body = {}, timeoutMs = 5000, deadlineMs) {
    const remaining = remainingTime(deadlineMs);
    if (remaining !== Infinity) timeoutMs = Math.min(timeoutMs ?? Infinity, Math.max(100, remaining));
    if (!this.port) return Promise.reject(new Error("helper connection closed"));
    if (this._waiters.has(cmd)) return Promise.reject(new Error("request already in flight"));
    return new Promise((resolve, reject) => {
      const entry = { resolve, reject, timer: null };
      if (timeoutMs != null) {
        entry.timer = setTimeout(() => {
          if (this._waiters.get(cmd) !== entry) return;
          const error = new HelperTimeout("timeout waiting for Apple Passwords helper");
          if (cmd === Command.SET_PASSWORD_FOR_LOGIN_NAME_URL) {
            this._waiters.delete(cmd);
            reject(error);
            return;
          }
          // Replies identify only the command. Retire the port before another request can reuse it.
          this._retirePort(error);
        }, timeoutMs);
      }
      this._waiters.set(cmd, entry);
      try {
        this.port.postMessage({ cmd, ...body });
      } catch (error) {
        if (entry.timer) clearTimeout(entry.timer);
        if (this._waiters.get(cmd) === entry) this._waiters.delete(cmd);
        reject(error);
      }
    });
  }

  _resetSession(error = new Error("Apple Passwords locked.")) {
    this._challengeGen++;
    this._challengeAt = 0;
    this._challengePending = undefined;
    this.session?.clear();
    this._rejectWaiters(error);
    this.session = this.capabilities ? new SRPSession(this.capabilities.shouldUseBase64) : undefined;
  }

  _checkSession(session) {
    if (!session || this.session !== session) throw new Error("Apple Passwords locked.");
  }

  _dispatch(message) {
    if (!isObject(message) || !Number.isInteger(message.cmd)) {
      if (this._waiters.size) this._retirePort(new Error("invalid helper response"));
      return;
    }
    if (message.cmd === 9 || message.cmd === 10) {
      this._resetSession();
      this._setState(State.NeedsPin);
      return;
    }
    const waiter = this._waiters.get(message.cmd);
    if (!waiter) {
      if (message.cmd === Command.ONE_TIME_CODE_AVAILABLE) {
        try {
          this.onOneTimeCodeAvailable();
        } catch {}
      } else if (this._waiters.size && message.cmd !== Command.SET_PASSWORD_FOR_LOGIN_NAME_URL) {
        // A save acknowledgement may arrive after its short timeout.
        this._retirePort(new Error("unexpected helper response"));
      }
      return;
    }
    try {
      checkReplySize(JSON.stringify(message));
    } catch {
      this._retirePort(new Error("invalid helper response"));
      return;
    }
    this._waiters.delete(message.cmd);
    if (waiter.timer) clearTimeout(waiter.timer);
    waiter.resolve(message);
  }

  connect(deadlineMs) {
    remainingTime(deadlineMs);
    if (this._connectPending) return this._connectPending;
    if (this.port && this.session) return Promise.resolve();
    if (this.port) {
      try {
        this.port.disconnect();
      } catch {}
      this.port = undefined;
    }
    const pending = (async () => {
      let port;
      try {
        port = chrome.runtime.connectNative(APPLE_HOST);
      } catch (error) {
        this._setState(State.NoHelper);
        throw error;
      }
      this.port = port;
      port.onMessage.addListener((message) => {
        if (this.port === port) this._dispatch(message);
      });
      port.onDisconnect.addListener(() => {
        const err = chrome.runtime.lastError?.message || "disconnected";
        if (this.port !== port) return;
        this.port = undefined;
        this.capabilities = undefined;
        this._resetSession(new Error(err));
        this._setState(/not found|forbidden|access denied|native messaging host is not allowed/i.test(err) ? State.NoHelper : State.Disconnected);
      });
      try {
        const reply = await this._send(Command.GET_CAPABILITIES, {}, 5000, deadlineMs);
        if (this.port !== port) throw new Error("disconnected");
        this.capabilities = reply.capabilities ?? {};
        if (!isObject(this.capabilities)) throw new Error("invalid capabilities");
        if (
          this.capabilities.secretSessionVersion !== undefined &&
          this.capabilities.secretSessionVersion !== SecretSessionVersion.SRPWithRFCVerification
        ) {
          throw new Error("unsupported Apple Passwords helper version");
        }
        this.session = new SRPSession(this.capabilities.shouldUseBase64);
        this._setState(State.NeedsPin);
      } catch (error) {
        if (this.port === port) this._retirePort(error);
        throw error;
      }
    })();
    this._connectPending = pending;
    const clear = () => {
      if (this._connectPending === pending) this._connectPending = undefined;
    };
    pending.then(clear, clear);
    return pending;
  }

  async requestChallenge({ ifNeeded = false, deadlineMs: optionDeadline } = {}, deadlineMs = optionDeadline) {
    remainingTime(deadlineMs);
    if (!this.session) throw new Error("not connected");
    if (ifNeeded && (this.hasChallenge || this.state === State.Unlocked)) return false;
    if (this._challengePending) return this._challengePending;
    let session;
    const pending = this._withLock(async () => {
      this.session.clear();
      session = new SRPSession(this.capabilities.shouldUseBase64);
      this.session = session;
      this._challengeAt = 0;
      this._challengeGen++;
      this._setState(State.NeedsPin);
      const reply = await this._send(Command.HANDSHAKE, {
        msg: {
          QID: "m0",
          PAKE: jsonToBase64({
            TID: this.session.username,
            MSG: MSGType.ClientKeyExchange,
            A: this.session.serialize(this.session.clientPublicKeyBytes),
            VER: CLIENT_VERSION,
            PROTO: [SecretSessionVersion.SRPWithRFCVerification],
          }),
          HSTBRSR: BROWSER_NAME,
        },
      }, 5000, deadlineMs);
      this._checkSession(session);
      const pake = parsePake(reply);
      if (pake.TID !== this.session.username) throw new Error("session mismatch");
      if (pake.ErrCode !== undefined) throw new Error("handshake failed");
      if (String(pake.MSG) !== String(MSGType.ServerKeyExchange)) throw new Error("unexpected handshake message");
      if (pake.PROTO !== SecretSessionVersion.SRPWithRFCVerification) throw new Error("unsupported protocol");
      if (typeof pake.B !== "string" || typeof pake.s !== "string") throw new Error("invalid handshake");
      const key = session.deserialize(pake.B);
      if (key.length > GROUP_PRIME_BYTES + 1) throw new Error("invalid server key");
      session.setServerPublicKey(bytesToBigInt(key), session.deserialize(pake.s));
      this._challengeAt = Date.now();
      this._setState(State.NeedsPin);
      return true;
    }, deadlineMs).catch((error) => {
      if (session && session === this.session) this._retirePort(error);
      throw error;
    });
    this._challengePending = pending;
    const clear = () => {
      if (this._challengePending === pending) this._challengePending = undefined;
    };
    pending.then(clear, clear);
    return pending;
  }

  async verifyPin(pin, deadlineMs) {
    if (!isValidPin(pin)) throw new Error("invalid pin");
    if (!this.session) throw new Error("not connected");
    if (!this.hasChallenge) {
      await this.requestChallenge({ deadlineMs });
      throw challengeError("Enter the new 6-digit code shown on your screen.");
    }
    const session = this.session;
    return this._withLock(async () => {
      this._checkSession(session);
      if (!this.hasChallenge) throw new Error("no active challenge");
      let validatingReply = false;
      try {
        await session.setSharedKey(pin);
        this._checkSession(session);
        const m = await session.computeM();
        this._checkSession(session);
        const reply = await this._send(Command.HANDSHAKE, {
          msg: {
            QID: "m2",
            PAKE: jsonToBase64({
              TID: this.session.username,
              MSG: MSGType.ClientVerification,
              M: this.session.serialize(m, false),
            }),
          },
        }, 5000, deadlineMs);
        this._checkSession(session);
        validatingReply = true;
        const pake = parsePake(reply);
        if (pake.TID !== this.session.username) throw new Error("session mismatch");
        if (String(pake.MSG) !== String(MSGType.ServerVerification)) throw new Error("unexpected handshake reply");
        if (Number.isInteger(pake.ErrCode) && pake.ErrCode !== 0) validatingReply = false;
        if (pake.ErrCode === 1) throw new Error("Incorrect code.");
        if (pake.ErrCode !== 0 && pake.ErrCode !== undefined) throw new Error("verification failed");
        if (typeof pake.HAMK !== "string") throw new Error("invalid verification");
        const hamk = await session.computeHMAC(m);
        this._checkSession(session);
        if (!constantTimeEqual(this.session.deserialize(pake.HAMK), hamk)) throw new Error("verification failed");
        this._challengeAt = 0;
        this._setState(State.Unlocked);
      } catch (error) {
        if (this.session === session) {
          if (validatingReply) this._retirePort(error);
          else {
            this._resetSession();
            this._setState(State.NeedsPin);
          }
          if (error?.message === "Request expired.") throw error;
          const failure = new Error(error?.message === "Incorrect code." ? "Incorrect code." : "Verification failed.");
          failure.code = "verification_failed";
          throw failure;
        }
        throw new Error("Apple Passwords locked.");
      }
    }, deadlineMs);
  }

  lock() {
    if (this.port && (this._challengePending || this._challengeAt || this._waiters.has(Command.HANDSHAKE))) {
      try {
        this.port.postMessage({ cmd: Command.DID_CANCEL_PIN_PAIRING });
      } catch {}
    }
    this._resetSession();
    this._setState(this.port ? State.NeedsPin : State.Disconnected);
  }

  cancelChallenge() {
    this.lock();
  }

  async _decryptReply(session, reply, allowPlain = false) {
    this._checkSession(session);
    try {
      const payload = typeof reply.payload === "string" ? parseObject(reply.payload) : reply.payload;
      if (allowPlain && payload?.SMSG === undefined) {
        const result = payload ?? reply;
        if (!isObject(result)) throw new Error("invalid helper response");
        return result;
      }
      let smsg = payload?.SMSG;
      if (typeof smsg === "string") smsg = parseObject(smsg);
      if (!isObject(smsg) || typeof smsg.TID !== "string" || typeof smsg.SDATA !== "string" ||
          smsg.TID !== session.username) throw new Error("invalid encrypted reply");
      const decrypted = await session.decrypt(session.deserialize(smsg.SDATA));
      this._checkSession(session);
      return parseReplyBytes(decrypted);
    } catch (error) {
      if (this.session === session) this._retirePort(error);
      throw error;
    }
  }

  async _encryptedQuery(cmd, tabId, hostname, payloadBody, timeoutMs, deadlineMs) {
    const session = this.session;
    const sdata = session.serialize(await session.encrypt(payloadBody));
    this._checkSession(session);
    const body = {
      tabId,
      frameId: 0,
      payload: { QID: QueryId[cmd], SMSG: JSON.stringify({ TID: this.session.username, SDATA: sdata }) },
    };
    if (hostname != null) body.url = hostname;
    const reply = await this._send(cmd, body, timeoutMs, deadlineMs);
    return this._decryptReply(session, reply);
  }

  async getLoginNamesForURL(tabId, url, deadlineMs) {
    return (await this.getLogins(tabId, url, deadlineMs)).logins;
  }

  async getLogins(tabId, url, deadlineMs) {
    validateTarget(tabId, url);
    if (!this.ready) throw new Error("not unlocked");
    const { hostname } = new URL(url);
    return this._withLock(async () => {
      const res = await this._encryptedQuery(
        Command.GET_LOGIN_NAMES_FOR_URL,
        tabId,
        hostname,
        { ACT: Action.GHOST_SEARCH, URL: hostname },
        5000,
        deadlineMs,
      );
      const requiresAuth = !!res.RequiresUserAuthenticationToFill;
      if (res.STATUS === QueryStatus.NoResults) return { logins: [], requiresAuth };
      if (res.STATUS !== QueryStatus.Success) throw new Error("Apple Passwords query failed");
      const logins = replyEntries(res.Entries).map((e) => ({ username: e.USR || "", sites: e.sites || [] }));
      return { logins, requiresAuth };
    }, deadlineMs);
  }

  async getPasswordForLoginName(tabId, url, username, deadlineMs) {
    validateTarget(tabId, url);
    if (!isValidUsername(username)) throw new Error("invalid username");
    if (!this.ready) throw new Error("not unlocked");
    const { hostname } = new URL(url);
    return this._withLock(async () => {
      const res = await this._encryptedQuery(
        Command.GET_PASSWORD_FOR_LOGIN_NAME,
        tabId,
        hostname,
        { ACT: Action.SEARCH, URL: hostname, USR: username },
        AUTH_TIMEOUT_MS,
        deadlineMs,
      );
      if (res.STATUS === QueryStatus.Success) {
        const matches = replyEntries(res.Entries).filter((entry) => (entry.USR || "") === username);
        const [entry] = matches;
        if (!entry || matches.some((match) => match.PWD !== entry.PWD)) return null;
        return { username, password: entry.PWD || "", sites: entry.sites || [] };
      }
      if (res.STATUS === QueryStatus.NoResults) return null;
      throw new Error(`Apple Passwords read failed (${res.STATUS})`);
    }, deadlineMs);
  }

  async saveLogin(tabId, url, username, password, deadlineMs) {
    validateTarget(tabId, url);
    if (!isValidUsername(username)) throw new Error("invalid username");
    if (!isValidPassword(password)) throw new Error("invalid password");
    if (!this.ready) throw new Error("not unlocked");
    if (this._waiters.has(Command.SET_PASSWORD_FOR_LOGIN_NAME_URL)) throw new Error("request already in flight");
    const { hostname } = new URL(url);
    return this._withLock(async () => {
      const session = this.session;
      const sdata = session.serialize(
        await session.encrypt({
          ACT: Action.MAYBE_ADD,
          URL: "",
          USR: "",
          PWD: "",
          NURL: hostname,
          NUSR: username,
          NPWD: password,
        }),
      );
      this._checkSession(session);
      try {
        const reply = await this._send(
          Command.SET_PASSWORD_FOR_LOGIN_NAME_URL,
          {
            tabId,
            frameId: 0,
            payload: { QID: "CmdNewAccount4URL", SMSG: JSON.stringify({ TID: this.session.username, SDATA: sdata }) },
          },
          3000,
          deadlineMs,
        );
        this._checkSession(session);
        const res = await this._decryptReply(session, reply, true);
        if (reply.error || res.error ||
            [reply.STATUS, res.STATUS].some((status) =>
              status !== undefined && status !== QueryStatus.Success && status !== QueryStatus.NoResults)) {
          throw new Error("Apple Passwords save failed");
        }
        return { confirmed: res.STATUS === QueryStatus.Success && reply.STATUS !== QueryStatus.NoResults };
      } catch (error) {
        if (!(error instanceof HelperTimeout)) throw error;
        this._checkSession(session);
        return { confirmed: false };
      }
    }, deadlineMs);
  }

  async getOneTimeCodes(tabId, url, deadlineMs) {
    validateTarget(tabId, url);
    if (!this.ready) throw new Error("not unlocked");
    if (this.capabilities?.canFillOneTimeCodes !== true) return { entries: [], requiresAuth: false };
    return this._withLock(async () => {
      const res = await this._encryptedQuery(
        Command.GET_ONE_TIME_CODES,
        tabId,
        null,
        { ACT: Action.GHOST_SEARCH, TYPE: "oneTimeCodes", frameURLs: [url] },
        8000,
        deadlineMs,
      );
      const requiresAuth = !!res.RequiresUserAuthenticationToFill;
      if (res.STATUS === QueryStatus.Success) return { entries: normalizeOtpEntries(res.Entries), requiresAuth };
      if (res.STATUS === QueryStatus.NoResults) return { entries: [], requiresAuth };
      throw new Error(`Apple Passwords code query failed (${res.STATUS})`);
    }, deadlineMs);
  }

  async readOneTimeCode(tabId, url, username, deadlineMs) {
    validateTarget(tabId, url);
    if (!isValidUsername(username)) throw new Error("invalid username");
    if (!this.ready) throw new Error("not unlocked");
    const body = { ACT: Action.SEARCH, TYPE: "oneTimeCodes", frameURLs: [url] };
    if (username) body.username = username;
    return this._withLock(async () => {
      const res = await this._encryptedQuery(Command.DID_FILL_ONE_TIME_CODE, tabId, null, body, AUTH_TIMEOUT_MS, deadlineMs);
      if (res.STATUS === QueryStatus.Success) return normalizeOtpEntries(res.Entries);
      if (res.STATUS === QueryStatus.NoResults) return [];
      throw new Error(`Apple Passwords code read failed (${res.STATUS})`);
    }, deadlineMs);
  }

  launchPasswordsApp({ searchUrl, newPasswordUrl } = {}) {
    if (!this.port) throw new Error("not connected");
    const msg = { cmd: Command.LAUNCH_PASSWORDS_APP };
    for (const url of [searchUrl, newPasswordUrl]) {
      if (url !== undefined && !isAllowedOriginUrl(url)) throw new Error("disallowed url");
    }
    if (newPasswordUrl) msg.newPasswordWithSuggestedURL = newPasswordUrl;
    else if (searchUrl) msg.searchQueryURL = searchUrl;
    this.port.postMessage(msg);
  }
}
