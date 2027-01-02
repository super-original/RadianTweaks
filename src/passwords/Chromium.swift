// Browsers made from Chromium: controlled over a pipe with --remote-debugging-pipe.
import Foundation

let chromiumID = "pejdijmoenmkgeppbflobdenhhabjlaj"
let bridgePushBinding = "__rtBridgePush"

func launchChromium(executable: String, profileDir: String) throws -> (pid: pid_t, bridge: ChromiumBridge) {
    var p2c: [Int32] = [0, 0]
    var c2p: [Int32] = [0, 0]
    guard pipe(&p2c) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    guard pipe(&c2p) == 0 else {
        close(p2c[0]); close(p2c[1])
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }

    // Ensure child ends are >= 10 before dup2(src, 3/4) so src != dst and FD_CLOEXEC clears cleanly.
    let childRead = fcntl(p2c[0], F_DUPFD_CLOEXEC, 10)
    let childWrite = fcntl(c2p[1], F_DUPFD_CLOEXEC, 10)
    close(p2c[0])
    close(c2p[1])
    _ = fcntl(p2c[1], F_SETFD, FD_CLOEXEC)
    _ = fcntl(c2p[0], F_SETFD, FD_CLOEXEC)
    guard childRead >= 0, childWrite >= 0 else {
        close(p2c[1]); close(c2p[0])
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }

    var fa: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&fa)
    posix_spawn_file_actions_addopen(&fa, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&fa, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_addopen(&fa, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_adddup2(&fa, childRead, 3)
    posix_spawn_file_actions_adddup2(&fa, childWrite, 4)

    var attr: posix_spawnattr_t?
    posix_spawnattr_init(&attr)
    // This ignores some signals, which the browser would inherit.
    var signals = sigset_t()
    sigemptyset(&signals)
    for number in [SIGTERM, SIGINT, SIGPIPE] { sigaddset(&signals, number) }
    disclaim(&attr)
    posix_spawnattr_setsigdefault(&attr, &signals)
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF))

    let argvStrings = [
        executable,
        "--user-data-dir=\(profileDir)",
        "--headless=new",
        "--no-first-run",
        "--no-default-browser-check",
        "--disable-default-apps",
        "--disable-sync",
        "--disable-background-timer-throttling",
        "--disable-backgrounding-occluded-windows",
        "--disable-renderer-backgrounding",
        "--remote-debugging-pipe",
        // The updater would take the copy for the browser you use, and that for uninstalled when the copy is gone.
        "--disable-updater-scheduler",
        "--disable-component-update",
        "--disable-background-networking",
        "--use-mock-keychain",  // or it may ask for the one of your own profile
    ]
    var argv: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) } + [nil]
    var envp: [UnsafeMutablePointer<CChar>?] = sanitizedEnvironment().map { strdup("\($0.key)=\($0.value)") } + [nil]

    var pid: pid_t = 0
    let rc = posix_spawn(&pid, executable, &fa, &attr, &argv, &envp)
    for ptr in argv { free(ptr) }
    for ptr in envp { free(ptr) }
    posix_spawn_file_actions_destroy(&fa)
    posix_spawnattr_destroy(&attr)
    close(childRead)
    close(childWrite)

    guard rc == 0 else {
        close(p2c[1]); close(c2p[0])
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(rc))
    }
    let bridge = ChromiumBridge(writePipe: p2c[1], readPipe: c2p[0])
    bridge.start()
    return (pid, bridge)
}

final class ChromiumBridge: Bridge {
    private let writePipe: Int32
    private let readPipe: Int32
    private let state = NSLock()
    private let writing = NSLock()
    private var nextID = 1
    private var waiters: [Int: ([String: Any]?) -> Void] = [:]
    private var closed = false
    private let workerReadySem = DispatchSemaphore(value: 0)
    private var workerSessionID: String?
    private var workerTargetID: String?
    private var attaching = false
    private var startupSignaled = false

    init(writePipe: Int32, readPipe: Int32) {
        self.writePipe = writePipe
        self.readPipe = readPipe
    }

