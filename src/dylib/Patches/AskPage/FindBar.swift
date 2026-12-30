import AppKit
import FoundationModels
import SwiftUI

/// Snapshot the tab owned by this particular find bar, including the document
/// generation so a reload of the same URL also cancels a pending answer.
struct FindRequest: Equatable {
    let query: String
    let identifier: Int
    let container: NSView
    let url: URL
    let generation: AnyHashable

    init?(tab: Any, input: String) {
        guard child(tab, "_findIsVisible") as? Bool == true,
              let query = child(tab, "_findQuery") as? String, query == input,
              !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let result = child(tab, "_findResult"),
              child(result, "isFinal") as? Bool == true,
              child(result, "count") as? Int == 0,
              let identifier = child(result, "identifier") as? Int,
              let next = child(tab, "_nextFindIdentifier") as? Int, next > 1, identifier == next - 1,
              let navigation = child(tab, "_navigation"),
              child(navigation, "isLoading") as? Bool == false,
              let url = child(navigation, "url") as? URL,
              let session = child(tab, "_session"),
              let generation = child(session, "contentGeneration") as? AnyHashable,
              let container = child(session, "container") as? NSView else { return nil }
        self.query = query
        self.identifier = identifier
        self.container = container
        self.url = url
        self.generation = generation
    }
}

/// Comes and goes like the buttons Radian has here: a fade, and a little growth from the middle.
private func show(_ view: NSView, _ shows: Bool, then done: @escaping () -> Void = {}) {
    guard let layer = view.layer, view.window?.isVisible == true, !view.isHiddenOrHasHiddenAncestor else {
        view.alphaValue = shows ? 1 : 0
        return done()
    }
    let now = layer.animation(forKey: "RTFade") == nil ? nil : layer.presentation()
    let x = (0.5 - layer.anchorPoint.x) * layer.bounds.width, y = (0.5 - layer.anchorPoint.y) * layer.bounds.height
    let small = CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(x, y, 0), 0.8, 0.8, 1), -x, -y, 0)
    CATransaction.begin()
    CATransaction.setCompletionBlock(done)
    func animate(_ path: String, _ key: String, from: Any, to: Any) {
        let animation = shows ? CASpringAnimation(perceptualDuration: Motion.spring.response, bounce: 0.14) : CABasicAnimation()
        animation.keyPath = path
        animation.fromValue = from
        animation.toValue = to
        animation.duration = (animation as? CASpringAnimation)?.settlingDuration ?? 0.12
        if !shows { animation.timingFunction = CAMediaTimingFunction(name: .easeOut) }
        layer.add(animation, forKey: key)
    }
    animate("opacity", "RTFade", from: now?.opacity ?? (shows ? 0 : layer.opacity), to: shows ? 1 : 0)
    if !Motion.isReduced { animate("transform", "RTMove", from: now?.transform ?? (shows ? small : CATransform3DIdentity), to: shows ? CATransform3DIdentity : small) }
    view.alphaValue = shows ? 1 : 0
    CATransaction.commit()
}

/// A button like Radian's own in the find bar, with a word instead of an icon.
private final class AskButton: NSButton {
    private let capsule = CALayer(), label = NSTextField(labelWithString: "Ask")
    private var isPointed = false { didSet { shade() } }
    private var isPressed = false { didSet { shade(); press() } }
    private var tracking: NSTrackingArea?
    private var ink = NSColor.labelColor

