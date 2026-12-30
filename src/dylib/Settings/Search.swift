// Finds settings by what they're called, and shows them on a page of their own.
//
// Radian only works out the pages that are open. So this opens every page in turn, has Radian
// fill in its values, and puts back what was open, all before anything is drawn. What it finds
// are Radian's own rows, so they look and work the same as on their own page.
import AppKit

@objc(RTSearch) final class Search: NSObject {
    private static let path = ["radianTweaks.search"], sectionPrefix = "radianTweaks.search:"
    private static let most = 40  // rows to show

    private struct Setting {
        let pages: [[String]]  // its page, with the one it's opened from first
        let name: String, place: Words  // what those are called
        let section: String, row: String
        let title: Words, known: Words, other: Words  // what it says, what else people call it, and what's around it
        let link: [String]?
        let isMinor: Bool      // one of a long list, like shortcuts
    }

    private struct SidebarPage { let path: [String], title: String, name: String, icon: Value }

    @objc static var isOn = false {
        didSet {
            guard !isOn, !query.isEmpty, let controller = RTViews(RTRadianSettingsSidebar).first?.window?.windowController else { return }
            search(for: "", in: controller)
        }
    }
    private static var query = ""
    private static var before: [[String]] = []           // what was open
    private static var settings: [Setting] = []          // all of them, while searching
    private static var typos = Typos([])                 // fixes them with the words in all of those
    private static var best: [String]?                   // the page to open for Return
    private static var opener: [[String]: [[String]]] = [:]  // the pages to open to get to one

    @objc static let isSupported: Bool = {
        guard Page.isSupported, let control = Page.controlType else { return false }
        return Layout.enumCase("link", of: control)?.type.flatMap { Layout.element(0, ofTuple: $0) }.map { Layout.fields(ofStruct: $0.type).first?.type == [String].self } == true
            && Layout.enumCase("none", of: control) != nil
    }()

    // MARK: Searching

    static func search(for text: String, in controller: NSObject) {
        let text = text.trimmingCharacters(in: .whitespaces), open = Page.openPages(in: controller)
        guard text != query else { return }
        if text.isEmpty {
            if open.first == path { Page.open(before, in: controller) }
            stop()
        } else {
            if open.first != path { before = open }
            query = text
            Page.open([path], in: controller)
        }
        Page.update()
        DispatchQueue.main.async {
            for page in RTViews(RTRadianSettingsPage) where Value(page, "id")?["path"]?.get() == path {
                guard let scroll = (RTObject(page, "scroll") as? NSView).flatMap({ RTObject($0, "scrollView") as? NSScrollView }) else { continue }
                scroll.contentView.setBoundsOrigin(NSPoint(x: 0, y: -scroll.contentInsets.top))
            }
        }
    }

    private static func stop() { (query, settings, typos, best) = ("", [], Typos([]), nil) }

    /// Opens the page of the best result.
    static func openBest(in controller: NSObject) {
        guard Page.openPages(in: controller) == [path], let best else { return }
        Page.open([path, best], in: controller)
        Page.update()
    }

    /// Opens the page a card of results is from. NO if it isn't one.
    @objc(openCard:in:) static func open(card: NSView, in controller: NSObject) -> Bool {
        guard let id = Value(card, "section")?["id"]?.get(String.self), id.hasPrefix(sectionPrefix) else { return false }
        let page = id.dropFirst(sectionPrefix.count).components(separatedBy: "\n")
        guard opener[page] != nil else { return false }
        Page.open(Page.openPages(in: controller) + [page], in: controller)
        Page.update()
        return true
    }

    // MARK: Showing results

    /// Shows the results if they're open. `again` has Radian fill in the arrays for the pages that are open then.
    static func show(_ open: [[String]], in shown: Value, sidebar: Value, of controller: NSObject, again: () -> Void) {
        guard open.first == path else {
            // Something in the sidebar was chosen.
            if !query.isEmpty { stop(); DispatchQueue.main.async { SearchField.clear() } }
            return
        }
        guard isOn, !query.isEmpty, let template = shown.elements.first else { return }
        let tabs = sidebarPages(sidebar)

        func page(_ pages: [[String]]) -> Value? {
            if let last = pages.last, let details = Page.categoryPage(last, like: template) { return details }
            if pages.last == Page.path { return Page.page(like: template) }
            Page.open(pages, in: controller)
            again()
            return shown.elements.last.flatMap { $0["id"]!["path"]!.get() == pages.last ? $0 : nil }
        }

        if settings.isEmpty {
            settings = index(tabs, page)
            typos = Typos(settings.flatMap { $0.title.all + $0.known.all + $0.other.all + $0.place.all } + tabs.flatMap { Words(words[$0.path.last!] ?? "").all })
        }
        var result = results(tabs, page, like: template).map { [$0] } ?? []
        var opened = [path], from: [[String]] = []
        for next in open.dropFirst() {
            from = opener[next] ?? from + [next]
            guard let page = page(from) else { break }
            result.append(page)
            opened.append(next)
        }
        Page.open([opened[0]] + opened.dropFirst(), in: controller)
        shown.set(elements: result)
    }

