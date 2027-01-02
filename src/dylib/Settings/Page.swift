// Adds Tweaks, and what Search.swift finds, to the pages Radian's settings window shows.
//
// Radian describes its settings as plain values: a list of sidebar sections, and the page
// that's open with its sections and rows. Its own views draw whatever those say. So Tweaks is
// added to the values, and Radian does the rest, exactly as it does for its own pages.
import AppKit
import Observation

struct Row {
    enum Control {
        case provider
        case toggle(isOn: Bool, set: (Bool) -> Void)
        case button(String, action: () -> Void)
        case callToAction(orButton: String, action: () -> Void)
        case value(String)
        case link([String], detail: String? = nil)
        case credit(String, image: NSImage?, isPerson: Bool, url: String)
        case none
    }
    var id: String, title: String, info: String? = nil, isEnabled = true, icon: String? = nil, symbol: String? = nil  // one of Radian's own icons
    var control: Control
}

struct Card { var id: String, header: String? = nil, rows: [Row], footer: String? = nil }

// Laid out like the values of SettingsControl's cases. Closures have to be stored inside a
// struct, because Swift changes their shape when it handles them generically.
private struct Choice { let id: String; let title: String; let startsGroup: Bool }
private struct ChoiceValue<T> { let options: [T]; let selected: String; let select: (String) -> Void }
private struct ToggleValue { var isOn: Bool; var set: (Bool) -> Void }
private struct ButtonValue { var title: String; var destructive = false; var action: () -> Void }
private struct CallToActionValue { var destructive: Bool; var action: () -> Void }
private struct CreditValue { var description: String?; var open: (() -> Void)? }
private struct PortraitValue { var image: NSImage?; var name: String; var isPerson: Bool }
private struct LinkValue { var page: [String]; var detail: String? = nil }

/// Radian draws its settings again when this changes, like it does for its own settings.
@Observable private final class Changes {
    var count = 0
    init() {
        NotificationCenter.default.addObserver(forName: .RTStateChanged, object: nil, queue: nil) { [unowned self] _ in count += 1 }
    }
}

@objc(RTPage) final class Page: NSObject {
    static let path = ["radianTweaks"]
    private static let title = "Tweaks", changes = Changes()

    // MARK: Radian's types

    private static let sectionsType = property("sections", of: RTRadianSettingsSidebar)
    private static let pageType = _typeByName("6Radian12SettingsPageV")

    private static func property(_ name: String, of owner: String) -> Any.Type? {
        RTClass(owner).flatMap(Layout.fields(ofClass:))?.first { $0.name == name }?.type
    }

    /// Whether this version of Radian describes its settings in a way we can add to.
    @objc static let isSupported: Bool = {
        func has(_ type: Any.Type?, _ expected: [String: Any.Type]) -> Bool {
            guard let type else { return false }
            let fields = Layout.fields(ofStruct: type)
            return expected.allSatisfy { name, type in fields.contains { $0.name == name && $0.type == type } }
        }
        func type(_ name: String, in owner: Any.Type?) -> Any.Type? { owner.flatMap { Layout.fields(ofStruct: $0).first { $0.name == name }?.type } }

        let sidebar = sectionsType.flatMap(Layout.element), item = type("items", in: sidebar).flatMap(Layout.element)
        let section = type("sections", in: pageType).flatMap(Layout.element), row = type("rows", in: section).flatMap(Layout.element)
        guard has(item, ["title": String.self]), let id = type("page", in: item), has(id, ["path": [String].self]),
              has(pageType, ["id": id, "title": String.self, "isLoading": Bool.self]),
              has(section, ["id": String.self, "header": String?.self, "footer": String?.self]),
              has(row, ["id": String.self, "title": String.self, "info": String?.self, "isEnabled": Bool.self]),
              type("stack", in: property("navigation", of: RTRadianSettingsController)).flatMap(Layout.element) == id else { return false }

        guard let control = type("control", in: row) else { return false }
        return Layout.enumCase("toggle", of: control)?.type == (Bool, set: (Bool) -> Void).self
            && Layout.enumCase("button", of: control)?.type == (String, destructive: Bool, action: () -> Void).self
            && Layout.enumCase("value", of: control)?.type == String.self
    }()

    /// The type of what a row has on its right.
    static let controlType: Any.Type? = ["sections", "rows", "control"].reduce(pageType) { owner, name in
        owner.flatMap { Layout.fields(ofStruct: $0).first { $0.name == name }?.type }.map { Layout.element($0) ?? $0 }
    }