    init() {
        super.init(frame: .zero)
        title = "Ask"
        isBordered = false
        focusRingType = .none
        wantsLayer = true
        capsule.cornerCurve = .continuous
        layer?.addSublayer(capsule)
        label.setAccessibilityElement(false)
        addSubview(label)
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { nil }

    /// The find bar goes by the page's colors, not the window's.
    func match(_ field: NSTextField) {
        let color = field.textColor ?? .labelColor
        if label.font != field.font { label.font = field.font ?? .systemFont(ofSize: 13) }
        guard ink != color || label.textColor != color else { return }
        ink = color
        label.textColor = color
        shade()
    }

    override var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = window?.isVisible == true ? 0.2 : 0
                label.animator().alphaValue = isEnabled ? 1 : 0.35
            }
            shade()
        }
    }

    override func draw(_ dirtyRect: NSRect) {}

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        capsule.frame = bounds
        capsule.cornerRadius = bounds.height / 2
        CATransaction.commit()
        let size = label.fittingSize
        label.frame = NSRect(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
        if let window { isPointed = window.isKeyWindow && bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseEntered(with event: NSEvent) { isPointed = true }
    override func mouseExited(with event: NSEvent) { isPointed = false }
    override func mouseDown(with event: NSEvent) {
        isPressed = isEnabled
        super.mouseDown(with: event)  // until it's let go
        isPressed = false
    }

    private func shade() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.12)
        var color: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            color = ink.withAlphaComponent(!isEnabled ? 0.05 : isPressed ? 0.16 : isPointed ? 0.1 : 0.06).cgColor
        }
        capsule.backgroundColor = color
        CATransaction.commit()
    }

    private func press() {
        guard let layer, !Motion.isReduced else { return }
        let x = (0.5 - layer.anchorPoint.x) * bounds.width, y = (0.5 - layer.anchorPoint.y) * bounds.height
        let small = CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(x, y, 0), 0.94, 0.94, 1), -x, -y, 0)
        let spring = CASpringAnimation(perceptualDuration: 0.25, bounce: 0.3)
        spring.keyPath = "transform"
        spring.fromValue = layer.presentation()?.transform ?? layer.transform
        spring.toValue = isPressed ? small : CATransform3DIdentity
        spring.duration = spring.settlingDuration
        spring.fillMode = .forwards
        spring.isRemovedOnCompletion = !isPressed
        layer.add(spring, forKey: "RTMove")
    }
}

@MainActor @objc(RTAskPage) final class AskPage: NSObject {
    private static let bars = NSMapTable<NSView, AskPage>.weakToStrongObjects()
    private weak var bar: NSView?
    private weak var field: NSTextField?
    private weak var previous: NSView?
    private weak var next: NSView?
    private weak var countPill: CALayer?
    private weak var countText: CALayer?
    private var countOpacity: (pill: Float, text: Float)?
    private var originalWidth: CGFloat?
    private var expandedWidth: CGFloat?
    private var timer: Timer?
    // Only a final native miss can establish a prefix. Subsequent edits
    // keep that original prefix, so backspacing within the suffix is cheap.
    private var missedPrefix: String?
    private var reusedIdentifier: Int?
    private var pendingEdit: (previous: FindRequest, input: String)?
    private var candidate: FindRequest?
    private var request: FindRequest?
    private var work: Task<Void, Never>?
    private var source: String?
    private let ask = AskButton()
    /// Whether Ask is in place of the arrows. It can still be on its way out when it isn't.
    private var isOffered = false
    private var isWarm = false
    private lazy var card = AnswerCard { [weak self] in self?.showSource() }

    @objc static func observe(_ bar: NSView) {
        guard bar.window != nil, !bar.isHiddenOrHasHiddenAncestor else { return }
        if let controller = bars.object(forKey: bar) {
            // Radian lays out its count and editor again on every search update.
            if controller.isOffered, !controller.leave() {
                let value = controller.current()
                controller.adoptCachedResult(value)
                if value == controller.request { controller.layoutAsk() }
                else if controller.pendingEdit == nil && controller.reusedIdentifier == nil { controller.clear() }
            }
            return
        }
        guard let controller = AskPage(bar) else { return }
        bars.setObject(controller, forKey: bar)
        controller.start()
    }

