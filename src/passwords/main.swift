// apple-passwords runs a browser Apple has approved, without a window and with a profile of its own, because
// Apple's Passwords helper only answers those. Our extension in it, under the ID of Apple's own, talks to the
// helper, and this passes messages between the extension and Radian. Nothing listens on a port.

import AppKit
import CryptoKit
import Darwin
import MachO
import Security

let maxFrameBytes = 1024 * 1024
let maxEventBytes = 64 * 1024

let stdoutLock = NSLock()

func embedded(_ section: String) -> Data {
    var size: UInt = 0
    guard let start = getsectiondata(#dsohandle.assumingMemoryBound(to: mach_header_64.self), "__TEXT", section, &size) else { return Data() }
    return Data(bytes: start, count: Int(size))
}

func writeExact(fd: Int32, data: Data) -> Bool {
    var offset = 0
    return data.withUnsafeBytes { raw -> Bool in
        guard let base = raw.baseAddress else { return true }
        while offset < data.count {
            let n = Darwin.write(fd, base.advanced(by: offset), data.count - offset)
            if n > 0 { offset += n; continue }
            if n < 0 && errno == EINTR { continue }
            return false
        }
        return true
    }
}

func emitRawLine(_ data: Data) {
    guard data.count <= maxFrameBytes else { return }
    var line = data
    line.append(0x0A)
    stdoutLock.lock()
    _ = writeExact(fd: STDOUT_FILENO, data: line)
    stdoutLock.unlock()
}

func emitLine(_ object: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
    emitRawLine(data)
}

func escapeJSLineSeparators(_ text: String) -> String {
    text.replacingOccurrences(of: "\u{2028}", with: "\\u2028")
        .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
}

// MARK: Process & Filesystem Safety

/// Makes macOS see what's opened as itself, not as part of what opened it. Otherwise a browser that changes
/// its own app, which Chrome does when it starts, gets "apple-passwords was prevented from modifying apps".
@discardableResult
func disclaim(_ attributes: inout posix_spawnattr_t?) -> Bool {
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim") else { return false }
    return unsafeBitCast(symbol, to: (@convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32).self)(&attributes, 1) == 0
}

func standAlone() {
    guard !CommandLine.arguments.contains("--alone"), let path = Bundle.main.executablePath else { return }
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETEXEC))
    guard disclaim(&attributes) else { return }
    var args: [UnsafeMutablePointer<CChar>?] = [strdup(path), strdup("--alone")] + CommandLine.arguments.dropFirst().map { strdup($0) } + [nil]
    posix_spawn(nil, path, nil, &attributes, &args, environ)
}

struct ProcessIdentity: Equatable {
    let uid: uid_t
    let startSec: UInt64
    let startUsec: UInt64
    let path: String
}

func processIdentity(pid: Int32) -> ProcessIdentity? {
    var info = proc_bsdinfo()
    let infoSize = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, infoSize) == infoSize else { return nil }
    var pathBuf = [CChar](repeating: 0, count: 4096)
    guard proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count)) > 0 else { return nil }
    return ProcessIdentity(
        uid: info.pbi_uid,
        startSec: info.pbi_start_tvsec,
        startUsec: info.pbi_start_tvusec,
        path: String(cString: pathBuf)
    )
}

func processArguments(pid: Int32) -> [String]? {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size >= 4 else { return nil }
    var buf = Data(count: size)
    let ok = buf.withUnsafeMutableBytes { raw -> Bool in
        sysctl(&mib, 3, raw.baseAddress, &size, nil, 0) == 0
    }
    guard ok, size >= 4 else { return nil }
    let argc = Int(buf.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
    guard argc > 0, argc < 4096 else { return nil }
    let payload = buf.subdata(in: 4..<size)
    var index = 0
    while index < payload.count && payload[index] != 0 { index += 1 }
    while index < payload.count && payload[index] == 0 { index += 1 }
    var args: [String] = []
    args.reserveCapacity(argc)
    while args.count < argc && index < payload.count {
        let start = index
        while index < payload.count && payload[index] != 0 { index += 1 }
        args.append(String(decoding: payload[start..<index], as: UTF8.self))
        index += 1
    }
    return args.count == argc ? args : nil
}

/// Stops the browser an earlier apple-passwords left running, if the process is still that one.
func stopStaleBrowser(pidFile: String, profilesDir: String) {
    guard let text = try? String(contentsOfFile: pidFile, encoding: .utf8), let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
    stopBrowser(pid: pid, profile: profilesDir)
}

func stopBrowser(pid: pid_t, profile: String) {
    guard pid > 1, let initial = processIdentity(pid: pid), initial.uid == getuid(),
          processArguments(pid: pid)?.contains(where: { $0.contains(profile) }) == true else { return }
    for signal in [SIGTERM, SIGKILL] {
        guard processIdentity(pid: pid) == initial else { return }
        kill(pid, signal)
        for _ in 0..<20 {
            if kill(pid, 0) != 0 && errno == ESRCH { return }
            usleep(50_000)
        }
    }
}

func ensurePrivateDir(_ path: String) throws {
    var st = stat()
    if lstat(path, &st) == 0 {
        guard (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == getuid() else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM), userInfo: [NSLocalizedDescriptionKey: "Invalid permissions on \(path)"])
        }
        guard chmod(path, 0o700) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return
    }
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == getuid(), chmod(path, 0o700) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM), userInfo: [NSLocalizedDescriptionKey: "Invalid permissions on \(path)"])
    }
}

