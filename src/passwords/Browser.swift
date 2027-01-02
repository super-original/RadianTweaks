// Which browser to use: any of these that's installed right now.
import AppKit
import Darwin
import Security

let appleHelper = "/System/Cryptexes/App/System/Library/CoreServices/PasswordManagerBrowserExtensionHelper.app/Contents/MacOS/PasswordManagerBrowserExtensionHelper"

struct Browser {
    let id: String
    let app: URL
    var isFirefox: Bool { firefoxes.contains { $0.ids.contains(id) } }
    var name: String { FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "") }

    /// Copies the browser, which takes no space on the same disk, and returns what to run. macOS would otherwise see
    /// the browser as open already, so opening it yourself would do nothing. The copy also has none of the updates that
    /// are waiting, which Firefox would install. It's kept until the browser changes, because macOS checks a new one for seconds.
    func copy(to path: String) throws -> String {
        guard let bundle = Bundle(url: app), let executable = bundle.executableURL?.lastPathComponent else { throw CocoaError(.executableNotLoadable) }
        let fm = FileManager.default, source = path + ".source"
        let changed = try fm.attributesOfItem(atPath: app.path + "/Contents/Info.plist")[.modificationDate] as? Date
        let stamp = Data("\(app.path) \(bundle.infoDictionary?["CFBundleVersion"] ?? "") \(changed?.timeIntervalSince1970 ?? 0)".utf8)
        if fm.contents(atPath: source) != stamp || !fm.fileExists(atPath: path) {
            try? fm.removeItem(atPath: source)
            try? fm.removeItem(atPath: path)
            if clonefile(app.path, path, 0) != 0 { try fm.copyItem(atPath: app.path, toPath: path) }
            try atomicPrivateWrite(stamp, to: source)
        }
        return path + "/Contents/MacOS/" + executable
    }
}

/// From the list in Apple's helper (its launch constraints), which macOS checks when a browser starts it.
/// Browsers that aren't here, such as Arc, may be on that list too, but aren't known to run without a window.
private let chromiums: [(team: String, ids: [String])] = [
    ("EQHXZ8M8AV", ["com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary"]),
    ("KL8N8XSYF4", ["com.brave.Browser", "com.brave.Browser.beta", "com.brave.Browser.nightly"]),
    ("UBF8T346G9", ["com.microsoft.edgemac", "com.microsoft.edgemac.Beta", "com.microsoft.edgemac.Dev", "com.microsoft.edgemac.Canary"]),
    ("4XF3XNRN6Y", ["com.vivaldi.Vivaldi", "com.vivaldi.Vivaldi.snapshot"]),
    ("S4Q33XPHB4", ["net.imput.helium"]),
    ("B9A88FL5XJ", ["io.ungoogled-software.ungoogled-chromium"]),
]
private let firefoxes: [(team: String, ids: [String])] = [
    ("43AQ936H96", ["org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly"]),
    ("9V5K9TP787", ["app.zen-browser.zen"]),
    ("2S5C46ZFKS", ["net.librewolf.librewolf"]),
    ("PZWYM7N4GF", ["net.waterfox.waterfox"]),
]

/// The ones made from Chromium go first, because they start faster and use less memory.
func installedBrowsers(except copy: String) -> [Browser] {
    // Tests choose one.
    let chosen = ProcessInfo.processInfo.environment["RADIANTWEAKS_PASSWORDS_BROWSER"].map { URL(fileURLWithPath: $0) }
    return (chromiums + firefoxes).flatMap { team, ids in
        ids.compactMap { id in
            let apps = chosen.map { [$0] } ?? NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id)
            return apps.first { $0.path != copy && isSigned($0, id: id, team: team) }.map { Browser(id: id, app: $0) }
        }
    }
}

/// Doesn't read every file in the app, which takes seconds. macOS checks what runs.
private func isSigned(_ app: URL, id: String, team: String) -> Bool {
    var code: SecStaticCode?, requirement: SecRequirement?
    let text = "identifier \"\(id)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
    guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
          SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess else { return false }
    return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), requirement) == errSecSuccess
}