    @objc static func edited(_ bar: NSView) {
        if bars.object(forKey: bar) == nil { observe(bar) }
        guard let controller = bars.object(forKey: bar), let field = controller.field,
              let tab = child(bar, "tab"), let old = child(tab, "_findQuery") as? String,
              let previous = controller.current(input: old),
              !((field.currentEditor() as? NSTextView)?.hasMarkedText() ?? false) else {
            bars.object(forKey: bar)?.clear()
            return
        }
        let input = field.stringValue
        controller.adoptCachedResult(previous)
        let prefix = controller.request == previous ? controller.missedPrefix ?? old : old
        guard input != old, input.hasPrefix(prefix) else {
            controller.clear()
            return
        }
        controller.cancelAnswer()
        controller.missedPrefix = prefix
        controller.pendingEdit = (previous, input)
    }

    // Radian has committed the new query and cleared the old result by the
    // time it dispatches to CEF. Consume the edit once, on that bridge only.
    @objc static func cachedSession(_ bridge: NSObject, text: String, identifier: Int) -> NSObject? {
        for case let controller as AskPage in bars.objectEnumerator()?.allObjects ?? [] {
            guard let edit = controller.pendingEdit, let bar = controller.bar,
                  let tab = child(bar, "tab"), let session = child(tab, "_session") as? NSObject,
                  child(session, "bridge") as? NSObject === bridge else { continue }
            controller.pendingEdit = nil
            guard edit.input == text, controller.field?.stringValue == text,
                  !bar.isHiddenOrHasHiddenAncestor, let window = bar.window,
                  edit.previous.container.window === window,
                  !edit.previous.container.isHiddenOrHasHiddenAncestor,
                  child(tab, "_findIsVisible") as? Bool == true,
                  child(tab, "_findQuery") as? String == text,
                  identifier > 1, identifier < Int.max, edit.previous.identifier == identifier - 1,
                  child(tab, "_nextFindIdentifier") as? Int == identifier + 1,
                  child(session, "container") as? NSView === edit.previous.container,
                  child(session, "contentGeneration") as? AnyHashable == edit.previous.generation,
                  let navigation = child(tab, "_navigation"),
                  child(navigation, "isLoading") as? Bool == false,
                  child(navigation, "url") as? URL == edit.previous.url else {
                controller.clear()
                return nil
            }
            controller.reusedIdentifier = identifier
            return session
        }
        return nil
    }

    private func adoptCachedResult(_ value: FindRequest?) {
        guard let value, reusedIdentifier == value.identifier else { return }
        reusedIdentifier = nil
        candidate = value
        request = value
    }

    @objc static func submit(_ bar: NSView, field: NSControl) -> Bool {
        guard let controller = bars.object(forKey: bar), controller.field === field else { return false }
        controller.adoptCachedResult(controller.current())
        guard controller.isOffered, controller.current() == controller.request,
              controller.request != nil else { return false }
        controller.submit()
        return true
    }

    @objc static func stop() {
        for case let controller as AskPage in bars.objectEnumerator()?.allObjects ?? [] { controller.reset() }
        bars.removeAllObjects()
    }

    private init?(_ bar: NSView) {
        guard let field = child(bar, "field") as? NSTextField,
              let previous = child(bar, "previous") as? NSView,
              let next = child(bar, "next") as? NSView else { return nil }
        self.bar = bar
        self.field = field
        countPill = child(bar, "countPill") as? CALayer
        countText = child(bar, "countText") as? CALayer
        self.previous = previous
        self.next = next
        super.init()
        ask.target = self
        ask.action = #selector(askClicked(_:))
        ask.match(field)
        ask.identifier = NSUserInterfaceItemIdentifier("find-ask")
        ask.toolTip = "Ask about this page (Return)"
        ask.setAccessibilityHelp(ask.toolTip)
    }