    /// Whether it still thanks people the way it does in About.
    private static let hasCredits: Bool = {
        guard let row = ["sections", "rows"].reduce(pageType, { owner, name in owner.flatMap { Layout.fields(ofStruct: $0).first { $0.name == name }?.type }.flatMap(Layout.element) }),
              let icon = Layout.fields(ofStruct: row).first(where: { $0.name == "icon" }).flatMap({ Layout.wrapped($0.type) }),
              let control = controlType, let credit = Layout.enumCase("credit", of: control)?.type else { return false }
        let fields = Layout.fields(ofStruct: credit)
        return Layout.enumCase("portrait", of: icon)?.type == (NSImage?, name: String, isPerson: Bool).self
            && fields.map(\.name) == ["description", "open"] && fields[0].type == String?.self && fields[1].type == (() -> Void)?.self
    }()

    /// Whether a whole row can be a red button, like Reset Radian.
    private static let hasCallToAction = controlType.flatMap { Layout.enumCase("callToAction", of: $0) }?.type == (destructive: Bool, action: () -> Void).self

    /// The classes of the arrays that hold the sidebar's sections and the open pages.
    @objc static let sectionsStorage: AnyClass = storage(sectionsType!)
    @objc static let pagesStorage: AnyClass = storage(array(of: pageType!))

    private static func array(of element: Any.Type) -> Any.Type {
        func array<T>(_: T.Type) -> Any.Type { [T].self }
        return _openExistential(element, do: array)
    }

    private static func storage(_ array: Any.Type) -> AnyClass {
        func storage<T>(_: T.Type) -> AnyClass {
            var array: [T] = []
            array.reserveCapacity(1)
            return type(of: unsafeBitCast(array, to: AnyObject.self))
        }
        return _openExistential(Layout.element(array)!, do: storage)
    }

    // MARK: Adding Tweaks

    static func stack(of controller: NSObject) -> Value { Value(controller, "navigation")!["stack"]! }

    /// The pages to show, each opened from the one before it.
    @objc(openPagesIn:) static func openPages(in controller: NSObject) -> [[String]] { stack(of: controller).elements.compactMap { $0["path"]!.get() } }

    static func open(_ pages: [[String]], in controller: NSObject) {
        let stack = stack(of: controller)
        guard let any = stack.elements.first else { return }
        stack.set(elements: pages.map { path in
            let id = Value(copying: any)
            id["path"]!.set(path)
            return id
        })
    }

    /// Goes to the Tweaks page.
    @objc(showIn:) static func show(in controller: NSObject) {
        open([path], in: controller)
        update()
    }

    /// Has Radian work out again what its settings show.
    static func update() { changes.count += 1 }

    /// Called with the arrays Radian just filled in and is about to show. Radian doesn't know our
    /// pages, so when one of those is to be shown it has gone back to its first page by now.
    /// `again` has it fill them in once more.
    @objc static func add(toSections sections: UnsafeMutableRawPointer, pages: UnsafeMutableRawPointer, of controller: NSObject,
                          open: [[String]], resultType: UnsafeRawPointer, again: () -> Void) {
        _ = changes.count
        let shown = Value(array(of: pageType!), at: pages, in: controller), all = Value(sectionsType!, at: sections, in: controller)
        let canRepeat = resultType == unsafeBitCast(Void.self as Any.Type, to: UnsafeRawPointer.self)  // nothing to clean up in between
        if canRepeat { Search.show(open, in: shown, sidebar: all, of: controller, again: again) }

        AliasEditor.update(shown, in: controller)

        let list = all.elements
        guard let items = list.last?["items"], let template = items.elements.last else { return }
        let item = Value(copying: template), id = item["page"]!
        id["path"]!.set(path)
        item["title"]!.set(title)
        setIcon(Icons.page, of: item)
        items.set(elements: items.elements + [item])
        all.set(elements: list)

        guard open.first == path, let first = shown.elements.first, let page = page(like: first) else { return }
        if let destination = open.last, let details = categoryPage(destination, like: first) {
            shown.set(elements: [page, details])
            stack(of: controller).set(elements: [id, details["id"]!])
        } else {
            shown.set(elements: [page])
            stack(of: controller).set(elements: [id])
        }
    }

    /// The Tweaks page.
    static func page(like template: Value) -> Value? { page(like: template, path: path, title: title, icon: Icons.page, cards: cards) }

    /// Without one if this Radian can't show an image there.
    static func setIcon(_ name: String?, of value: Value) {
        guard let icon = value["icon"] else { return }
        icon.clear()
        if let name, let type = Layout.wrapped(icon.type), Layout.enumCase("box", of: type)?.type == String.self { icon.set(case: "box", name) }
    }

