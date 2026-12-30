// Radian's own list of windows and tabs, read by property name. Everything here is nil or empty if a name changes.
import AppKit

func child(_ object: Any?, _ name: String) -> Any? {
    guard let object else { return nil }
    var mirror: Mirror? = Mirror(reflecting: object)
    while let current = mirror {
        if let found = current.children.first(where: { $0.label == name }) { return flatten(found.value) }
        mirror = current.superclassMirror
    }
    return nil
}

/// What an optional holds.
private func flatten(_ value: Any) -> Any? {
    let mirror = Mirror(reflecting: value)
    return mirror.displayStyle == .optional ? mirror.children.first.flatMap { flatten($0.value) } : value
}

/// Radian's ids are structs with a raw value.
private func raw(_ value: Any?) -> Any? { child(value, "rawValue") }
private func text(_ id: UUID?) -> String? { id?.uuidString.lowercased() }

func pairs(_ dictionary: Any?) -> [(key: Any, value: Any)] {
    guard let dictionary else { return [] }
    return Mirror(reflecting: dictionary).children.compactMap { pair in
        let parts = Array(Mirror(reflecting: pair.value).children)
        return parts.count == 2 ? (parts[0].value, parts[1].value) : nil
    }
}

private func elements(_ array: Any?) -> [Any] { array.map { Mirror(reflecting: $0).children.map(\.value) } ?? [] }

@objc(RTRadianTab) final class RadianTab: NSObject {
    @objc let identifier: String
    @objc let title: String
    @objc let url: String
    @objc let profile: String
    @objc let pinned: Bool
    @objc let muted: Bool
    @objc let playing: Bool
    @objc let active: Bool
    /// Its page isn't loaded, so there's nothing to control.
    @objc let asleep: Bool
    @objc let loading: Bool
    @objc let crashed: Bool
    /// The space it's in.
    @objc let space: Int
    /// The RTSavedItem it's the page of.
    @objc let saved: String?
    /// Radian's CEFSession.
    @objc let session: NSObject?

    fileprivate init(_ tab: Any, id: UUID, active: Bool, space: Int) {
        let navigation = child(tab, "_navigation")
        identifier = "tab-" + text(id)!
        let custom = child(tab, "_customTitle") as? String
        title = custom ?? child(navigation, "title") as? String ?? ""
        url = (child(navigation, "url") as? URL)?.absoluteString ?? ""
        profile = raw(child(child(tab, "profile"), "id")) as? String ?? ""
        pinned = child(tab, "_isPinned") as? Bool ?? false
        muted = child(tab, "_isAudioMuted") as? Bool ?? false
        playing = child(tab, "_isAudioPlaying") as? Bool ?? false
        session = child(tab, "_session") as? NSObject
        saved = text(child(tab, "_savedItemID") as? UUID)
        loading = child(navigation, "isLoading") as? Bool ?? false
        let state = child(tab, "_state").map { "\($0)" } ?? ""
        asleep = session == nil || ["unloaded", "sleeping", "closed"].contains(state)
        crashed = state == "rendererCrashed"
        self.active = active
        self.space = space
    }

    /// The view CEF's own is in. It says which of CEF's browsers this is.
    @objc var container: NSView? { child(session, "container") as? NSView }
    /// CEF's side of the tab, which the window's methods take.
    @objc var bridge: NSObject? { child(session, "bridge") as? NSObject }
    /// How much of the view is behind the toolbar. The page starts below that.
    @objc var topInset: Double { Double(child(child(session, "viewportInsets"), "top") as? Int ?? 0) }
    /// What extensions control a window's tabs with. It opens, closes, moves and pins them the way Radian does itself.
    @objc var controls: NSObject? { child(session, "extensionWindow") as? NSObject }
}

/// A saved tab or a folder. Every window has the same ones, except private windows.
@objc(RTSavedItem) final class SavedItem: NSObject {
    @objc let identifier: String
    @objc let title: String
    @objc let url: String
    @objc let isFolder: Bool
    @objc let space: Int
    /// The folder it's in.
    @objc let folder: String?

    fileprivate init?(_ item: Any) {
        guard let id = child(item, "id") as? UUID, let kind = child(item, "kind") else { return nil }
        identifier = text(id)!
        title = child(item, "title") as? String ?? ""
        url = child(item, "url") as? String ?? ""
        isFolder = "\(kind)" == "folder"
        space = raw(child(item, "space")) as? Int ?? 0
        folder = text(child(item, "folderID") as? UUID)
    }
}

@objc(RTSpace) final class Space: NSObject {
    @objc let number: Int
    @objc let name: String
    /// The id of the browsing data it uses.
    @objc let data: String

    fileprivate init?(_ space: Any) {
        guard let number = raw(child(space, "id")) as? Int else { return nil }
        self.number = number
        name = child(space, "name") as? String ?? ""
        data = raw(child(space, "dataID")) as? String ?? ""
    }
}

/// The spaces of a normal window. Quicker than looking up everything, so it can be done while they move.
@objc(RTSpaces) final class Spaces: NSObject {
    @objc let names: [String]
    /// Which of those is showing.
    @objc let active: Int

