import { lstatSync, realpathSync } from "node:fs";
import { dirname } from "node:path";
import { createConnection, type Socket } from "node:net";
import { type BrowserSeen, browserSeen, comparableDir, type DataTarget } from "./browser-process.ts";
import { scopedSeen, type SeenProbe, type StartupWatch, starting, SYSTEM_WATCH, whileStarting } from "./startup.ts";
import { peerUid } from "./libc.ts";
import { Connection, type EventLine, Stop } from "./connection.ts";
import { field, object, same, type Value } from "./json.ts";
import { baseName, errnoOf, join, purePath, envSet, expandUser, home, strerror, uid } from "./paths.ts";
import { MIN_APP_PROTOCOL, PROTOCOL, SOCKET_FILE } from "./protocol.ts";
import { toStderr } from "./printable.ts";
import { cachedCaller } from "./caller.ts";
import { controlFilePath } from "./socket-folder.ts";
import { strOf } from "./util/repr.ts";
import { truthy } from "./util/values.ts";

export const NOT_REACHABLE = "Can't reach Radian. Open it, and turn on Settings > Tweaks > Agents > Command Line.";
const SUN_PATH_MAX = 103;
const CONNECT_TIMEOUT = 5;
export type HelloWait = { noticeAfter: number; limit: number; say: (line: string) => void };
export const HELLO_WAIT: HelloWait = {
  noticeAfter: CONNECT_TIMEOUT,
  limit: 70,
  say: (line) => void toStderr(line),
};
export const HELLO_NOTICE = "radian: Radian hasn't answered yet.\n";
export const CALL_TIMEOUT = 30;
const ENOENT = 2;
const ENOTDIR = 20;
const ECONNREFUSED = 61;
const EPERM = 1;
const EACCES = 13;

export type Failure =
  | { kind: "unreachable"; message: string; sent: boolean; missing?: true }
  | { kind: "incompatible"; message: string }
  | { kind: "invalid"; message: string }
  | { kind: "method"; code: string; message: string }
  | { kind: "interrupted" };

export class Unsendable extends Error {}

const LONE_SURROGATE = /[\ud800-\udbff](?![\udc00-\udfff])|(?<![\ud800-\udbff])[\udc00-\udfff]/u;

function unsendable(value: Value): boolean {
  if (typeof value === "string") return LONE_SURROGATE.test(value);
  if (Array.isArray(value)) return value.some(unsendable);
  if (value instanceof Map) return [...value].some(([key, item]) => LONE_SURROGATE.test(key) || unsendable(item));
  return false;
}

export class ControlFailure extends Error {
  constructor(readonly failure: Failure) {
    super(failure.kind);
  }
}

export function errorCode(failure: Failure): string | undefined {
  if (failure.kind === "unreachable") return failure.sent ? "connection_dropped" : "unreachable";
  if (failure.kind === "invalid") return "connection_dropped";
  return failure.kind === "incompatible" ? "unsupported_protocol" : undefined;
}

function unreachable(detail?: string): ControlFailure {
  return new ControlFailure({ kind: "unreachable", message: detail === undefined ? NOT_REACHABLE : `${NOT_REACHABLE} (${detail})`, sent: false });
}

function marked(error: unknown, sent: boolean): unknown {
  if (error instanceof ControlFailure && error.failure.kind === "unreachable") return new ControlFailure({ ...error.failure, sent });
  return error;
}

let installed: string | undefined;

/** Beside the bin folder this program is in, because RadianTweaks can be installed in a folder of its own for tests. */
export function installedDataDir(): string {
  if (installed === undefined) {
    const program = realpathSync(process.execPath);
    installed = baseName(program) === "radian" ? join(dirname(dirname(program)), "cli") : join(home(), "Library", "Application Support", "RadianTweaks", "cli");
  }
  return installed;
}

export function namedDataRoot(dataDir: string | undefined): string | undefined {
  const root = dataDir !== undefined && dataDir !== "" ? dataDir : envSet("RADIAN_DATA_DIR");
  return root === undefined ? undefined : purePath(expandUser(root));
}

