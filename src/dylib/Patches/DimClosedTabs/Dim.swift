// Dims pinned and saved tabs while they're closed, like Radian dims tabs that are asleep, and folders whose tabs are all closed.
import AppKit

@objc(RTClosedDim) final class ClosedDim: NSObject {
    /// How much of a closed tab shows.
    private static let opacity: CGFloat = 0.5
    private static var on = false
    /// The rows this dimmed, so only those are put back.
    private static let dimmed = NSHashTable<NSView>.weakObjects()
    /// The lists Radian has laid out.
    private static let lists = NSHashTable<NSView>.weakObjects()
    private static var scheduled = false

    @objc static func setOn(_ on: Bool) {
        self.on = on
        guard !on else { return }
        for row in dimmed.allObjects { row.alphaValue = 1 }
        dimmed.removeAllObjects()
        lists.removeAllObjects()
    }

    /// After a tab opens or closes. Radian changes its row then without laying out the list.
    @objc static func tabsChanged() {
        guard on, !scheduled else { return }
        scheduled = true
        // Many can open or close at once, so the lists are only checked once after that.
        DispatchQueue.main.async {
            scheduled = false
            guard on else { return }
            for list in lists.allObjects where list.window != nil { updateList(list) }
        }
    }

    /// After Radian lays out a tab's row.
    @objc static func update(_ row: NSView) { set(row, dim: on && shouldDim(row)) }

    /// After Radian lays out a list: its pinned tabs, saved tabs and folders.
    @objc static func updateList(_ list: NSView) {
        lists.add(list)
        for (_, row) in pairs(child(list, "tiles")) + pairs(child(list, "rows")) { if let row = row as? NSView { update(row) } }
        let folderRows = pairs(child(list, "folderRows"))
        guard !folderRows.isEmpty else { return }
        let contents = Folders(list.window)
        for (key, row) in folderRows {
            guard let row = row as? NSView else { continue }
            set(row, dim: on && (key as? UUID).map { contents?.allClosed($0) ?? false } ?? false)
        }
    }

    private static func set(_ row: NSView, dim: Bool) {
        if dim {
            if row.alphaValue != opacity { row.alphaValue = opacity }
            dimmed.add(row)
        } else if dimmed.contains(row) {
            row.alphaValue = 1
            dimmed.remove(row)
        }
    }

    /// Nil if every tab row in a window is dimmed when it should be, else what's wrong.
    @objc static func problem(_ on: Bool) -> String? {
        for row in RTViews(RTRadianTabRow) where row.window != nil {
            if on && shouldDim(row) && row.alphaValue != opacity { return "a closed tab isn't dimmed" }
            if !on && row.alphaValue == opacity { return "a tab is still dimmed" }
        }
        return nil
    }

    private static func shouldDim(_ row: NSView) -> Bool { isPinned(row) && isClosed(row) }

    /// Pinned at the top of the list, or saved in it.
    private static func isPinned(_ row: NSView) -> Bool {
        if child(row, "saved") != nil { return true }
        if let tab = child(row, "tab"), child(tab, "_isPinned") as? Bool == true { return true }
        var list = row.superview
        while let view = list, !view.isKind(of: RTClass(RTRadianTabList)) { list = view.superview }
        return pairs(child(list, "tiles")).contains { ($0.value as AnyObject) === row }
    }

    /// It has no page. Radian already dims tabs that are asleep, so those are left as they are.
    private static func isClosed(_ row: NSView) -> Bool {
        if child(child(row, "content"), "isSleeping") as? Bool == true { return false }
        guard let tab = child(row, "tab") else { return true }
        return isClosed(tab: tab)
    }

    /// Tabs that are asleep count as open.
    fileprivate static func isClosed(tab: Any) -> Bool {
        let state = child(tab, "_state").map { "\($0)" } ?? ""
        if state == "sleeping" { return false }
        return child(tab, "_session") == nil || ["unloaded", "closing", "closed", "failed"].contains(state)
    }
}

/// What's in a window's folders, and which saved tabs are open.
private struct Folders {
    /// The folder each saved tab and folder is in.
    private var children: [UUID: [(id: UUID, isFolder: Bool)]] = [:]
    /// Saved tabs with a page.
    private var open = Set<UUID>()

    init?(_ window: NSWindow?) {
        guard let model = child(window?.windowController, "model") else { return nil }
        let host = child(model, "host")
        let isPrivate = child(child(model, "request"), "mode").map { "\($0)" != "normal" } ?? false
        let collection = isPrivate ? child(model, "_privateSavedCollection") : child(host, "_savedCollection")
        guard let items = child(collection, "items") else { return nil }
        for item in Mirror(reflecting: items).children.map(\.value) {
            guard let id = child(item, "id") as? UUID, let folder = child(item, "folderID") as? UUID else { continue }
            let isFolder = child(item, "kind").map { "\($0)" == "folder" } ?? false
            children[folder, default: []].append((id, isFolder))
        }
        for (_, tab) in pairs(child(host, "_tabs")) {
            if let saved = child(tab, "_savedItemID") as? UUID, !ClosedDim.isClosed(tab: tab) { open.insert(saved) }
        }
    }

    /// It has at least one saved tab, in it or in a folder in it, and none of them are open.
    func allClosed(_ folder: UUID) -> Bool {
        var tabs = 0
        func closed(_ folder: UUID, depth: Int) -> Bool {
            guard depth < 32 else { return false }
            for item in children[folder] ?? [] {
                if item.isFolder {
                    if !closed(item.id, depth: depth + 1) { return false }
                } else {
                    tabs += 1
                    if open.contains(item.id) { return false }
                }
            }
            return true
        }
        return closed(folder, depth: 0) && tabs > 0
    }
}