func atomicPrivateWrite(_ data: Data, to path: String) throws {
    let dir = (path as NSString).deletingLastPathComponent
    let tmp = (dir as NSString).appendingPathComponent(".\((path as NSString).lastPathComponent).tmp.\(UUID().uuidString)")
    let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    var kept = false
    defer {
        close(fd)
        if !kept { unlink(tmp) }
    }
    guard writeExact(fd: fd, data: data), fsync(fd) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
    guard rename(tmp, path) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
    kept = true
}

func sanitizedEnvironment() -> [String: String] {
    let allowed = [
        "HOME", "PATH", "TMPDIR", "USER", "LOGNAME",
        "LANG", "LC_ALL", "XPC_FLAGS", "XPC_SERVICE_NAME", "__CF_USER_TEXT_ENCODING",
    ]
    let current = ProcessInfo.processInfo.environment
    var out: [String: String] = [:]
    for key in allowed {
        if let value = current[key] { out[key] = value }
    }
    return out
}

// MARK: Bridge

/// A browser that's running, with our extension in it.
protocol Bridge: AnyObject {
    /// Loads the extension and waits for it. Returns what went wrong, if anything did.
    func connect(extension path: String) -> String?
    /// Passes a request on, and writes the answer when there is one.
    func invoke(_ request: String, id: Any)
    func lock()
    func close()
}

let lockExpression = #"globalThis.__rtBridgeHandle({"id":0,"action":"lock"})"#

func bridgeExpression(_ request: String) -> String { "globalThis.__rtBridgeHandle(\(escapeJSLineSeparators(request)))" }

func replyError(_ id: Any, _ message: String) { emitLine(["id": id, "ok": false, "error": message]) }