export function dataRoot(dataDir: string | undefined): string {
  return namedDataRoot(dataDir) ?? installedDataDir();
}

export function dataTarget(dataDir: string | undefined): DataTarget {
  const named = namedDataRoot(dataDir);
  return { root: named ?? installedDataDir(), isDefault: named === undefined };
}

export function socketFile(dataDir: string | undefined): string {
  return join(dataRoot(dataDir), SOCKET_FILE);
}

export const STILL_STARTING = "Radian is still starting and hasn't opened its control connection yet; run the command again in a few seconds.";

export function missingControl(name: string, seen: BrowserSeen = browserSeen()): string {
  if (!seen.running) return NOT_REACHABLE;
  if (starting(seen)) return STILL_STARTING;
  const missing = name === SOCKET_FILE ? "no control socket was found" : `${name} is missing`;
  return `Radian is running, but ${missing}. Turn on Settings > Tweaks > Agents > Command Line. If you just did, or just opened Radian, try again.`;
}

export function controlMissing(error: unknown): boolean {
  return error instanceof ControlFailure && error.failure.kind === "unreachable" && error.failure.missing === true;
}

function socketMissing(path: string, seen: SeenProbe): ControlFailure {
  const folder = path.slice(0, path.lastIndexOf("/")) || "/";
  let detail = missingSocketDetail(path);
  try {
    const info = lstatSync(controlFilePath(folder));
    if (!info.isFile()) detail += ", RadianControl.json isn't a regular file";
    else if (info.uid !== uid()) detail += ", RadianControl.json belongs to another user";
    else if ((info.mode & 0o7777) !== 0o600) detail += ", RadianControl.json must be mode 0600";
  } catch (error) {
    if (errnoOf(error) === EACCES) detail += ", permission denied checking RadianControl.json";
  }
  return new ControlFailure({ kind: "unreachable", message: `${missingControl(SOCKET_FILE, seen())} (${detail})`, sent: false, missing: true });
}

export function missingSocketDetail(path: string): string {
  const at = path.lastIndexOf("/");
  const folder = at <= 0 ? "/" : path.slice(0, at);
  const name = path.slice(at + 1);
  let info;
  try {
    info = lstatSync(folder);
  } catch (error) {
    return `no ${name} in ${folder} (${strerror(errnoOf(error))})`;
  }
  if (!info.isDirectory()) return `${folder} isn't a real folder, so Radian won't open ${name} there`;
  if (info.uid !== uid()) return `${folder} belongs to another user, so Radian won't open ${name} there`;
  if ((info.mode & 0o022) !== 0) return `others can write to ${folder} (mode ${(info.mode & 0o7777).toString(8).padStart(4, "0")}), so Radian won't open ${name} there; run chmod go-w on it`;
  return `no ${name} in ${folder}`;
}

function socketRefusal(path: string, errno: number): string {
  const reason = `${path}: ${strerror(errno)}`;
  return errno === EPERM || errno === EACCES ? `${reason}; a sandbox or the folder's permissions may be blocking it` : reason;
}

function seconds(value: number): string {
  return String(value);
}

export function socketTarget(path: string): DataTarget {
  const root = path.slice(0, path.lastIndexOf("/")) || "/";
  return { root, isDefault: comparableDir(installedDataDir()) === comparableDir(root) };
}

export function checkSocket(path: string, seen: SeenProbe = scopedSeen(socketTarget(path))): void {
  const size = Buffer.byteLength(path);
  if (size > SUN_PATH_MAX) {
    throw new ControlFailure({
      kind: "unreachable",
      message: `the control socket path is ${size} bytes, over the ${SUN_PATH_MAX} a Unix socket allows: ${path}; use a shorter data dir`,
      sent: false,
    });
  }
  const name = baseName(path);
  let info;
  try {
    info = lstatSync(path);
  } catch (error) {
    const errno = errnoOf(error);
    if (errno === ENOENT || errno === ENOTDIR) throw socketMissing(path, seen);
    throw unreachable(socketRefusal(path, errno));
  }
  if (!info.isSocket()) throw unreachable(`${name} isn't a socket`);
  if (info.uid !== uid()) throw unreachable(`${name} belongs to another user`);
}