    func start() {
        Thread.detachNewThread { self.readLoop() }
    }

    func connect(extension path: String) -> String? {
        let reply = sendSync(method: "Extensions.loadUnpacked", params: ["path": path], timeout: 30)
        guard (reply?["result"] as? [String: Any])?["id"] as? String == chromiumID else {
            return (reply?["error"] as? [String: Any])?["message"] as? String ?? "It didn’t load the extension."
        }
        return discoverAndAttachWorker(timeout: 12) ? nil : "The extension didn’t start."
    }

    func lock() {
        guard let sessionId = currentSessionID() else { return }
        _ = sendSync(method: "Runtime.evaluate", params: ["expression": lockExpression, "awaitPromise": true, "returnByValue": true], sessionId: sessionId, timeout: 0.4)
    }

    func close() {
        state.lock()
        if closed {
            state.unlock()
            return
        }
        closed = true
        let pending = waiters
        waiters.removeAll()
        workerSessionID = nil
        workerTargetID = nil
        let needSignal = !startupSignaled
        startupSignaled = true
        state.unlock()

        writing.lock()
        Darwin.close(writePipe)
        Darwin.close(readPipe)
        writing.unlock()

        for cb in pending.values { cb(nil) }
        if needSignal { workerReadySem.signal() }
    }

    func currentSessionID() -> String? {
        state.lock()
        defer { state.unlock() }
        return workerSessionID
    }

    @discardableResult
    func send(method: String, params: [String: Any] = [:], sessionId: String? = nil, completion: @escaping ([String: Any]?) -> Void) -> Int {
        state.lock()
        if closed {
            state.unlock()
            completion(nil)
            return 0
        }
        let id = nextID
        nextID += 1
        waiters[id] = completion
        state.unlock()

        var payload: [String: Any] = ["id": id, "method": method, "params": params]
        if let sessionId { payload["sessionId"] = sessionId }
        guard var data = try? JSONSerialization.data(withJSONObject: payload) else {
            state.lock()
            waiters.removeValue(forKey: id)
            state.unlock()
            completion(nil)
            return id
        }
        data.append(0)

        writing.lock()
        let ok = writeExact(fd: writePipe, data: data)
        writing.unlock()
        if !ok {
            state.lock()
            waiters.removeValue(forKey: id)
            state.unlock()
            completion(nil)
        }
        return id
    }

    func sendSync(method: String, params: [String: Any] = [:], sessionId: String? = nil, timeout: TimeInterval = 10) -> [String: Any]? {
        let done = DispatchSemaphore(value: 0)
        var result: [String: Any]?
        let id = send(method: method, params: params, sessionId: sessionId) { result = $0; done.signal() }
        guard done.wait(timeout: .now() + timeout) == .success else {
            state.lock()
            waiters.removeValue(forKey: id)
            state.unlock()
            return nil
        }
        return result
    }

    private func readLoop() {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = Darwin.read(readPipe, &chunk, chunk.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            buffer.append(chunk, count: n)
            while let nul = buffer.firstIndex(of: 0) {
                let frame = buffer.subdata(in: 0..<nul)
                buffer.removeSubrange(0...nul)
                if frame.count > maxFrameBytes {
                    close()
                    return
                }
                if frame.isEmpty { continue }
                guard let msg = try? JSONSerialization.jsonObject(with: frame) as? [String: Any] else { continue }
                handle(msg)
            }
            if buffer.count > maxFrameBytes {
                close()
                return
            }
        }
        close()
    }

