import AppKit

/// The site editor owns its name, primary shortcut, address and Save action.
/// Keep the extra text with this window only, until the native form commits.
@objc(RTAliasEditor) final class AliasEditor: NSObject {
    // Access stored closures in their concrete ABI. Passing a bare function
    // through Value.get<T> would use Swift’s indirect generic calling convention.
    private struct Setter { var run: (String) -> Void }
    private struct Action { var run: () -> Void }
    private struct Submit { var run: (() -> Void)? }
    private static var key: UInt8 = 0
    private static let sitesPath = ["search", "sites"]
    private var draft: (id: String, text: String)?
    private var save: (() -> Void)?

    static func update(_ pages: Value, in controller: NSObject) {
        let shown = pages.elements
        let path = shown.last?["id"]?["path"]?.get([String].self) ?? []
        guard RTPatchOn("searchAliases"), path.starts(with: sitesPath) else {
            objc_setAssociatedObject(controller, &key, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            return
        }
        let editor = objc_getAssociatedObject(controller, &key) as? AliasEditor ?? AliasEditor()
        objc_setAssociatedObject(controller, &key, editor, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        let preferences = currentPreferences()
        let sites = websites(in: preferences)
        if path == sitesPath { editor.dialog(controller, sites: sites) }
        editor.save = nil
        if path.count != 3 || editor.draft?.id != path.last { editor.draft = nil }
        for page in shown {
            if page["id"]?["path"]?.get([String].self) == sitesPath { list(page, sites) }
            else if page === shown.last, path.count == 3, let site = sites.first(where: { $0.id == path.last }) {
                editor.edit(page, site, sites, tab: preferences?["tabActivatesSiteSearch"]?.get(Bool.self) != false)
            }
        }
        pages.set(elements: shown)
    }

    private var adding: (text: String, existing: Set<String>, error: String?)?

    private static func isNewSite(_ controller: NSObject) -> Bool {
        Mirror(reflecting: controller).descendant("root", "dialog", "dialog", 0, "id") as? String == "site/new"
    }

    private static func shortcutField(_ field: NSTextField) -> Bool {
        guard let row = field.superview.flatMap({ Value($0, "row") }) else { return false }
        return (row.unwrapped ?? row)["id"]?.get(String.self) == "shortcut"
    }

    // New sites use a dialog rather than a page. Keep the native draft valid
    // while editing and wait for Radian to assign the new site's identifier.
    @objc static func change(_ field: NSTextField) -> Bool {
        guard let controller = field.window?.windowController,
              let editor = objc_getAssociatedObject(controller, &key) as? AliasEditor,
              isNewSite(controller), shortcutField(field),
              let input = field.currentEditor() as? NSTextView, !input.hasMarkedText(),
              let value = Value(field, "field"),
              let setter = (value.unwrapped ?? value)["set"], setter.type == ((String) -> Void).self else { return false }
        let text = input.string, words = parse(text)
        editor.adding = nil
        let sites = websites(in: currentPreferences())
        let error = problem(words, nil, sites)
        field.toolTip = error
        field.textColor = error == nil ? .labelColor : .systemRed
        guard words.count > 1 || error != nil else { return false }
        editor.adding = (text, Set(sites.map(\.id)), error)
        // Radian accepts literal commas in one word. Preserve the user's
        // text in the view and use its whitespace validation to block Add.
        let native = error == nil ? words[0] : text + " ,"
        setter.memory.assumingMemoryBound(to: Setter.self).pointee.run(native)
        Page.update()
        return true
    }

    private static func currentPreferences() -> Value? {
        NSApp.windows.lazy.compactMap { Website.preferences(in: $0) }.first
    }

    private static func websites(in preferences: Value?) -> [Website] {
        preferences?["siteSearches"]?.elements.compactMap { Website($0) } ?? []
    }

    private func dialog(_ controller: NSObject, sites: [Website]) {
        if let adding, adding.error == nil {
            let words = Self.parse(adding.text).map { $0.lowercased() }
            let new = sites.filter { !adding.existing.contains($0.id) && $0.shortcut.lowercased() == words.first }
            if new.count == 1 {
                SearchAliases.saved[new[0].id] = Array(words.dropFirst())
                self.adding = nil
            }
        }
        DispatchQueue.main.async { [weak self, weak controller] in
            guard let self, let controller else { return }
            guard Self.isNewSite(controller),
                  let dialog = Mirror(reflecting: controller).descendant("root", "dialog") as? NSView else {
                self.adding = nil
                return
            }
            for case let field as NSTextField in RTViews(RTRadianSettingsTextField) where field.isDescendant(of: dialog) && Self.shortcutField(field) {
                field.placeholderString = "Shortcuts (e.g. youtube, yt)"
                field.toolTip = self.adding?.error
                field.textColor = self.adding?.error == nil ? .labelColor : .systemRed
                if let text = self.adding?.text, field.currentEditor() == nil, field.stringValue != text { field.stringValue = text }
            }
        }
    }

    private static func shortcuts(_ site: Website) -> String {
        ([site.shortcut] + (SearchAliases.saved[site.id] ?? [])).filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private static func list(_ page: Value, _ sites: [Website]) {
        guard let sections = page["sections"] else { return }
        let cards = sections.elements
        for card in cards {
            guard let rows = card["rows"] else { continue }
            let items = rows.elements
            for item in items {
                guard let control = item["control"], let link = control[case: "link"],
                      let path = link[0]?["path"]?.get([String].self), path.count == 3,
                      let site = sites.first(where: { path == sitesPath + [$0.id] }),
                      SearchAliases.saved[site.id] != nil, link[1]?.type == String?.self else { continue }
                link[1]?.set(Optional("“\(shortcuts(site))”"))
                control.replace("link", with: link)
            }
            rows.set(elements: items)
        }
        sections.set(elements: cards)
    }

    private func edit(_ page: Value, _ site: Website, _ sites: [Website], tab: Bool) {
        guard let sections = page["sections"], let actions = page["actions"] else { return }
        let cards = sections.elements, buttons = actions.elements
        guard let details = cards.first(where: { $0["id"]?.get(String.self) == "details" }),
              let rows = details["rows"], details["footer"]?.type == String?.self else { return }
        let items = rows.elements
        guard let row = items.first(where: { $0["id"]?.get(String.self) == "shortcut" }),
              let control = row["control"], let field = control[case: "field"],
              field["text"]?.type == String.self, let setter = field["set"], setter.type == ((String) -> Void).self else { return }
        let set = setter.memory.assumingMemoryBound(to: Setter.self).pointee.run

        let text = draft?.text ?? Self.shortcuts(site)
        let words = Self.parse(text)
        let problem = draft == nil ? nil : Self.problem(words, site, sites)
        field["text"]?.set(text)
        if row["title"]?.type == String.self { row["title"]?.set("Shortcuts") }
        let input: (String) -> Void = { [weak self] value in
            self?.draft = (site.id, value)
            self?.save = nil
            // Radian trims whitespace on commit. A trailing space keeps its
            // Save button active even when only the secondary words changed.
            let primary = Self.parse(value).first ?? ""
            set(primary + (value != Self.shortcuts(site) && primary == site.shortcut ? " " : ""))
            Page.update()
        }
        setter.memory.assumingMemoryBound(to: Setter.self).pointee = Setter(run: input)
        control.replace("field", with: field)
        if let problem {
            details["footer"]?.set(Optional(problem))
        } else if details["footer"]?.unwrapped == nil {
            let hints = tab ? site.hints(in: sites, aliases: SearchAliases.saved, draft: draft == nil ? nil : words) : []
            let tip = hints.isEmpty ? "" : " Press Tab after " + hints.formatted(.list(type: .or)) + "."
            details["footer"]?.set(Optional("Separate shortcuts with commas." + tip))
        }
        if let button = buttons.first(where: { $0["id"]?.get(String.self) == "save" }),
           let action = button["perform"], action.type == (() -> Void).self,
           let enabled = button["isEnabled"]?.get(Bool.self) {
            let perform = action.memory.assumingMemoryBound(to: Action.self).pointee.run
            button["isEnabled"]?.set(enabled && problem == nil)
            if enabled && problem == nil {
                let edited = draft != nil
                save = { [weak self] in
                    self?.draft = nil
                    self?.save = nil
                    perform()
                    if edited {
                        let extra = words.dropFirst().map { $0.lowercased() }
                        SearchAliases.saved[site.id] = extra.isEmpty ? nil : extra
                    }
                    Page.update()
                }
            }
            let commit: () -> Void = { [weak self] in self?.save?() }
            action.memory.assumingMemoryBound(to: Action.self).pointee = Action(run: commit)
            actions.set(elements: buttons)
            for item in items {
                guard let c = item["control"], let f = c[case: "field"],
                      f["submit"]?.type == (() -> Void)?.self, f["submit"]?.unwrapped != nil else { continue }
                f["submit"]?.memory.assumingMemoryBound(to: Submit.self).pointee = Submit(run: commit)
                c.replace("field", with: f)
            }
        }
        rows.set(elements: items)
        sections.set(elements: cards)
    }

    private static func parse(_ value: String) -> [String] {
        value.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private static func problem(_ words: [String], _ site: Website?, _ sites: [Website]) -> String? {
        if words == [""] { return nil }
        let others = sites.filter { $0.id != site?.id }
        let saved = SearchAliases.saved
        var seen = Set<String>()
        for word in words.map({ $0.lowercased() }) {
            if word.isEmpty { return "Enter a shortcut on each side of the comma." }
            if word.contains(where: \.isWhitespace) { return "Use a comma between shortcuts." }
            if !seen.insert(word).inserted { return "“\(word)” is listed twice." }
            if let owner = others.first(where: { $0.owns(word) }) ?? others.first(where: { saved[$0.id]?.contains(word) == true }) {
                return "“\(word)” is already used by \(owner.name)."
            }
        }
        return nil
    }
}