function connectSocket(path: string, timeout: number, seen: SeenProbe): Promise<Socket> {
  const name = baseName(path);
  return new Promise((resolve, reject) => {
    const socket = createConnection({ path, allowHalfOpen: true });
    const timer = setTimeout(() => {
      socket.destroy();
      reject(unreachable(`${name} didn't accept in ${seconds(timeout)} s`));
    }, timeout * 1000);
    socket.once("connect", () => {
      clearTimeout(timer);
      socket.removeAllListeners("error");
      resolve(socket);
    });
    socket.once("error", (error) => {
      clearTimeout(timer);
      const errno = errnoOf(error);
      socket.destroy();
      if (errno === ECONNREFUSED) reject(unreachable(`nothing accepts on ${path}`));
      else reject(errno === ENOENT ? socketMissing(path, seen) : unreachable(socketRefusal(path, errno)));
    });
  });
}

let interruptedFlag = false;
let wakeAll: (() => void) | undefined;

export function interrupted(): boolean {
  return interruptedFlag;
}

const interruptWakers = new Set<() => void>();

export function wakeInterruptWaiters(): void {
  wakeAll?.();
  for (const wake of [...interruptWakers]) wake();
}

export function interruptSubscription(): (wake: (() => void) | undefined) => void {
  let current: (() => void) | undefined;
  return (wake) => {
    if (current !== undefined) interruptWakers.delete(current);
    current = wake;
    if (wake !== undefined) interruptWakers.add(wake);
  };
}

function onInterrupt(): void {
  interruptedFlag = true;
  wakeInterruptWaiters();
}

export function wakeOnInterrupt(wake: (() => void) | undefined): void {
  wakeAll = wake;
}

export function catchInterrupts(): () => void {
  process.on("SIGINT", onInterrupt);
  return () => {
    process.off("SIGINT", onInterrupt);
  };
}

async function callOn(connection: Connection, method: string, params: Value | undefined, timeout: number, requireOutcome = false): Promise<Value> {
  let reply: Value;
  try {
    reply = await connection.request(method, params, timeout);
  } catch (error) {
    if (!(error instanceof Stop)) throw error;
    if (error.kind === "interrupted") throw new ControlFailure({ kind: "interrupted" });
    if (error.kind === "too_long") throw new ControlFailure({ kind: "method", code: "bad_request", message: error.reason });
    if (error.kind === "turned_away") throw new ControlFailure({ kind: "unreachable", message: turnedAwayText(error.code, error.reason), sent: false });
    throw new ControlFailure({ kind: "unreachable", message: `${NOT_REACHABLE} (${error.reason})`, sent: error.kind !== "closed" });
  }
  const error = field(reply, "error");
  if (error !== undefined) throw new ControlFailure(methodFailure(error));
  const result = field(reply, "result");
  if (requireOutcome && result === undefined) {
    throw new ControlFailure({ kind: "invalid", message: `Radian's answer to ${method} had neither a result nor an error` });
  }
  return result ?? null;
}

export function turnedAwayText(code: string, message: string): string {
  return code === "refused" ? `Radian didn't let this program control it (${message})` : `${NOT_REACHABLE} (${message})`;
}

function methodFailure(error: Value): Failure {
  const code = field(error, "code");
  const message = field(error, "message");
  return { kind: "method", code: truthy(code) ? strOf(code) : "failed", message: truthy(message) ? strOf(message) : "failed" };
}

function spokenProtocol(info: Value): string {
  const spoken = field(info, "protocol");
  return typeof spoken === "bigint" ? spoken.toString() : "1";
}