func emitReply(_ text: String?, id: Any) {
    guard let data = text?.data(using: .utf8), data.count <= maxFrameBytes, (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else {
        return replyError(id, "The browser didn’t answer.")
    }
    emitRawLine(data)
}

func emitEvent(_ text: String) {
    guard let data = text.data(using: .utf8), data.count <= maxEventBytes,
          let event = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["event"] as? String,
          event == "state" || event == "oneTimeCodeAvailable" else { return }
    emitRawLine(data)
}

/// Writes the extension, which is a little different for each kind of browser, and makes the profile.
/// A profile keeps a copy of the extension, so it starts over when that has changed.
func prepare(_ browser: Browser, stateDir: String) throws -> (extension: String, profile: String) {
    let folder = stateDir + "/extension", profiles = stateDir + "/profiles", profile = profiles + "/" + browser.id
    var files = ["background.js": embedded("__background_js"), "apple.js": embedded("__apple_js")]
    if browser.isFirefox {
        files["manifest.json"] = embedded("__firefox_json")
        files["background.html"] = Data("<!doctype html><meta charset=utf-8><script type=module src=background.js></script>".utf8)
    } else {
        files["manifest.json"] = embedded("__manifest_json")
    }
    var hasher = SHA256()
    for name in files.keys.sorted() { hasher.update(data: files[name]!) }
    let hash = Data(hasher.finalize().map { String(format: "%02x", $0) }.joined().utf8), hashFile = profile + "/radiantweaks-extension"

    let fm = FileManager.default
    try ensurePrivateDir(stateDir)
    try? fm.removeItem(atPath: folder)
    try ensurePrivateDir(folder)
    for (name, data) in files { try atomicPrivateWrite(data, to: folder + "/" + name) }
    try ensurePrivateDir(profiles)
    for each in try fm.contentsOfDirectory(atPath: profiles) where each != browser.id { try? fm.removeItem(atPath: profiles + "/" + each) }
    if fm.contents(atPath: hashFile) != hash { try? fm.removeItem(atPath: profile) }
    try ensurePrivateDir(profile)
    try atomicPrivateWrite(hash, to: hashFile)
    if browser.isFirefox {
        try atomicPrivateWrite(firefoxPreferences(), to: profile + "/user.js")
    } else {
        // Only Chrome and Edge look where macOS puts this.
        try ensurePrivateDir(profile + "/NativeMessagingHosts")
        let host: [String: Any] = ["name": "com.apple.passwordmanager", "description": "PasswordManagerBrowserExtensionHelper", "path": appleHelper,
                                   "type": "stdio", "allowed_origins": ["chrome-extension://\(chromiumID)/"]]
        try atomicPrivateWrite(JSONSerialization.data(withJSONObject: host), to: profile + "/NativeMessagingHosts/com.apple.passwordmanager.json")
    }
    return (folder, profile)
}

/// Stops the browser if this is gone without having done so. Not every browser notices by itself.
func guardBrowser(pid: pid_t, profile: String) {
    let guardian = Process(), alive = Pipe()
    guardian.executableURL = Bundle.main.executableURL
    guardian.arguments = ["--guard", String(pid), profile]
    guardian.standardInput = alive.fileHandleForReading
    guardian.standardOutput = FileHandle.nullDevice
    try? guardian.run()
    lifeline = alive.fileHandleForWriting
}
var lifeline: FileHandle?

func runSupervisor(stateDir: String) -> Never {
    standAlone()
    signal(SIGPIPE, SIG_IGN)

    guard stateDir.hasPrefix("/"), !stateDir.contains("\0") else {
        emitLine(["error": "Invalid Passwords state directory."])
        exit(1)
    }
    let pidFile = stateDir + "/browser.pid", copy = stateDir + "/Browser.app"

    // A browser can take seconds to notice that this is gone, so this never exits without stopping it, not even while it starts.
    // The lock is held until it has started or stopped.
    let shutdown = NSLock()
    var isStopping = false
    var running: (pid: pid_t, bridge: Bridge)?

    func stop() {
        shutdown.lock()
        defer { shutdown.unlock() }
        guard let (pid, bridge) = running else { return }
        running = nil
        bridge.close()
        kill(pid, SIGTERM)
        for _ in 0..<20 {
            if waitpid(pid, nil, WNOHANG) != 0 { break }
            usleep(50_000)
        }
        kill(pid, SIGKILL)
        waitpid(pid, nil, 0)
        unlink(pidFile)
    }
    func quit() -> Never {
        shutdown.lock()
        isStopping = true
        shutdown.unlock()
        stop()
        exit(0)
    }

    var sources: [DispatchSourceSignal] = []
    for number in [SIGTERM, SIGINT] {
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler { quit() }
        source.resume()
        sources.append(source)
    }

    stopStaleBrowser(pidFile: pidFile, profilesDir: stateDir + "/profiles/")

    let browsers = installedBrowsers(except: copy)
    if browsers.isEmpty {
        emitLine(["missing": "browser"])
        exit(1)
    }
    var problem = ""
    for browser in browsers {
        shutdown.lock()
        if isStopping { shutdown.unlock(); dispatchMain() }
        do {
            let (folder, profile) = try prepare(browser, stateDir: stateDir)
            let executable = try browser.copy(to: copy)
            let (pid, bridge) = try browser.isFirefox ? launchFirefox(executable: executable, profileDir: profile)
                                                      : launchChromium(executable: executable, profileDir: profile) as (pid_t, Bridge)
            running = (pid, bridge)
            shutdown.unlock()
            try? atomicPrivateWrite(Data("\(pid)\n".utf8), to: pidFile)
            guardBrowser(pid: pid, profile: profile)
            guard let failure = bridge.connect(extension: folder) else { break }
            problem = "\(browser.name) couldn’t be used: \(failure)"
            stop()
        } catch {
            shutdown.unlock()
            problem = "\(browser.name) couldn’t be used: \(error.localizedDescription)"
        }
    }
    shutdown.lock()
    guard let (pid, bridge) = running else {
        shutdown.unlock()
        emitLine(["error": problem])
        exit(1)
    }
    shutdown.unlock()
    emitLine(["ready": true])

    // The browser was closed, or it crashed.
    let exited = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global())
    exited.setEventHandler {
        shutdown.lock()
        let isExpected = isStopping || running == nil
        shutdown.unlock()
        if isExpected { return }
        unlink(pidFile)
        emitLine(["error": "The browser that Passwords uses closed."])
        exit(1)
    }
    exited.resume()

    // Requests from Radian, one line of JSON each.
    Thread.detachNewThread {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = Darwin.read(STDIN_FILENO, &chunk, chunk.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            buffer.append(chunk, count: n)
            while let end = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: 0..<end)
                buffer.removeSubrange(0...end)
                if line.isEmpty { continue }
                guard line.count <= maxFrameBytes,
                      let request = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      let id = request["id"], id is Int || id is String, request["action"] is String,
                      let text = String(data: line, encoding: .utf8) else {
                    emitLine(["ok": false, "error": "Invalid request."])
                    continue
                }
                bridge.invoke(text, id: id)
            }
            if buffer.count > maxFrameBytes {
                emitLine(["ok": false, "error": "Request too large."])
                buffer.removeAll(keepingCapacity: false)
            }
        }
        bridge.lock()
        quit()
    }

    withExtendedLifetime((sources, exited)) { dispatchMain() }
}

let arguments = CommandLine.arguments.filter { $0 != "--alone" }
switch (arguments.count, arguments.dropFirst().first) {
case (3, "--bridge"):
    runSupervisor(stateDir: arguments[2])
case (4, "--guard"):
    signal(SIGTERM, SIG_IGN)
    _ = FileHandle.standardInput.readDataToEndOfFile()
    if let pid = pid_t(arguments[2]) { stopBrowser(pid: pid, profile: arguments[3]) }
default:
    fputs("usage: apple-passwords --bridge <state-dir>\n", stderr)
    exit(2)
}