    @objc(initWithWindow:) init?(_ window: NSWindow) {
        guard let model = child(window.windowController, "model"), let mode = child(child(model, "request"), "mode"), "\(mode)" == "normal" else { return nil }
        let all = Self.all(child(model, "host"))
        guard let active = all.firstIndex(where: { $0.number == raw(child(model, "_activeSpace")) as? Int }) else { return nil }
        names = all.map(\.name)
        self.active = active
    }

    /// The number of the one whose icon is showing. During a swipe that's already the next one.
    @objc(shownIn:state:) static func shown(in window: NSWindow, state: Any) -> NSNumber? {
        (raw(child(state, "_previewProfileSpace")) as? Int ?? raw(child(child(window.windowController, "model"), "_activeSpace")) as? Int).map { NSNumber(value: $0) }
    }

    fileprivate static func all(_ host: Any?) -> [Space] { elements(child(child(child(host, "registry"), "_catalog"), "profiles")).compactMap(Space.init) }
}

@objc(RTBrowserWindow) final class BrowserWindow: NSObject {
    @objc let window: NSWindow
    @objc let identifier: String
    @objc let isPrivate: Bool
    @objc let tabs: [RadianTab]
    /// The space that's showing.
    @objc let space: Int
    private let model: Any
    private var host: Any? { child(model, "host") }

    private init?(_ window: NSWindow) {
        guard let model = child(window.windowController, "model"), let id = raw(child(model, "id")) as? UUID, let mode = child(child(model, "request"), "mode") else { return nil }
        self.window = window
        self.model = model
        space = raw(child(model, "_activeSpace")) as? Int ?? 0
        identifier = "win-" + id.uuidString.lowercased()
        isPrivate = "\(mode)" != "normal"
        let selected = raw(child(model, "_selection")) as? UUID
        var all: [UUID: Any] = [:]
        for (key, value) in pairs(child(child(model, "host"), "_tabs")) { if let id = raw(key) as? UUID { all[id] = value } }
        var spaces: [UUID: Int] = [:]
        for (key, value) in pairs(child(model, "_tabSpaces")) { if let id = raw(key) as? UUID { spaces[id] = raw(value) as? Int } }
        let shown = space
        tabs = elements(child(model, "_tabIDs")).compactMap { raw($0) as? UUID }.compactMap { id in all[id].map { RadianTab($0, id: id, active: id == selected, space: spaces[id] ?? shown) } }
    }

    /// Where Radian keeps its data. A test copy has its own.
    @objc var folder: URL? { child(child(child(host, "registry"), "paths"), "root") as? URL }
    @objc var spaces: [Space] { Spaces.all(host) }
    /// In the order the sidebar has them, with what's in a folder anywhere after it.
    @objc var saved: [SavedItem] { elements(child(isPrivate ? child(model, "_privateSavedCollection") : child(host, "_savedCollection"), "items")).compactMap(SavedItem.init) }
    /// The folders that are open.
    @objc var expanded: Set<String> { Set(elements(child(model, "_expandedFolders")).compactMap { text($0 as? UUID) }) }
    @objc var showsSidebar: Bool { child(model, "_showsSidebar") as? Bool ?? false }

    /// The sidebar's view of a tab, saved tab or folder. The sidebar only has those of the space that's showing that aren't in closed folders.
    @objc(rowOf:) func row(of identifier: String) -> NSView? {
        func find(_ view: NSView) -> NSView? {
            guard NSStringFromClass(type(of: view)) == "Radian.SidebarTabListView" else { return view.subviews.lazy.compactMap(find).first }
            guard raw(child(view, "space")) as? Int == space else { return nil }
            for (key, row) in pairs(child(view, "folderRows")) where text(key as? UUID) == identifier { return row as? NSView }
            for (key, row) in pairs(child(view, "rows")) + pairs(child(view, "tiles")) {
                let item = Mirror(reflecting: key).children.first?.value
                if text(item as? UUID ?? raw(item) as? UUID) == identifier { return row as? NSView }
            }
            return nil
        }
        return window.contentView.flatMap(find)
    }

    /// The identifier of the tab that was chosen last in a window. Quicker than looking up everything.
    static func selected(in window: NSWindow) -> String? {
        text(raw(child(child(window.windowController, "model"), "_selection")) as? UUID).map { "tab-" + $0 }
    }

    /// The one in front first.
    @objc static func all() -> [BrowserWindow] {
        NSApp.orderedWindows.compactMap(BrowserWindow.init) + NSApp.windows.filter { !NSApp.orderedWindows.contains($0) }.compactMap(BrowserWindow.init)
    }
}

/// Radian's browsing data.
@objc(RTProfiles) final class Profiles: NSObject {
    private static weak var registry: AnyObject?

    /// The id of the browsing data CEF's side of a profile has. Nil for a private one.
    @objc(identifierOf:) static func identifier(of engine: NSObject?) -> String? {
        // It's the same for every window, and history can be cleared without one.
        for window in NSApp.windows {
            if registry != nil { break }
            registry = child(child(child(window.windowController, "model"), "host"), "registry") as AnyObject?
        }
        guard let engine else { return nil }
        for (key, profile) in pairs(child(registry, "_dataProfiles")) where child(profile, "backend") as? NSObject === engine { return raw(key) as? String }
        return nil
    }
}
