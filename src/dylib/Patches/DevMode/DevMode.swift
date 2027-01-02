import AppKit
import CryptoKit

enum DevCapturePreferences {
    // Absence means enabled. The overlay override lasts for one capture.
    static var automatic:Bool {
        get { !RTDefaults().bool(forKey:"devCaptureFreehand") }
        set {
            RTDefaults().set(!newValue,forKey:"devCaptureFreehand")
            NotificationCenter.default.post(name:.RTStateChanged,object:nil)
        }
    }
}

struct DevSite: Equatable {
    let host, address: String
    let port: Int?
    init?(_ url: URL?) {
        guard let url, ["http","https"].contains(url.scheme?.lowercased() ?? ""),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let name = url.host?.lowercased(), !name.isEmpty else { return nil }
        parts.user = nil
        parts.password = nil
        guard let value = parts.string else { return nil }
        address = value
        host = name.hasSuffix(".") ? String(name.dropLast()) : name
        port = url.port
    }
    // Keep path, query, port and hash routes distinct. Store a digest instead
    // of writing search terms or URL parameters into the defaults file.
    var pageKey: String {
        SHA256.hash(data:Data(address.utf8)).withUnsafeBytes { Data($0).base64EncodedString() }
    }
    var local: Bool {
        if ["localhost","::1","[::1]"].contains(host) || host.hasSuffix(".localhost") { return true }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets.first == "127" && octets.allSatisfy { UInt8($0) != nil }
    }
    var accent: NSColor {
        let colors: [NSColor] = [.systemIndigo, .systemBlue, .systemPurple, .systemPink, .systemGreen]
        return colors[(port ?? 0) % colors.count]
    }
}