async function hello(connection: Connection, name: string, callerWire: Value, wait: HelloWait): Promise<void> {
  let info: Value;
  const noticeTimer = setTimeout(() => wait.say(HELLO_NOTICE), wait.noticeAfter * 1000);
  try {
    info = await callOn(connection, "hello", object([["caller", callerWire], ["protocol", BigInt(PROTOCOL)]]), wait.limit);
  } catch (error) {
    if (!(error instanceof ControlFailure)) throw error;
    const failure = error.failure;
    if (failure.kind === "method" && failure.code === "unsupported_protocol") throw new ControlFailure({ kind: "incompatible", message: failure.message });
    if (failure.kind === "method") throw unreachable(`hello failed: ${failure.message}`);
    throw marked(error, false);
  } finally {
    clearTimeout(noticeTimer);
  }
  if (!same(field(info, "app"), "Radian")) throw unreachable(`something other than Radian answers on ${name}`);
  const spoken = spokenProtocol(info);
  if (BigInt(spoken) < BigInt(MIN_APP_PROTOCOL)) {
    const version = field(info, "version");
    const shown = version === undefined ? "" : strOf(version);
    throw new ControlFailure({
      kind: "incompatible",
      message: `Radian ${shown} speaks control protocol ${spoken}, and this radian needs ${MIN_APP_PROTOCOL} or later: update Radian`,
    });
  }
}

function peerOf(fd: number): number | undefined {
  try {
    return peerUid(fd);
  } catch {
    return undefined;
  }
}

export class Session {
  constructor(
    private readonly connection: Connection,
  ) {}

  async call(method: string, params: Value | undefined, timeout: number = CALL_TIMEOUT, requireOutcome = false): Promise<Value> {
    return callOn(this.connection, method, params, timeout, requireOutcome);
  }

  async nextEvent(): Promise<EventLine> {
    try {
      return await this.connection.nextEvent();
    } catch (error) {
      if (!(error instanceof Stop)) throw error;
      if (error.kind === "interrupted") throw new ControlFailure({ kind: "interrupted" });
      throw new ControlFailure({ kind: "unreachable", message: `${NOT_REACHABLE} (${error.reason})`, sent: false });
    }
  }

  takeDropped(): number {
    return this.connection.takeDropped();
  }
}

export async function withSession<T>(dataDir: string | undefined, work: (session: Session) => Promise<T>, wait: HelloWait = HELLO_WAIT, watch: StartupWatch = SYSTEM_WATCH): Promise<T> {
  const path = socketFile(dataDir);
  const socket = await whileStarting(
    (seen) => {
      if (interrupted()) throw new ControlFailure({ kind: "interrupted" });
      checkSocket(path, seen);
      return connectSocket(path, CONNECT_TIMEOUT, seen);
    },
    controlMissing,
    watch,
    dataTarget(dataDir),
  );
  const name = baseName(path);
  const subscription = interruptSubscription();
  let connection: Connection | undefined;
  try {
    const fd = (socket as unknown as { _handle?: { fd?: number } })._handle?.fd;
    const peer = typeof fd === "number" ? peerOf(fd) : undefined;
    if (interrupted()) throw new ControlFailure({ kind: "interrupted" });
    if (peer === undefined || typeof fd !== "number") throw unreachable(`${name} couldn't check who serves it`);
    if (peer !== uid()) throw unreachable(`${name} is served by another user`);
    connection = new Connection(socket, fd, interrupted, subscription);
    await hello(connection, name, cachedCaller(), wait);
    connection.greeted();
    return await work(new Session(connection));
  } finally {
    subscription(undefined);
    connection?.close();
    socket.destroy();
  }
}

export async function call(dataDir: string | undefined, method: string, params: Value | undefined, timeout: number = CALL_TIMEOUT, requireOutcome = false): Promise<Value> {
  return withSession(dataDir, async (session) => {
    if (params !== undefined && unsendable(params)) throw new Unsendable();
    return session.call(method, params, timeout, requireOutcome);
  });
}
