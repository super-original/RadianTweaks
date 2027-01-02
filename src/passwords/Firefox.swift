// Browsers made from Firefox: controlled over a socket with the protocol of its developer tools. The socket is a
// file in a folder only you can open, and it's deleted as soon as this is connected.
import Foundation

private let firefoxID = "password-manager-firefox-extension@apple.com"
private let page = "background.html"

func firefoxPreferences() -> Data {
    let never = 20 * 24 * 60 * 60  // seconds
    let preferences: [String: Any] = [
        "devtools.debugger.remote-enabled": true, "devtools.chrome.enabled": true, "devtools.debugger.prompt-connection": false,
        // It never updates itself or its add-ons, which would also change the browser you use.
        "app.update.timerFirstInterval": never, "app.update.timerMinimumDelay": never, "app.update.background.enabled": false,
        "extensions.update.enabled": false, "extensions.systemAddon.update.enabled": false, "browser.search.update": false,
        "browser.shell.checkDefaultBrowser": false, "browser.aboutwelcome.enabled": false, "browser.startup.homepage_override.mstone": "ignore",
        "zen.welcome-screen.seen": true, "browser.startup.page": 0, "browser.newtabpage.enabled": false, "browser.newtab.preload": false,
        "browser.sessionstore.resume_from_crash": false, "toolkit.startup.max_resumed_crashes": -1, "signon.rememberSignons": false,
        "datareporting.policy.dataSubmissionEnabled": false, "toolkit.telemetry.enabled": false, "app.normandy.enabled": false,
        "network.captive-portal-service.enabled": false, "network.connectivity-service.enabled": false,
        "browser.safebrowsing.malware.enabled": false, "browser.safebrowsing.phishing.enabled": false, "media.gmp-manager.updateEnabled": false,
        "dom.ipc.processCount": 1, "dom.ipc.processPrelaunch.enabled": false, "media.rdd-process.enabled": false,
    ]
    return Data(preferences.sorted { $0.key < $1.key }.map { key, value in
        let json = try! JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)
        return "user_pref(\"\(key)\", \(String(decoding: json, as: UTF8.self)));\n"
    }.joined().utf8)
}

func launchFirefox(executable: String, profileDir: String) throws -> (pid: pid_t, bridge: Bridge) {
    // A socket's path has to be short.
    var template = Array((NSTemporaryDirectory() + "radiantweaks.XXXXXX").utf8CString)
    guard mkdtemp(&template) != nil else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    let folder = String(cString: template)

    // Unlike --headless, this also reaches a browser that restarts itself.
    var environment = sanitizedEnvironment()
    environment["MOZ_HEADLESS"] = "1"
    environment["MOZ_CRASHREPORTER_DISABLE"] = "1"

    var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?, signals = sigset_t()
    posix_spawn_file_actions_init(&actions)
    for (descriptor, flags) in [(STDIN_FILENO, O_RDONLY), (STDOUT_FILENO, O_WRONLY), (STDERR_FILENO, O_WRONLY)] {
        posix_spawn_file_actions_addopen(&actions, descriptor, "/dev/null", flags, 0)
    }
    posix_spawnattr_init(&attributes)
    sigemptyset(&signals)
    for number in [SIGTERM, SIGINT, SIGPIPE] { sigaddset(&signals, number) }
    disclaim(&attributes)
    posix_spawnattr_setsigdefault(&attributes, &signals)
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF))
    // An empty window instead of the browser's own, which would take as much memory as everything else. Without any, extensions don't start.
    let words = [executable, "--headless", "--no-remote", "--profile", profileDir, "--start-debugger-server", folder + "/s",
                 "--chrome", "chrome://extensions/content/dummy.xhtml"]
    var argv = words.map { strdup($0) } + [nil], envp = environment.map { strdup("\($0)=\($1)") } + [nil], pid: pid_t = 0
    let result = posix_spawn(&pid, executable, &actions, &attributes, &argv, &envp)
    (argv + envp).forEach { free($0) }
    posix_spawn_file_actions_destroy(&actions)
    posix_spawnattr_destroy(&attributes)
    guard result == 0 else {
        rmdir(folder)
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(result))
    }
    return (pid, FirefoxBridge(pid: pid, folder: folder))
}