private final class DevTabOutline: NSView {
    // The sidebar editor covers the tab list without hiding the row itself.
    // Follow the editor field instead of assuming a fixed sidebar width.
    private weak var field: NSView?
    func bind(to row:NSView) {
        if field?.window !== row.window || field == nil {
            NotificationCenter.default.removeObserver(self)
            field = nil
            var parent = row.superview
            while let view = parent {
                if let editor = view.subviews.first(where:{ NSStringFromClass(type(of:$0)).hasSuffix(".SidebarOmniboxView") }) {
                    field = editor.subviews.first?.subviews.first { NSStringFromClass(type(of:$0)).hasSuffix("FieldInputView") }
                    break
                }
                parent = view.superview
            }
            if let field {
                field.postsFrameChangedNotifications = true
                NotificationCenter.default.addObserver(self,selector:#selector(updateVisibility),name:NSView.frameDidChangeNotification,object:field)
            }
        }
        updateVisibility()
    }
    @objc private func updateVisibility() {
        let expanded = (field?.frame.height ?? 0) > 40
        if isHidden != expanded { isHidden = expanded }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
    override func draw(_ rect: NSRect) {
        let color = NSColor.systemBlue
        color.withAlphaComponent(0.075).setFill()
        bounds.fill()
        color.withAlphaComponent(0.115).setStroke()
        let path = NSBezierPath()
        path.lineWidth = 3
        for x in stride(from: -bounds.height, to: bounds.width, by: 9) {
            path.move(to: NSPoint(x: x, y: 0))
            path.line(to: NSPoint(x: x + bounds.height * 0.62, y: bounds.height))
        }
        path.stroke()
    }
}

struct DevTab {
    let container: NSView
    let site: DevSite
    let top: CGFloat
    let safeToCopy: Bool
    init?(_ page: NSView) {
        guard let window = page.window, !page.isHiddenOrHasHiddenAncestor, page.frame.width > 140,
              let model = RTObject(window.windowController, "model"),
              let mode = Mirror(reflecting: model).descendant("request","mode"), "\(mode)" == "normal",
              let session = Mirror(reflecting: page).descendant("attachedSession", 0) else { return nil }
        let fields = Mirror(reflecting: session)
        guard let view = fields.descendant("container") as? NSView, view.window === window,
              !RTBool(view, "isContentFullscreen"),
              let url = fields.descendant("navigation", "url", 0) as? URL,
              let site = DevSite(url),
              let inset = fields.descendant("viewportInsets", "top") as? Int else { return nil }
        safeToCopy = url.absoluteString == site.address
        container = view
        self.site = site
        top = CGFloat(inset)
    }
}

@objc(RTDevMode) final class DevMode: NSObject {
    private static let shared = DevMode()
    private static var key: UInt8 = 0
    private static let pages = NSHashTable<NSView>.weakObjects()
    private static var timer: Timer?
    private static var overrides: [String: Bool] = [:]
    private static let item = NSMenuItem(title: "Dev Mode", action: #selector(toggleCurrent), keyEquivalent: "d")
    private static let pref = "devModePages"
    static func active(_ site: DevSite) -> Bool { overrides[site.pageKey] ?? site.local }

    @objc static func track(_ page: NSView) {
        if page.window != nil { pages.add(page) }
        else { pages.remove(page); remove(page) }
    }
    static func run(_ menu: String, _ command: String, in window: NSWindow?) -> Bool {
        guard let window, window.isKeyWindow,
              let menu = NSApp.mainMenu?.item(withTitle: menu)?.submenu else { return false }
        menu.delegate?.menuNeedsUpdate?(menu)
        guard let entry = menu.item(withTitle: command), entry.isEnabled, entry.action != nil else { return false }
        menu.performActionForItem(at: menu.index(of: entry))
        return true
    }
    private static var current: DevSite? {
        guard let window = NSApp.keyWindow else { return nil }
        for page in pages.allObjects where page.window === window {
            if let tab = DevTab(page), RTBool(RTObject(page,"attachedSession"),"isTabActive") { return tab.site }
        }
        return nil
    }
    @objc private func toggleCurrent() {
        if let site = Self.current { Self.toggle(site) }
    }
    static func toggle(_ site: DevSite) {
        let next = !active(site)
        overrides[site.pageKey] = next == site.local ? nil : next
        RTDefaults().set(overrides, forKey: pref)
        refresh()
        RTDevRows().forEach(style)
    }
    private var pendingMenu = false
    @objc private func updateMenu(_ note: Notification) {
        guard !pendingMenu, let menu = note.object as? NSMenu,
              menu === NSApp.mainMenu?.item(withTitle: "View")?.submenu else { return }
        // SwiftUI replaces the menu's items after tracking starts. Let the
        // rebuild finish, then restore ours inside AppKit's tracking run loop.
        pendingMenu = true
        RunLoop.main.perform(inModes: [.eventTracking, .default]) { [weak self, weak menu] in
            self?.pendingMenu = false
            guard let menu, RTPatchOn("devMode"), menu === NSApp.mainMenu?.item(withTitle: "View")?.submenu else { return }
            Self.placeItem(in: menu)
        }
    }
    private static func placeItem(in menu: NSMenu) {
        if item.menu !== menu {
            item.menu?.removeItem(item)
            let idx = menu.indexOfItem(withTitle: "Developer Tools")
            menu.insertItem(item, at: idx < 0 ? menu.numberOfItems : idx)
        }
        let site = current
        let state: NSControl.StateValue = site.map(active) == true ? .on : .off
        if item.state != state { item.state = state }
        if item.isEnabled != (site != nil) { item.isEnabled = site != nil }
    }
    @objc static func enable(_ on: Bool, pages hosts: [NSView], rows: [NSView]) {
        timer?.invalidate()
        timer = nil
        NotificationCenter.default.removeObserver(shared)
        if on {
            overrides = RTDefaults().dictionary(forKey: pref) as? [String: Bool] ?? [:]
            hosts.forEach(track)
            item.target = shared
            item.keyEquivalentModifierMask = [.control, .shift]
            for event in [NSMenu.didBeginTrackingNotification, NSMenu.didRemoveItemNotification] {
                NotificationCenter.default.addObserver(shared, selector: #selector(updateMenu(_:)), name: event, object: nil)
            }
            refresh()
            // Same-document URL changes need no new session or layout.
            timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in refresh() }
        } else {
            item.menu?.removeItem(item)
            pages.allObjects.forEach(remove)
            pages.removeAllObjects()
        }
        rows.forEach(style)
    }
    @objc static func style(_ row: NSView) {
        let existing = row.subviews.first { $0 is DevTabOutline } as? DevTabOutline
        guard RTPatchOn("devMode"), let window = row.window,
              let tab = Mirror(reflecting: row).descendant("tab",0),
              let site = DevSite(Mirror(reflecting: tab).descendant("_navigation","url",0) as? URL), active(site),
              let model = RTObject(window.windowController, "model"),
              let mode = Mirror(reflecting:model).descendant("request","mode"), "\(mode)" == "normal"
        else { existing?.removeFromSuperview(); return }
        let outline = existing ?? DevTabOutline()
        if existing == nil {
            outline.setAccessibilityElement(false)
            outline.wantsLayer = true
            outline.layer?.cornerCurve = .continuous
            outline.layer?.cornerRadius = 12
            outline.layer?.masksToBounds = true
            outline.autoresizingMask = [.width, .height]
            row.addSubview(outline, positioned: .below, relativeTo: nil)
        }
        outline.bind(to:row)
        outline.frame = row.bounds.insetBy(dx: 0, dy: 2)
    }
    private static func bar(_ host: NSView) -> DevBar? { objc_getAssociatedObject(host, &key) as? DevBar }
    @objc static func adjust(_ page: NSView, frame: CGRect) -> CGRect {
        guard let bar = bar(page) else { return frame }
        return bar.adjust(frame)
    }
    private static func remove(_ page: NSView) {
        guard let bar = bar(page) else { return }
        objc_setAssociatedObject(page, &key, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        bar.stop()
        bar.detach()
        if let original = bar.original { page.frame = original }
    }
    private static func refresh() {
        var changed = false
        for page in pages.allObjects {
            let old = bar(page)
            guard page.superview != nil, let tab = DevTab(page), active(tab.site) else {
                if old != nil { remove(page); changed = true }
                continue
            }
            if let old, old.container === tab.container, old.site == tab.site, old.top == tab.top, old.mounted { continue }
            remove(page)
            let next = DevBar(tab)
            next.attach(to: page)
            objc_setAssociatedObject(page, &key, next, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            let frame = page.frame; page.frame = frame
            changed = true
        }
        if changed { RTDevRows().forEach(style) }
        if let menu = NSApp.mainMenu?.item(withTitle: "View")?.submenu, item.menu !== menu || changed {
            placeItem(in: menu)
        }
    }
    @objc static func verify(_ hosts: [NSView], enabled: Bool) -> String? {
        for host in hosts {
            guard let parent = host.superview else { continue }
            if !enabled && parent.subviews.contains(where: { $0 is DevBar }) { return "Dev Mode toolbar remained after disabling" }
            if let bar = bar(host), !bar.mounted { return "Dev Mode toolbar detached from its page" }
        }
        return nil
    }
}