    /// One of the icons Radian draws for its own settings, or none if it no longer has it.
    private static func setSymbol(_ name: String, of value: Value) {
        guard let icon = value["icon"], let type = Layout.wrapped(icon.type), let symbols = Layout.enumCase("settings", of: type)?.type,
              Layout.cases(of: symbols).count <= 256, Layout.cases(of: symbols).allSatisfy({ $0.type == nil }),
              let symbol = Layout.enumCase(name, of: symbols) else { return }
        icon.set(case: "settings", UInt8(symbol.tag))  // enums without values are stored as their number
    }

    /// A copy without anything that can be left out.
    static func blank(_ template: Value) -> Value {
        let value = Value(copying: template)
        for field in Layout.fields(ofStruct: value.type) { value[field.name]!.clear() }
        return value
    }

    static func page(like template: Value, path: [String], title: String, icon: String?, symbol: String? = nil, cards: [Card] = []) -> Value? {
        guard let section = template["sections"]!.elements.first(where: { !$0["rows"]!.elements.isEmpty }) else { return nil }
        let row = section["rows"]!.elements[0], page = blank(template)
        page["id"]!["path"]!.set(path)
        page["title"]!.set(title)
        page["isLoading"]!.set(false)
        setIcon(icon, of: page)
        if let symbol { setSymbol(symbol, of: page) }
        page["sections"]!.set(elements: cards.map { card in
            let value = blank(section)
            value["id"]!.set(card.id)
            value["header"]!.set(card.header)
            value["footer"]!.set(card.footer)
            value["rows"]!.set(elements: card.rows.map { make($0, like: row) })
            return value
        })
        return page
    }

    static func make(_ row: Row, like template: Value) -> Value {
        let value = blank(template), control = value["control"]!
        value["id"]!.set(row.id)
        value["title"]!.set(row.title)
        value["info"]!.set(row.info)
        value["isEnabled"]!.set(row.isEnabled)
        setIcon(row.icon, of: value)
        if let symbol = row.symbol { setSymbol(symbol, of: value) }
        switch row.control {
        case .provider: setProvider(control)
        case .toggle(let isOn, let set): control.set(case: "toggle", ToggleValue(isOn: isOn, set: set))
        case .button(let title, let action): control.set(case: "button", ButtonValue(title: title, action: action))
        case .callToAction(let title, let action):
            if hasCallToAction { control.set(case: "callToAction", CallToActionValue(destructive: true, action: action)) }
            else { control.set(case: "button", ButtonValue(title: title, destructive: true, action: action)) }
        case .value(let text): control.set(case: "value", text)
        case .link(let page, let detail): control.set(case: "link", LinkValue(page: page, detail: detail))
        case .credit(let text, let image, let isPerson, let url):
            value["icon"]!.set(case: "portrait", PortraitValue(image: image, name: row.title, isPerson: isPerson))
            control.set(case: "credit", CreditValue(description: text) { NSApp.delegate?.application?(NSApp, open: [URL(string: url)!]) })
        case .none: control.set(case: "none")
        }
        return value
    }

    private static var cards: [Card] { tweaks + [removal] + (hasCredits ? [thanks] : []) }

    private static let removal = Card(id: "remove", rows: [Row(id: "remove", title: "Remove RadianTweaks…", control: .callToAction(orButton: "Remove…", action: confirmRemoval))])