    private static func sidebarPages(_ sidebar: Value) -> [SidebarPage] {
        let pages = sidebar.elements.flatMap { section in section["items"]!.elements.map { (section["header"]!.get(String?.self) ?? nil, $0) } }
        let titles = pages.map { $0.1["title"]!.get(String.self)! }
        return zip(pages, titles).map { page, title in
            // With several profiles, each has its own Privacy page under its name.
            let isOnly = titles.filter { $0 == title }.count == 1
            return SidebarPage(path: page.1["page"]!["path"]!.get()!, title: title, name: isOnly ? title : [page.0, title].compactMap(\.self).joined(separator: " › "), icon: page.1["icon"]!)
        }
    }

    /// Every setting there is.
    private static func index(_ sidebar: [SidebarPage], _ page: ([[String]]) -> Value?) -> [Setting] {
        var settings: [Setting] = []
        opener = [:]

        func add(_ pages: [[String]], _ place: String) {
            opener[pages.last!] = pages
            guard let page = page(pages) else { return }
            var links: [([[String]], String)] = []
            for section in page["sections"]!.elements {
                for row in section["rows"]!.elements {
                    let control = row["control"]!, kind = control.caseName, title = row["title"]!.get(String.self)!, id = row["id"]!.get(String.self)!
                    // Text, credits, and what's there when a list is empty.
                    if title.isEmpty || ["tip", "passage", "credit"].contains(kind) || kind == "none" && row["check"]?.unwrapped == nil { continue }
                    let choices = (control[case: "choice"] ?? control[case: "cards"])?[0]?.elements.compactMap { $0["title"]?.get(String.self) } ?? []
                    let link = control[case: "link"]?[0]?["path"]?.get([String].self), known = words[(pages.last! + [id]).joined(separator: "/")] ?? ""
                    let header = section["header"]!.get(String?.self) ?? nil, info = row["info"]!.get(String?.self) ?? nil
                    settings.append(Setting(pages: pages, name: place, place: Words(place), section: section["id"]!.get()!, row: id, title: Words(title), known: Words(known),
                                            other: Words(([header, info].compactMap(\.self) + choices).joined(separator: " ")), link: link, isMinor: pages.count > 1 && ["shortcut", "none", "link"].contains(kind)))
                    // Radian only has a page while the one it's opened from is there too.
                    if let link, opener[link] == nil { opener[link] = pages + [link] }
                    // Below these are websites, and there can be thousands.
                    if pages.count == 1, pages[0].last != "websites", let link {
                        links.append((pages + [link], place + " › " + title))
                    }
                }
            }
            for (pages, place) in links { add(pages, place) }
        }
        for tab in sidebar { add([tab.path], tab.name) }
        add([Page.path], "Tweaks")
        return settings
    }

    /// The words to look for. One that isn't anywhere is probably a typing mistake.
    private static func wanted(_ sidebar: [SidebarPage]) -> Words {
        let search = Words(query), tabs = sidebar.map(words)
        let fixed = search.all.map { word in
            let isKnown = tabs.contains { $0.starts(word) } || settings.contains { points($0, word) != nil || $0.place.starts(word) }
            return isKnown ? word : typos.fix(word) ?? word
        }
        return fixed == search.all ? search : Words(fixed.joined(separator: " "))
    }

    private static func words(_ tab: SidebarPage) -> Words { Words(tab.title + " " + (words[tab.path.last!] ?? "")) }

    /// The best match of each page decides where that page goes, and rows keep Radian's order.
    private static func found(_ search: Words) -> [(pages: [[String]], settings: [Setting])] {
        let matches = settings.enumerated().compactMap { index, setting in score(setting, search).map { (index, setting, $0) } }
            .sorted { ($0.2, $1.0) > ($1.2, $0.0) }.prefix(most)
        var order: [[[String]]] = []
        for match in matches where !order.contains(match.1.pages) { order.append(match.1.pages) }
        return order.map { pages in (pages, matches.filter { $0.1.pages == pages }.sorted { $0.0 < $1.0 }.map(\.1)) }
    }

    /// Nil unless every word is there.
    private static func score(_ setting: Setting, _ search: Words) -> Int? {
        var score = setting.title.text == search.text ? 10 : setting.title.text.hasPrefix(search.text) ? 5 : 0, isNamed = false
        for word in search.all {
            let isPlace = setting.place.starts(word)
            if isPlace { score += 8 }
            if let points = points(setting, word) { score += points; isNamed = true }
            else if !isPlace { return nil }
        }
        return isNamed ? score - (setting.isMinor ? 5 : setting.link != nil ? 1 : 0) : nil
    }

    private static func points(_ setting: Setting, _ word: String) -> Int? {
        setting.title.starts(word) ? 10 : setting.known.starts(word) ? 9 : setting.title.contains(word) ? 6 : setting.other.starts(word) ? 4 : nil
    }

