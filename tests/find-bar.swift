import AppKit
import FoundationModels

// No browser or Apple Intelligence needed. Mirror the native properties we read.
private struct Result {
    var identifier = 1
    var count = 0
    var isFinal = true
}
private struct Navigation {
    var url = URL(string: "https://example.org")!
    var isLoading = false
}
private class Session: NSObject {
    let bridge = NSObject()
    let container = NSView()
    var contentGeneration = UUID()
}
private class Tab {
    var _findQuery = "where?"
    var _findResult: Result?
    var _findIsVisible = true
    var _nextFindIdentifier = 2
    var _navigation = Navigation()
    let _session = Session()
}
private class Bar: NSView {
    let tab = Tab()
    let field = NSTextField(frame: NSRect(x: 12, y: 9, width: 108, height: 18))
    let countPill = CALayer()
    let countText = CATextLayer()
    let previous = NSView(frame: NSRect(x: 224, y: 4, width: 32, height: 28))
    let next = NSView(frame: NSRect(x: 256, y: 4, width: 32, height: 28))
}

@main struct Test {
    @MainActor static func main() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
                              styleMask: .borderless, backing: .buffered, defer: true)
        let bar = Bar(frame: NSRect(x: 350, y: 450, width: 324, height: 36))
        let tab = bar.tab
        window.contentView!.addSubview(tab._session.container)
        window.contentView!.addSubview(bar)
        for view in [bar.previous, bar.next, bar.field] { bar.addSubview(view) }
        bar.field.stringValue = tab._findQuery
        func eligible() -> FindRequest? { FindRequest(tab: tab, input: bar.field.stringValue) }
        assert(eligible() == nil)
        tab._findResult = Result(isFinal: false)
        assert(eligible() == nil)
        tab._findResult = Result(count: 1)
        assert(eligible() == nil)
        tab._findResult = Result()
        tab._nextFindIdentifier = 3
        assert(eligible() == nil)
        tab._nextFindIdentifier = 2
        let initial = eligible()
        assert(initial != nil)
        tab._session.contentGeneration = UUID()
        assert(eligible() != initial)
        tab._navigation.isLoading = true
        assert(eligible() == nil)
        tab._navigation.isLoading = false
        tab._findIsVisible = false
        assert(eligible() == nil)
        tab._findIsVisible = true
        bar.field.stringValue = "changed"
        assert(eligible() == nil)
        tab._findQuery = "  "
        bar.field.stringValue = "  "
        assert(eligible() == nil)
        tab._findQuery = "Where is the festival held?"
        bar.field.stringValue = tab._findQuery
        AskPage.observe(bar)
        assert(!bar.previous.isHidden)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        assert(bar.previous.isHidden && bar.next.isHidden)
        let ask = bar.subviews.compactMap { $0 as? NSButton }.first { $0.title == "Ask" }!
        assert(ask.frame.maxX == bar.next.frame.maxX)
        assert(bar.field.frame.width > 215 && bar.field.frame.maxX + 8 == ask.frame.minX)
        assert(bar.countPill.opacity == 0 && bar.countText.opacity == 0)
        bar.field.frame.size.width = 118
        AskPage.observe(bar)
        assert(bar.field.frame.maxX + 8 == ask.frame.minX)
        assert(!ask.isBordered)
        precondition(ask.target?.responds(to: ask.action!) == true, "Ask must target an instance method")
        precondition(NSStringFromSelector(ask.action!) == "askClicked:")
        // FindField sends its edit notification before Radian commits the new
        // query, advances the search ID, and calls the browser bridge.
        func edit(_ text: String, navigate: Bool = false) -> Bool {
            bar.field.stringValue = text
            AskPage.edited(bar)
            tab._findQuery = text
            let id = tab._nextFindIdentifier
            tab._nextFindIdentifier += 1
            tab._findResult = nil
            if navigate { tab._session.contentGeneration = UUID() }
            assert(AskPage.cachedSession(NSObject(), text: text, identifier: id) == nil)
            guard AskPage.cachedSession(tab._session.bridge, text: text, identifier: id) === tab._session else { return false }
            assert(AskPage.cachedSession(tab._session.bridge, text: text, identifier: id) == nil)
            tab._findResult = Result(identifier: id)
            AskPage.observe(bar)
            return true
        }
        let prefix = tab._findQuery
        for suffix in [" W", " Wh", " Why", " Wh", " When", ""] {
            assert(edit(prefix + suffix))
            assert(ask.superview === bar && bar.countPill.opacity == 0 && bar.field.frame.width > 215)
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        assert(ask.superview === bar && bar.countPill.opacity == 0)
        print("✓ Reused a final zero across typing and backspacing without restoring the count")
        if CommandLine.arguments.contains("--live"), SystemLanguageModel.default.isAvailable {
            ask.performClick(nil)
            let card = window.contentView!.subviews.compactMap { $0 as? AnswerCard }.first!
            let deadline = Date(timeIntervalSinceNow: 30)
            var source: String?
            while source == nil && Date() < deadline {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
                if case .answer(_, let found) = card.state.content { source = found }
            }
            assert(source.map { !$0.isEmpty && "The festival is held in Oaxaca, Mexico.".contains($0) } == true)
            assert(card.state.isShown && card.frame.width == bar.frame.width && card.frame.maxY < bar.frame.minY)
            card.showSource()
            assert(tab._session.container.identifier?.rawValue == "jumped")
            assert(AskPage.submit(bar, field: bar.field))
            assert(edit(prefix + " Today?"))
            assert(card.superview == nil && ask.superview === bar)
            print("✓ Live Ask click, source action, Return and edit cancellation")
        }
        assert(!edit("Where"))
        tab._findResult = Result(identifier: tab._nextFindIdentifier - 1, count: 2)
        assert(!AskPage.submit(bar, field: bar.field))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        assert(!bar.previous.isHidden && !bar.next.isHidden)
        assert(bar.field.frame.width == 118 && bar.countPill.opacity == 1 && bar.countText.opacity == 1)
        assert(!window.contentView!.subviews.contains { $0 is AnswerCard })
        assert(!edit("Where else"))
        tab._findResult = Result(identifier: tab._nextFindIdentifier - 1, isFinal: false)
        assert(!edit("Where else?"))
        tab._findResult = Result(identifier: tab._nextFindIdentifier - 1)
        assert(!edit("Where else? more", navigate: true))
        tab._findResult = Result(identifier: tab._nextFindIdentifier - 1)
        assert(!edit("What else? more"))
        AskPage.stop()
        assert(AskPage.content(answer: "14 euros", source: "Tickets cost 14 euros.") == .answer("14 euros", source: "Tickets cost 14 euros."))
        assert(AskPage.content(answer: "tickets cost 14 euros", source: "Tickets cost 14 euros.") == .answer("", source: "Tickets cost 14 euros."))
        print("✓ Find only offers Ask for a current, final zero and restores navigation")
    }
}
