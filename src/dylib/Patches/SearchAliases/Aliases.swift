import AppKit

extension Website {
    init?(_ site: Value) {
        guard let id = site["id"]?.get(String.self), let name = site["name"]?.get(String.self),
              let shortcut = site["shortcut"]?.get(String.self), let address = site["address"]?.get(String.self) else { return nil }
        let host = URL(string: address.replacingOccurrences(of: "%s", with: "query"))?.host ?? ""
        self.init(id: id, name: name, shortcut: shortcut, host: host)
    }

    static func preferences(in window: NSWindow?) -> Value? {
        guard let controller = window?.windowController,
              let search = Mirror(reflecting: controller).descendant("model", "host", "registry", "search") as AnyObject?,
              let type = RTClass(RTRadianSearchSettings), Swift.type(of: search) == type else { return nil }
        return Value(search, "_preferences")
    }
}

@objc(RTSearchAliases) final class SearchAliases: NSObject {
    static var saved: [String: [String]] {
        get { RTDefaults().dictionary(forKey: "websiteAliases") as? [String: [String]] ?? [:] }
        set { RTDefaults().set(newValue, forKey: "websiteAliases") }
    }

    private static var ours: UnsafeRawPointer?  // the code of the function that replaces a field's own
    private static var typed: String?  // while Radian handles an edit, before it's in the model

    /// Runs Radian's handling of an edit, once its search field also knows the extra shortcuts.
    @objc static func edit(_ field: Any?, coordinator: NSObject, run: () -> Void) {
        if let model = Mirror(reflecting: coordinator).descendant("parent", "autocomplete", 0) { attach(model as AnyObject) }
        typed = (field as? NSTextField)?.currentEditor()?.string
        defer { typed = nil }
        run()
    }

    // The search field asks for the website searches when it handles an edit, when you press Tab, and again
    // when it draws the hint. Answer with the typed shortcut in place of its site's own, so that Radian
    // does the rest. Its preferences stay as they are. The field gets a new function each time it opens.
    private static func attach(_ model: AnyObject) {
        guard let owner = object_getClass(model), let type = Layout.type(of: "search", in: owner), let router = Layout.result(ofFunctionWithoutParameters: type),
              Layout.fields(ofStruct: router).contains(where: { $0.name == "siteSearches" }),
              Layout.type(of: "_text", in: owner) == String.self,
              let search = class_getInstanceVariable(owner, "search"), let text = class_getInstanceVariable(owner, "_text") else { return }
        let memory = Unmanaged.passUnretained(model).toOpaque(), code = (memory + ivar_getOffset(search)).assumingMemoryBound(to: UnsafeRawPointer?.self)
        guard ours == nil || code.pointee != ours else { return }
        func wrap<Router>(_: Router.Type) {
            // Returned in memory, which is how a function that returns any type at all does it. Smaller ones use registers.
            guard MemoryLayout<Router>.size > 32 else { return }
            let place = (memory + ivar_getOffset(search)).assumingMemoryBound(to: (() -> Router).self)
            let read = place.pointee
            place.pointee = { [weak model] in
                var router = read()
                guard let model, Thread.isMainThread, RTPatchOn("searchAliases") else { return router }
                let text = typed ?? (memory + ivar_getOffset(text)).assumingMemoryBound(to: String.self).pointee
                withUnsafeMutablePointer(to: &router) { lend(text, to: Value(Router.self, at: $0, in: model), model) }
                return router
            }
            ours = code.pointee
        }
        _openExistential(router, do: wrap)
    }

    // Automatic shortcuts only work with Tab, so they aren't lent once there's a space.
    private static func lend(_ text: String, to router: Value, _ model: AnyObject) {
        let spaced = text.last == " ", word = (spaced ? String(text.dropLast()) : text).lowercased()
        guard !word.isEmpty, !word.contains(where: \.isWhitespace) else { return }
        let aliases = saved, infer = !spaced && word.count <= 4 && router["tabActivatesSiteSearch"]?.get(Bool.self) == true
        guard infer || aliases.values.contains(where: { $0.contains(word) }),
              Mirror(reflecting: model).descendant("_siteSearch", 0) == nil, let list = router["siteSearches"] else { return }
        let entries = list.elements, sites = entries.compactMap { Website($0) }
        guard sites.count == entries.count, let index = Website.resolve(word, sites: sites, aliases: aliases, infer: infer) else { return }
        entries[index]["shortcut"]?.set(word)
        list.set(elements: entries)
    }
}