    private static func results(_ sidebar: [SidebarPage], _ page: ([[String]]) -> Value?, like template: Value) -> Value? {
        let icon = Icons.icon(of: RTPatchNamed("settingsSearch")!)
        let search = wanted(sidebar), tabs = sidebar.filter { tab in search.all.allSatisfy(words(tab).starts) }
        let found = found(search)
        let top = found.first.flatMap { page in page.settings.max { score($0, search) ?? 0 < score($1, search) ?? 0 } }
        best = tabs.first?.path ?? top?.link ?? top?.pages.last
        var cards = [Card]()
        if !tabs.isEmpty { cards.append(Card(id: "pages", rows: tabs.map { Row(id: $0.path.joined(separator: "/"), title: $0.title, control: .link($0.path)) })) }
        if tabs.isEmpty && found.isEmpty { cards.append(Card(id: "nothing", rows: [Row(id: "nothing", title: "No settings found", control: .none)])) }
        // Shapes for the cards of results; what's in them comes from their own pages.
        cards += found.map { Card(id: sectionPrefix + $0.pages.last!.joined(separator: "\n"), header: $0.settings[0].name + " ›", rows: []) }
        guard let result = Page.page(like: template, path: path, title: "Results", icon: icon, cards: cards) else { return nil }

        var sections = result["sections"]!.elements
        if !tabs.isEmpty {
            let rows = sections[0]["rows"]!, all = rows.elements
            for (row, tab) in zip(all, tabs) { row["icon"]!.set(tab.icon) }
            rows.set(elements: all)
        }
        for (section, match) in zip(sections.suffix(found.count), found) {
            guard let page = page(match.pages) else { continue }
            var rows: [Value] = [], ids: Set<String> = []
            for source in page["sections"]!.elements {
                let wanted = match.settings.filter { $0.section == source["id"]!.get()! }.map(\.row)
                for row in source["rows"]!.elements where wanted.contains(row["id"]!.get()!) {
                    let id = row["id"]!.get(String.self)!
                    if !ids.insert(id).inserted { row["id"]!.set(source["id"]!.get(String.self)! + "/" + id) }
                    rows.append(row)
                }
            }
            section["rows"]!.set(elements: rows)
        }
        sections.removeAll { $0["rows"]!.elements.isEmpty }
        result["sections"]!.set(elements: sections)
        return result
    }

    // MARK: Words

    /// Text without case or accents. "Pop-up" is found by "pop", "up" and "popup".
    private struct Words {
        let text: String, all: [String]
        private let joined: String
        init(_ text: String) {
            self.text = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            all = self.text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
            joined = all.joined()
        }
        func starts(_ word: String) -> Bool { all.contains { $0.hasPrefix(word) } }
        func contains(_ word: String) -> Bool { word.count > 2 && joined.contains(word) }
    }

    /// What else people call Radian's settings, by page and row.
    private static let words = [
        "window": "appearance look", "window/appearance": "theme mode color", "window/layout": "layout sidebar vertical horizontal mode",
        "window/roundedCorners": "rounded corners radius", "window/windowBezel": "edge border padding margin frame",
        "window/translucency": "transparent transparency glass blur theme", "window/customizeToolbar": "buttons address bar",
        "window/bookmarks": "bookmarks favorites", "window/buttons/reloadButton": "reload", "tabs/launch": "startup start launch restore",
        "tabs/quickSwitch": "tab switcher recent", "tabs/memoryManagement": "ram sleep unload discard", "tabs/lowPower": "energy saver",
        "tabs/sync": "icloud safari bookmarks", "tabs/importData": "chrome arc dia firefox safari move", "tabs/spatialAudio": "sound surround airpods",
        "search/engine": "default google", "search/preload": "faster prefetch", "links/preload": "faster prefetch",
        "links/preview": "peek", "links/quickWindow": "little small mini popup", "links/opensIn": "external default apps",
        "websites": "sites permissions", "websites/popups": "popups", "websites/adBlocking": "adblock adblocker ads", "websites/zoom": "text size scale",
        "websites/iCloudPasswords": "keychain autofill passkeys apple", "privacy": "security", "privacy/cleanBrowsing": "adblock adblocker ads trackers ublock",
        "privacy/filterLists": "adblock ads ublock easylist", "privacy/https": "secure security", "privacy/clearHistory": "erase remove automatically",
        "privacy/deleteHistory": "erase clear remove data cache cookies", "extensions": "addons plugins", "shortcuts": "keyboard hotkeys keys",
        "radian": "version", "radian/updates": "upgrade version", "radian/releaseTrack": "beta nightly channel updates", "radian/reset": "erase start over",
        "radianTweaks/remove": "uninstall delete", "radianTweaks/Websites/popOutBetweenTabs": "pip picture video",
        "radianTweaks/Tabs & Gestures/previewURL": "url link",
    ]
}