    private func start() {
        // A final CEF update need not change the bar's layout. Watch just while
        // Find is visible, without polling the browser or reading page text.
        timer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.refresh()
            }
        }
        // Closing Find takes the keyboard from the field first. This way the card goes with the bar, not after it.
        NotificationCenter.default.addObserver(self, selector: #selector(editingEnded), name: NSControl.textDidEndEditingNotification, object: field)
        refresh()
    }

    @objc private func editingEnded() {
        DispatchQueue.main.async { [weak self] in _ = self?.leave() }
    }

    /// Whether Find is closing. The bar fades out as it is, so everything in it stays until it's gone.
    private func leave() -> Bool {
        guard let bar, bar.window != nil, !bar.isHiddenOrHasHiddenAncestor else { return false }
        if let tab = child(bar, "tab"), child(tab, "_findIsVisible") as? Bool == true { return false }
        cancelAnswer()
        return true
    }

    private func current(input: String? = nil) -> FindRequest? {
        guard let bar, let window = bar.window, !bar.isHiddenOrHasHiddenAncestor,
              let field, let tab = child(bar, "tab"),
              let value = FindRequest(tab: tab, input: input ?? field.stringValue),
              value.container.window === window, !value.container.isHiddenOrHasHiddenAncestor else { return nil }
        return value
    }

    private func refresh() {
        guard let bar, bar.window != nil, !bar.isHiddenOrHasHiddenAncestor else {
            reset()
            if let bar { Self.bars.removeObject(forKey: bar) }
            return
        }
        if leave() { return }
        let value = current()
        adoptCachedResult(value)
        if value == nil { candidate = nil }
        if request != value {
            // Wait for two consecutive observations. Rapid edits can produce
            // a late final zero just before the new result arrives.
            if candidate != value || value == nil {
                clear()
                candidate = value
                return
            }
            request = value
            missedPrefix = value?.query
        }
        guard value != nil else { return }
        layoutAsk()
        if card.state.isShown { place() }
    }

    // The zero-count badge and disabled arrows are redundant once Ask
    // appears. Leave the native bar, field editor and Done button in place.
    private func layoutAsk() {
        guard let field, let previous, let next, let parent = previous.superview,
              next.superview === parent, field.superview === parent else { return }
        let slot = previous.frame.union(next.frame)
        guard slot.width >= 36 else { return }
        ask.match(field)
        let width = min(slot.width, ceil(ask.title.size(withAttributes: [.font: field.font ?? NSFont.systemFont(ofSize: 13)]).width) + 20)
        let frame = NSRect(x: slot.maxX - width, y: slot.minY, width: width, height: slot.height)
        if ask.frame != frame { ask.frame = frame }
        let isNew = !isOffered
        if isNew {
            isOffered = true
            if ask.superview == nil { parent.addSubview(ask) }
            ask.layoutSubtreeIfNeeded()
            show(ask, true)
            for arrow in [previous, next] {
                show(arrow, false) { [weak self] in
                    guard let self, self.isOffered else { return }
                    arrow.isHidden = true
                    arrow.alphaValue = 1
                }
            }
        }
        // Loading the model takes longer than finishing the question. One word is more likely just a search.
        if !isWarm, field.stringValue.contains(" ") {
            isWarm = true
            PageAnswer.warmUp()
        }
        guard countPill != nil, countText != nil else { return }
        setCountVisible(false, animated: isNew)
        let available = max(0, frame.minX - field.frame.minX - 8)
        if field.frame.width != expandedWidth { originalWidth = field.frame.width }
        expandedWidth = available
        if field.frame.width != available {
            field.setFrameSize(NSSize(width: available, height: field.frame.height))
        }
    }

    private func setCountVisible(_ visible: Bool, animated: Bool) {
        // Leave Radian in control of the layers’ hidden state and original tint.
        guard let countPill, let countText else { return }
        if countOpacity == nil { countOpacity = (countPill.opacity, countText.opacity) }
        guard let saved = countOpacity else { return }
        if visible { countOpacity = nil }
        let pill = visible ? saved.pill : 0
        let text = visible ? saved.text : 0
        guard countPill.opacity != pill || countText.opacity != text else { return }
        CATransaction.begin()
        // Radian sets it again after every key press, which nobody should see.
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.12)
        countPill.opacity = pill
        countText.opacity = text
        CATransaction.commit()
    }

    private func reset() {
        timer?.invalidate()
        timer = nil
        NotificationCenter.default.removeObserver(self)
        clear()
    }

    private func cancelAnswer() {
        work?.cancel()
        work = nil
        ask.isEnabled = true
        source = nil
        if card.superview != nil { card.hide() }
    }

    private func clear() {
        cancelAnswer()
        candidate = nil
        request = nil
        missedPrefix = nil
        pendingEdit = nil
        reusedIdentifier = nil
        if isOffered {
            isOffered = false
            isWarm = false
            show(ask, false) { [weak self] in
                guard let self, !self.isOffered else { return }
                self.ask.removeFromSuperview()
            }
            if let originalWidth, let field {
                setCountVisible(true, animated: true)
                if field.frame.width == expandedWidth {
                    field.setFrameSize(NSSize(width: originalWidth, height: field.frame.height))
                }
                bar?.needsLayout = true
            }
            originalWidth = nil
            expandedWidth = nil
            for case let arrow? in [previous, next] {
                arrow.isHidden = false
                show(arrow, true)
            }
        }
    }

    private func display(_ content: AnswerState.Content) {
        guard bar != nil else { return }
        if case .answer(_, let source) = content { self.source = source } else { source = nil }
        place()
        card.show(content)
    }

    private func place() {
        guard let bar else { return }
        let appearance = field?.effectiveAppearance ?? bar.effectiveAppearance
        if card.appearance?.name != appearance.name { card.appearance = appearance }
        card.place(under: bar)
    }

    /// The model often answers with the passage itself. Then there's no need to say it twice.
    static func content(answer: String, source: String?) -> AnswerState.Content {
        let edges = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        let isRepeated = source?.trimmingCharacters(in: edges).caseInsensitiveCompare(answer.trimmingCharacters(in: edges)) == .orderedSame
        return .answer(isRepeated ? "" : answer, source: source)
    }

    // Keep table columns and line breaks intact. Give the model context for
    // "this section" and include text normally absent from body.innerText.
    static let pageText = #"""
    (() => {
        const body = document.body;
        if (!body) return "";
        const chunks = [];
        const add = (text, limit) => {
            if (text?.trim()) chunks.push(text.trim().slice(0, limit));
        };
        const text = body.innerText;
        // A single main article can start hundreds of words after navigation
        // and file lists. Keep its introduction first, without duplicating it
        // or discarding the rest of the page.
        const articles = body.querySelectorAll("article");
        const article = articles.length === 1 ? articles[0].innerText?.trim() : "";
        const start = article && article.length > text.length / 2 ? text.indexOf(article) : -1;
        if (start >= 0) add(article, 2000000);
        if (!text.includes(document.title)) add(document.title, 512);
        const selected = document.getSelection();
        if (selected && !selected.isCollapsed && selected.anchorNode &&
            !selected.anchorNode.parentElement?.closest('input,textarea,[contenteditable]')) {
            add(selected.toString(), 3000);
        }
        const visible = element => element.getClientRects().length && element.checkVisibility({visibilityProperty: true});
        const headings = [...body.querySelectorAll("h1,h2,h3,[role=heading]")].slice(0, 500);
        const heading = headings.filter(h => visible(h) && h.getBoundingClientRect().top <= innerHeight * 0.33).pop();
        if (heading && scrollY > 0) add(heading.innerText, 512);
        if (start < 0) {
            add(text, 2000000);
        } else {
            add(text.slice(0, start), 2000000);
            add(text.slice(start + article.length), 2000000);
        }
        for (const frame of [...body.querySelectorAll("iframe")].slice(0, 12)) {
            if (visible(frame)) add(frame.contentDocument?.body?.innerText, 64000);
        }
        for (const img of [...body.querySelectorAll("img[alt]")].slice(0, 120)) {
            if (visible(img) && img.alt.length > 8 && !text.includes(img.alt)) add(img.alt, 512);
        }
        return chunks.join("\n\n").slice(0, 2000000);
    })()
    """#

    @objc private func askClicked(_ sender: NSButton) { submit() }

    private func submit() {
        adoptCachedResult(current())
        guard let request, current() == request, work == nil else { return }
        if let failure = PageAnswer.availabilityFailure(for: SystemLanguageModel.default.availability) {
            display(.problem(failure.localizedDescription))
            return
        }
        ask.isEnabled = false
        display(.working)
        work = Task { [weak self] in
            defer {
                if !Task.isCancelled { self?.work = nil; self?.ask.isEnabled = true }
            }
            guard !Task.isCancelled, self?.current() == request else { return }
            let text: String? = await withCheckedContinuation { continuation in
                RTEvaluateFindPage(request.container, Self.pageText) {
                    continuation.resume(returning: $0 as? String)
                }
            }
            guard !Task.isCancelled, self?.current() == request else { return }
            guard let text, !text.isEmpty else { self?.display(.problem("Couldn’t read this page.")); return }
            do {
                let result = try await PageAnswer.answer(question: request.query, text: text)
                guard !Task.isCancelled, self?.current() == request else { return }
                self?.display(Self.content(answer: result.answer, source: result.source))
            } catch {
                guard !Task.isCancelled, self?.current() == request else { return }
                self?.display(.problem((error as? LocalizedError)?.errorDescription ?? "Couldn’t answer this question. Try rephrasing it."))
            }
        }
    }

    private func showSource() {
        guard let request, current() == request, let source,
              let data = try? JSONEncoder().encode([request.url.absoluteString, source]),
              let args = String(data: data, encoding: .utf8) else { return }
        let script = #"""
        (([url, text]) => {
            if (location.href !== url) return false;
            // Chromium cannot search across block boundaries. Prefer the
            // whole citation, then try its longest line against the same page.
            const frames = [...document.querySelectorAll("iframe")].slice(0, 12)
                .filter(frame => frame.contentDocument && frame.getClientRects().length);
            const line = text.split(/[\r\n\t]+/).map(s => s.trim()).sort((a,b) => b.length - a.length)[0];
            // Finding jumps there. Go back, and scroll there instead.
            const before = scrollY;
            const glide = () => {
                const range = getSelection().rangeCount ? getSelection().getRangeAt(0).getBoundingClientRect() : null;
                if (!range || matchMedia("(prefers-reduced-motion: reduce)").matches || Math.abs(scrollY - before) < 1) return true;
                const place = scrollY + range.top - (innerHeight - range.height) / 2;
                scrollTo({top: before, behavior: "instant"});
                scrollTo({top: place, behavior: "smooth"});
                return true;
            };
            for (const quote of new Set([text, line])) {
                if (!quote) continue;
                if (window.find(quote, false, false, true)) return glide();
                for (const frame of frames) {
                    if (frame.contentWindow.find(quote, false, false, true)) return true;
                }
            }
            const img = [...document.images].find(el => el.alt.includes(text) && el.getClientRects().length);
            if (!img) return false;
            img.scrollIntoView({block: "center", behavior: matchMedia("(prefers-reduced-motion: reduce)").matches ? "instant" : "smooth"});
            return true;
        })(\#(args))
        """#
        RTEvaluateFindPage(request.container, script) { [weak self] found in
            guard let self, self.current() == request, self.source == source else { return }
            if found as? Bool != true { withAnimation(Motion.animation) { self.card.state.isMissing = true } }
        }
    }
}