final class FirefoxBridge: Bridge {
    private typealias Packet = [String: Any]
    private let pid: pid_t, folder: String
    private let state = NSLock()
    private var descriptor: Int32 = -1
    private var isClosed = false
    private var console = ""
    /// What's waiting for a packet. It returns whether the packet was the one.
    private var waiters: [Int: (Packet?) -> Bool] = [:]
    private var nextID = 0

    init(pid: pid_t, folder: String) { (self.pid, self.folder) = (pid, folder) }

    func connect(extension path: String) -> String? {
        defer { unlink(folder + "/s"); rmdir(folder) }
        let deadline = Date(timeIntervalSinceNow: 30)
        while !open() {
            if Date() > deadline || isClosed || hasExited { return "It didn’t start." }
            usleep(50_000)
        }
        Thread.detachNewThread { self.read() }

        guard let addons = ask("root", "getRoot", for: "addonsActor")?["addonsActor"] as? String,
              ask(addons, "installTemporaryAddon", ["addonPath": path], for: "addon") != nil,
              let list = ask("root", "listAddons", for: "addons")?["addons"] as? [Packet],
              let addon = list.first(where: { $0["id"] as? String == firefoxID })?["actor"] as? String,
              let watcher = ask(addon, "getWatcher", ["isServerTargetSwitchingEnabled": true], for: "actor")?["actor"] as? String,
              let target = ask(watcher, "watchTargets", ["targetType": "frame"], matching: { packet in
                  ((packet["target"] as? Packet)?["url"] as? String)?.hasSuffix("/" + page) == true
              })?["target"] as? Packet, let actor = target["consoleActor"] as? String else { return "It didn’t load the extension." }
        console = actor

        let started = DispatchSemaphore(value: 0)
        var isReady = false
        evaluate("(async () => { for (let i = 0; i < 250 && !globalThis.__rtBridgeHandle; i++) await new Promise((done) => setTimeout(done, 20)); return typeof globalThis.__rtBridgeHandle; })()") {
            isReady = $0 == "function"
            started.signal()
        }
        guard started.wait(timeout: .now() + 15) == .success, isReady else { return "The extension didn’t start." }
        nextEvent()
        return nil
    }

    func invoke(_ request: String, id: Any) { evaluate(bridgeExpression(request)) { emitReply($0, id: id) } }

    func lock() {
        let done = DispatchSemaphore(value: 0)
        evaluate(lockExpression) { _ in done.signal() }
        _ = done.wait(timeout: .now() + 0.4)
    }

    func close() {
        state.lock()
        let waiting = waiters.values
        waiters = [:]
        isClosed = true
        if descriptor >= 0 { shutdown(descriptor, SHUT_RDWR) }
        state.unlock()
        waiting.forEach { _ = $0(nil) }
    }

    /// Chromium's extension calls this. Here it's asked for one event at a time.
    private func nextEvent() {
        evaluate("globalThis.__rtBridgeNext()") { [weak self] event in
            guard let event else { return }
            emitEvent(event)
            self?.nextEvent()
        }
    }

    private var hasExited: Bool {
        var info = siginfo_t()
        return waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 && info.si_pid == pid
    }

    // MARK: The protocol