    private static func confirmRemoval() {
        guard let window = RTViews(RTRadianSettingsSidebar).first?.window else { return }
        let alert = NSAlert()
        alert.messageText = "Remove RadianTweaks?"
        alert.informativeText = "Radian closes and opens again without tweaks. Your choices on this page are deleted."
        alert.addButton(withTitle: "Remove").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { RTRemoveTweaks() } }
    }

    /// Settings.m finds the rows by these.
    @objc static let creditTitles = Set(thanks.rows.map(\.title))

    private static let contributors = Contributor.all.map {
        Row(id: $0.name, title: $0.name, control: .credit($0.work, image: $0.image, isPerson: true, url: "https://github.com/" + ($0.login ?? $0.name)))
    }

    private static let thanks = Card(id: "thanks", header: "Special Thanks", rows: [
        // Radian has the picture for About.
        Row(id: "oleksii", title: "Oleksii", control: .credit("For making Radian and supporting me.", image: NSImage(named: "Credits/Oleksii"), isPerson: true, url: "https://x.com/oleksiibe")),
        // Radian has Dia's logo for importing from it.
        Row(id: "diaTweaks", title: "DiaTweaks", control: .credit("JaceThings’ tweaks for Dia inspired these.", image: Icons.portrait("Onboarding/Dia"), isPerson: false, url: "https://github.com/JaceThings/DiaTweaks")),
    ] + contributors)

    private static var patches: [OpaquePointer] {
        UnsafeBufferPointer(start: RTPatches, count: RTPatchCount).compactMap { $0 }
    }

    private static var running: Bool { RTSafeMode == .off && !RTPaused() }

    private static func setting(_ patch: OpaquePointer) -> Row {
        Row(id: RTPatchKey(patch), title: RTPatchTitle(patch), info: RTPatchDetail(patch),
            isEnabled: running && RTSwitchWorks(patch), icon: Icons.icon(of: patch),
            control: RTPatchUnavailable(patch) ? .value("Needs an update") : .toggle(isOn: RTSavedOn(patch)) { on in
                if on && RTPatchNeedsConfirm(patch) {
                    update()
                    RTConfirmPatch(patch) { allowed in
                        if allowed { RTSavePatch(patch, true) }
                        RTPostStateChanged()
                    }
                } else {
                    RTSavePatch(patch, on)
                }
            })
    }

    // MARK: Categories

    /// Each section of tweaks has a page of its own, opened from the Tweaks page.
    private struct Category {
        let name: String
        var patches: [OpaquePointer]

        var path: [String] { Page.path + [name] }

        /// Radian's icon for the same topic. It has none for agents.
        var symbol: String? { ["Sidebar": "windowSidebar", "Tabs & Gestures": "tabs", "Search": "search", "Websites": "websites"][name] }
        var icon: String? { name == "Agents" ? Icons.agents : nil }

        /// How many tweaks are on, or that one of those doesn't work with this Radian.
        var summary: String? {
            let on = patches.filter { RTPatchPartOf($0) == nil && RTSavedOn($0) && RTSwitchWorks($0) }
            if on.contains(where: RTPatchUnavailable) { return "Needs an update" }
            return Page.running && !on.isEmpty ? "\(on.count) On" : nil
        }

        /// A tweak with options gets a card with those below it, like QuickSwitch in Radian's Tabs.
        var cards: [Card] {
            var cards: [Card] = [], isOpen = false  // whether the last card takes more tweaks
            for patch in patches {
                let row = Page.setting(patch), hasOptions = patches.contains { RTPatchPartOf($0) == row.id }
                if RTPatchPartOf(patch) != nil || isOpen && !hasOptions, !cards.isEmpty { cards[cards.count - 1].rows.append(row) }
                else { cards.append(Card(id: row.id, rows: [row])); isOpen = !hasOptions }
                if row.id == "searchRouter" {
                    cards[cards.count - 1].rows.append(Row(id: "searchProvider", title: "AI Search", isEnabled: Page.running && RTSavedOn(patch) && !RTPatchUnavailable(patch), control: .provider))
                }
            }
            return cards
        }
    }

    /// In the order of their first tweaks.
    private static var categories: [Category] {
        patches.reduce(into: []) { all, patch in
            let name = RTPatchSection(patch)!
            if let index = all.firstIndex(where: { $0.name == name }) { all[index].patches.append(patch) } else { all.append(Category(name: name, patches: [patch])) }
        }
    }

    /// The page of a category, if that's what is there.
    static func categoryPage(_ destination: [String], like template: Value) -> Value? {
        guard let category = categories.first(where: { $0.path == destination }) else { return nil }
        return page(like: template, path: destination, title: category.name, icon: category.icon, symbol: category.symbol, cards: category.cards)
    }

    // Use Radian’s own SettingsControl.choice, including its keyboard and accessibility behavior.
    private static func setProvider(_ control: Value) {
        let selected = SearchProvider.selected(in: RTDefaults()).rawValue
        control.set(case: "value", selected)
        guard let payload = Layout.enumCase("choice", of: control.type)?.type,
              let array = Layout.element(0, ofTuple: payload)?.type, let item = Layout.element(array),
              Layout.element(1, ofTuple: payload)?.type == String.self,
              Layout.element(2, ofTuple: payload)?.type == ((String) -> Void).self else { return }
        let fields = Layout.fields(ofStruct: item)
        guard fields.map(\.name) == ["id", "title", "startsGroup"], fields.map(\.offset) == [0, 16, 32],
              fields[0].type == String.self, fields[1].type == String.self, fields[2].type == Bool.self else { return }
        func populate<T>(_ type: T.Type) {
            guard MemoryLayout<T>.size == MemoryLayout<Choice>.size,
                  payload == ([T], selected: String, select: (String) -> Void).self else { return }
            let options = SearchProvider.allCases.map { unsafeBitCast(Choice(id: $0.rawValue, title: $0.rawValue, startsGroup: false), to: T.self) }
            control.set(case: "choice", ChoiceValue(options: options, selected: selected) { value in
                guard SearchProvider(rawValue: value) != nil else { return }
                RTDefaults().set(value, forKey: "searchProvider")
                RTPostStateChanged()
            })
        }
        _openExistential(item, do: populate)
    }

    private static var tweaks: [Card] {
        var cards = [RTSafeMode != .off
            ? Card(id: "safe", rows: [Row(id: "safe", title: "Safe Mode", control: .button("Turn Off") { RTLeaveSafeMode() })],
                   footer: "Tweaks are off because Radian crashed twice.")
            : Card(id: "main", rows: [Row(id: "main", title: "Enable Tweaks", control: .toggle(isOn: !RTPaused()) { RTSetPaused(!$0) })])]
        if Search.isSupported {
            cards.append(Card(id: "categories", rows: categories.map {
                Row(id: $0.name, title: $0.name, icon: $0.icon, symbol: $0.symbol, control: .link($0.path, detail: $0.summary))
            }))
        } else {
            // This Radian has no rows that open pages, so everything is on this one.
            for category in categories {
                var own = category.cards
                own[0].header = category.name
                cards += own
            }
        }
        guard !RTRadianUpdatesItself() else {
            cards.append(Card(id: "updates", header: "Updates", rows: updates))
            return cards
        }
        let radian = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        cards.append(Card(id: "updates", header: "Updates", rows: updates + [
            Row(id: "radian", title: "Radian \(radian)", control: RTNewerRadian() == nil && RTRadianChecked() != nil ? .value("Up to date")
                : .button(RTNewerRadian() == nil ? "Check for Updates" : "Relaunch to Update") { RTUpdateRadian() }),
        ], footer: updateNote))
        return cards
    }

    private static var updateNote: String {
        if let newer = RTNewerRadian() { return "Radian \(newer) is out. Radian opens without tweaks to install it, and they come back when it’s done." }
        if let checked = RTRadianChecked() { return "Checked \(checked.formatted(.relative(presentation: .named))). Radian checks each time it opens." }
        return "Radian hasn’t checked for updates in a while. Checking now reopens it for a few seconds."
    }

    private static var updates: [Row] {
        guard let version = RTInstalledVersion() else {
            return [Row(id: "version", title: "Version", control: .value("Built from source"))]
        }
        // Always a button, like the one in About, so Radian animates its title when that changes.
        let step = RTCurrentUpdateStep(), waiting = RTWaitingVersion(), control: Row.Control = switch step {
        case .checking: .button("Checking…") {}
        case .downloading: .button("Downloading…") {}
        default: if let waiting { .button("Relaunch for \(waiting)") { RTRelaunchToUpdate() } }
            else { .button("Check Now") { RTCheckForUpdate() } }
        }
        let isAvailable = waiting != nil || step == .downloading
        return [
            Row(id: "version", title: "Version", control: .value(version.hasPrefix("v") ? String(version.dropFirst()) : version)),
            Row(id: "update", title: isAvailable ? "Update Available" : "Latest Update", isEnabled: step == .none, symbol: isAvailable ? "update" : "updateLatest", control: control),
            Row(id: "auto", title: "Update RadianTweaks Automatically", control: .toggle(isOn: RTAutoUpdate()) { RTSetAutoUpdate($0) }),
        ]
    }

    // MARK: Arrow keys

    /// Radian's arrow keys only know its own pages, so this handles moving to and from Tweaks.
    @objc static func moveSelection(by step: Int, in sidebar: NSView) -> Bool {
        let pages = Value(sidebar, "sections")!.elements.flatMap { $0["items"]!.elements }.compactMap { $0["page"]!["path"]!.get([String].self) }
        let rows = RTViews(RTRadianSettingsSidebarRow).filter { $0.isDescendant(of: sidebar) }
        guard let selected = rows.first(where: { RTBool($0, "isSelected") }).flatMap(page), let index = pages.firstIndex(of: selected),
              let tweaks = pages.firstIndex(of: path), index == tweaks || index + step == tweaks else { return false }
        if pages.indices.contains(index + step) { _ = rows.first { page($0) == pages[index + step] }?.accessibilityPerformPress() }
        return true
    }

    private static func page(_ row: NSView) -> [String]? {
        Value(row, "item")?.unwrapped?["page"]?["path"]?.get()
    }
}