    private func handle(_ msg: [String: Any]) {
        if let id = msg["id"] as? Int {
            state.lock()
            let cb = waiters.removeValue(forKey: id)
            state.unlock()
            cb?(msg)
            return
        }
        guard let method = msg["method"] as? String else { return }
        let params = msg["params"] as? [String: Any] ?? [:]

        if method == "Runtime.bindingCalled", params["name"] as? String == bridgePushBinding,
           msg["sessionId"] as? String == currentSessionID(), let event = params["payload"] as? String {
            return emitEvent(event)
        }

        if method == "Target.targetCreated",
           let targetInfo = params["targetInfo"] as? [String: Any],
           let type = targetInfo["type"] as? String, type == "service_worker",
           let url = targetInfo["url"] as? String, url.hasPrefix("chrome-extension://\(chromiumID)/"),
           let targetId = targetInfo["targetId"] as? String {
            DispatchQueue.global(qos: .userInitiated).async {
                _ = self.attachWorker(targetId: targetId)
            }
            return
        }

        if method == "Target.detachedFromTarget",
           let detachedSession = params["sessionId"] as? String {
            state.lock()
            if workerSessionID == detachedSession {
                workerSessionID = nil
                workerTargetID = nil
            }
            state.unlock()
            return
        }
    }

    func attachWorker(targetId: String) -> Bool {
        state.lock()
        if closed || attaching {
            state.unlock()
            return false
        }
        if workerTargetID == targetId && workerSessionID != nil {
            state.unlock()
            return true
        }
        attaching = true
        state.unlock()

        defer {
            state.lock()
            attaching = false
            state.unlock()
        }

        guard let reply = sendSync(method: "Target.attachToTarget", params: ["targetId": targetId, "flatten": true], timeout: 5),
              let result = reply["result"] as? [String: Any],
              let sessionId = result["sessionId"] as? String else { return false }

        // The extension of the hidden browser, never one of Radian's pages.
        guard sendSync(method: "Runtime.enable", sessionId: sessionId, timeout: 5)?["error"] == nil,
              sendSync(method: "Runtime.addBinding", params: ["name": bridgePushBinding], sessionId: sessionId, timeout: 5)?["error"] == nil else {
            return false
        }

        var ready = false
        for _ in 0..<50 {
            if let eval = sendSync(
                method: "Runtime.evaluate",
                params: ["expression": "typeof globalThis.__rtBridgeHandle === 'function'", "returnByValue": true],
                sessionId: sessionId,
                timeout: 2
            ),
               let res = eval["result"] as? [String: Any],
               let remote = res["result"] as? [String: Any],
               (remote["value"] as? Bool) == true {
                ready = true
                break
            }
            usleep(100_000)
        }
        guard ready else { return false }

        state.lock()
        workerTargetID = targetId
        workerSessionID = sessionId
        let needSignal = !startupSignaled
        startupSignaled = true
        state.unlock()
        if needSignal { workerReadySem.signal() }
        return true
    }

    func discoverAndAttachWorker(timeout: TimeInterval = 12) -> Bool {
        _ = sendSync(method: "Target.setDiscoverTargets", params: ["discover": true], timeout: 5)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if currentSessionID() != nil { return true }
            if let reply = sendSync(method: "Target.getTargets", timeout: 3),
               let result = reply["result"] as? [String: Any],
               let infos = result["targetInfos"] as? [[String: Any]] {
                for info in infos {
                    if (info["type"] as? String) == "service_worker",
                       let url = info["url"] as? String, url.hasPrefix("chrome-extension://\(chromiumID)/"),
                       let targetId = info["targetId"] as? String,
                       attachWorker(targetId: targetId) {
                        return true
                    }
                }
            }
            if workerReadySem.wait(timeout: .now() + 0.15) == .success {
                return currentSessionID() != nil
            }
        }
        return currentSessionID() != nil
    }

    func invoke(_ request: String, id: Any) {
        guard let sessionId = currentSessionID() ?? (discoverAndAttachWorker(timeout: 3) ? currentSessionID() : nil) else {
            return replyError(id, "Passwords bridge worker isn’t ready.")
        }
        send(method: "Runtime.evaluate", params: ["expression": bridgeExpression(request), "awaitPromise": true, "returnByValue": true], sessionId: sessionId) { reply in
            let result = reply?["result"] as? [String: Any]
            let value = result?["exceptionDetails"] == nil ? (result?["result"] as? [String: Any])?["value"] as? String : nil
            emitReply(value, id: id)
        }
    }
}