    private func open() -> Bool {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = folder + "/s"
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return false }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let candidate = socket(AF_UNIX, SOCK_STREAM, 0)
        _ = fcntl(candidate, F_SETFD, FD_CLOEXEC)
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(candidate, $0, size) } }
        guard result == 0 else {
            Darwin.close(candidate)
            return false
        }
        state.lock()
        descriptor = candidate
        state.unlock()
        return true
    }

    /// Runs a script that returns a string or a promise of one.
    private func evaluate(_ script: String, done: @escaping (String?) -> Void) {
        var result: String?  // its ID, which comes before what it returns
        send(console, "evaluateJSAsync", ["text": "(async () => await \(script))()", "mapped": ["await": true]]) { packet in
            guard let packet else { done(nil); return true }
            guard packet["from"] as? String == self.console, let id = packet["resultID"] as? String else { return false }
            if packet["type"] as? String != "evaluationResult" {
                // Answers come in the order of the questions.
                if result == nil && !self.claimed.contains(id) { result = id; self.claimed.insert(id) }
                return false
            }
            guard id == result else { return false }
            self.claimed.remove(id)
            if let text = packet["result"] as? String { done(text); return true }
            // Longer than 10,000 characters.
            guard let long = packet["result"] as? Packet, long["type"] as? String == "longString",
                  let actor = long["actor"] as? String, let length = long["length"] as? Int, length <= maxFrameBytes else { done(nil); return true }
            self.send(actor, "substring", ["start": 0, "end": length]) { packet in
                guard packet == nil || packet?["from"] as? String == actor else { return false }
                done(packet?["substring"] as? String)
                return true
            }
            return true
        }
    }
    private var claimed: Set<String> = []

    private func ask(_ actor: String, _ type: String, _ values: Packet = [:], for key: String) -> Packet? {
        ask(actor, type, values) { $0["from"] as? String == actor && $0[key] != nil }
    }

    private func ask(_ actor: String, _ type: String, _ values: Packet = [:], matching: @escaping (Packet) -> Bool) -> Packet? {
        let done = DispatchSemaphore(value: 0)
        var answer: Packet?
        let id = send(actor, type, values) { packet in
            if let packet {
                if packet["from"] as? String == actor && packet["error"] != nil { done.signal(); return true }
                guard matching(packet) else { return false }
            }
            answer = packet
            done.signal()
            return true
        }
        guard done.wait(timeout: .now() + 10) == .success else {
            state.lock()
            waiters[id] = nil
            state.unlock()
            return nil
        }
        return answer
    }

    @discardableResult
    private func send(_ actor: String, _ type: String, _ values: Packet, _ waiter: @escaping (Packet?) -> Bool) -> Int {
        var packet = values
        (packet["to"], packet["type"]) = (actor, type)
        guard let data = try? JSONSerialization.data(withJSONObject: packet) else { _ = waiter(nil); return 0 }
        state.lock()
        guard !isClosed else { state.unlock(); _ = waiter(nil); return 0 }
        nextID += 1
        let id = nextID
        waiters[id] = waiter
        let isSent = writeExact(fd: descriptor, data: Data("\(data.count):".utf8) + data)
        state.unlock()
        if !isSent { close() }
        return id
    }

    /// Each packet is its length, a colon, and JSON.
    private func read() {
        var buffer = Data(), chunk = [UInt8](repeating: 0, count: 65536)
        reading: while true {
            let count = Darwin.read(descriptor, &chunk, chunk.count)
            if count < 0 && errno == EINTR { continue }
            if count <= 0 { break }
            buffer.append(chunk, count: count)
            while let colon = buffer.firstIndex(of: UInt8(ascii: ":")) {
                guard let length = Int(String(decoding: buffer[buffer.startIndex..<colon], as: UTF8.self)), length <= 8 * maxFrameBytes else { break reading }
                let start = colon + 1
                guard buffer.endIndex - start >= length else { break }
                let packet = try? JSONSerialization.jsonObject(with: buffer.subdata(in: start..<start + length)) as? Packet
                buffer = Data(buffer[(start + length)...])
                if let packet { handle(packet) }
            }
        }
        close()
        Darwin.close(descriptor)
    }

    private func handle(_ packet: Packet) {
        state.lock()
        let waiting = waiters.sorted { $0.key < $1.key }
        state.unlock()
        for (id, waiter) in waiting where waiter(packet) {
            state.lock()
            waiters[id] = nil
            state.unlock()
            return
        }
    }
}
