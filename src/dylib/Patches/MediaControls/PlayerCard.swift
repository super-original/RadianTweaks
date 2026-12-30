// The player's place in a sidebar: above the buttons at the bottom, with the tabs making room for it.
import AppKit
import SwiftUI

@Observable final class PlayerState {
    var isOpen = false
    var isDragging = false
    var width: CGFloat = 0
}

@objc(RTPlayerCard) final class PlayerCard: NSView {
    static let small: CGFloat = 48, gap: CGFloat = 8
    private static let margin: CGFloat = 8  // to the sides
    private static let above: CGFloat = 16  // room to move in

    private weak var spaces: NSView?
    private let state = PlayerState()
    private let host: Host
    private var full = NSRect.zero  // where Radian puts the tabs

    // MARK: In the sidebar

    private static var key = 0
    static func card(in column: NSView) -> PlayerCard? { objc_getAssociatedObject(column, &key) as? PlayerCard }

    static func add(to column: NSView) -> PlayerCard? {
        guard let spaces = RTObject(column, "list") as? NSView, spaces.superview === column else { return nil }
        let card = PlayerCard(spaces)
        objc_setAssociatedObject(column, &key, card, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        column.addSubview(card, positioned: .above, relativeTo: spaces)  // below the address bar's suggestions
        card.place(in: column)
        return card
    }

    @objc(layOutIn:) static func layOut(in column: NSView) { card(in: column)?.place(in: column) }

    @objc(hitTest:in:) static func hitTest(_ point: NSPoint, in column: NSView) -> NSView? { card(in: column)?.hitTest(point) }

    /// Called with where Radian puts the tabs.
    @objc(frameOf:from:) static func frame(of spaces: NSView, from frame: NSRect) -> NSRect {
        guard let card = spaces.superview.flatMap(card) else { return frame }
        card.full = frame
        return card.fitted
    }

    private func place(in column: NSView) {
        guard let footer = RTObject(column, "footer") as? NSView else { return }
        let height = PlayerView.tallest + Self.above
        // The buttons are only there in Compact. Swipe Between Spaces has its dots in the same place.
        let hasButtons = spaces.flatMap { RTObject($0, "state") }.map { RTBool($0, "_compact") } ?? true
        let bottom = hasButtons || column.subviews.contains { $0 is RTSpaceDots } ? footer.frame.minY : column.bounds.maxY - Self.margin
        let frame = NSRect(x: 0, y: bottom - height, width: column.bounds.width, height: height)
        if self.frame != frame { self.frame = frame }
        let below = column.bounds.maxY - bottom
        if let old = self.below, old != below { slide(from: below - old) }
        self.below = below
        let width = max(0, frame.width - 2 * Self.margin)
        if state.width != width { state.width = width }
    }

    private var below: CGFloat?  // the room under it

    /// Compact's buttons come and go below it.
    private func slide(from distance: CGFloat) {
        guard let layer, isShown, window?.isVisible == true, !Motion.isReduced else { return }
        // It can still be on its way from the last time.
        let now = layer.animation(forKey: "RTSlide") == nil ? 0 : layer.presentation()?.value(forKeyPath: "transform.translation.y") as? CGFloat ?? 0
        let animation = CASpringAnimation(perceptualDuration: Motion.spring.response, bounce: 0.1)
        animation.keyPath = "transform.translation.y"
        animation.isAdditive = true
        animation.fromValue = distance + now
        animation.toValue = 0
        animation.duration = animation.settlingDuration
        // On the way down, Radian takes a moment to put its buttons away.
        if distance < 0 { animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + 0.24 }
        animation.fillMode = .backwards
        layer.add(animation, forKey: "RTSlide")
    }

    private init(_ spaces: NSView) {
        self.spaces = spaces
        full = spaces.frame
        host = Host(rootView: PlayerView(song: Player.song, state: state))
        super.init(frame: .zero)
        wantsLayer = true
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        addSubview(host)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    // MARK: Showing

    var isShown = false {
        didSet {
            guard isShown != oldValue else { return }
            removal?.cancel()
            if !isShown {
                close()
                let removal = DispatchWorkItem { [weak self] in self?.remove() }
                self.removal = removal
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: removal)
            }
            appear()
            makeRoom()
        }
    }
    private var removal: DispatchWorkItem?

    /// Always happens while Radian changes tabs and is busy with that, so macOS moves it. SwiftUI would skip frames.
    private func appear() {
        guard let layer, window?.isVisible == true else { return alphaValue = isShown ? 1 : 0 }
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        // From the middle of its bottom edge, and 14 lower.
        let center = CGPoint(x: bounds.midX - bounds.width * layer.anchorPoint.x, y: bounds.height * (1 - layer.anchorPoint.y))
        var away = CATransform3DMakeTranslation(center.x, center.y + 14, 0)
        away = CATransform3DTranslate(CATransform3DScale(away, 0.94, 0.94, 1), -center.x, -center.y, 0)
        let isMoving = layer.animation(forKey: "RTFade") != nil, now = layer.presentation()
        func animate(_ path: String, from: Any, to: Any) {
            let animation = CASpringAnimation(perceptualDuration: Motion.spring.response, bounce: 0.1)
            animation.keyPath = path
            animation.fromValue = from
            animation.toValue = to
            animation.duration = animation.settlingDuration
            animation.fillMode = .both
            animation.isRemovedOnCompletion = isShown
            layer.add(animation, forKey: path == "opacity" ? "RTFade" : "RTMove")
        }
        let from: Float = isMoving ? now?.opacity ?? 1 : isShown ? 0 : 1
        let place = isMoving ? now?.transform ?? CATransform3DIdentity : isShown ? away : CATransform3DIdentity
        alphaValue = isShown ? 1 : 0
        animate("opacity", from: from, to: isShown ? 1 : 0)
        if !Motion.isReduced { animate("transform", from: place, to: isShown ? CATransform3DIdentity : away) }
    }

    private func remove() {
        guard let column = superview else { return }
        link?.invalidate()
        room = 0
        spaces?.frame = full
        removeFromSuperview()
        objc_setAssociatedObject(column, &Self.key, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    // MARK: Room

    private var room: CGFloat = 0
    private var fitted: NSRect {
        let room = room.rounded()
        return full.height > 3 * room ? NSRect(x: full.minX, y: full.minY, width: full.width, height: full.height - room) : full
    }
    private var link: CADisplayLink?
    private var start: (time: CFTimeInterval, room: CGFloat, speed: CGFloat) = (0, 0, 0)
    private var target: CGFloat { isShown ? Self.small + Self.gap : 0 }

    private func makeRoom() {
        let speed = link == nil ? 0 : speed(at: CACurrentMediaTime())
        link?.invalidate()
        link = nil
        guard window?.isVisible == true, !Motion.isReduced else { return setRoom(target) }
        start = (CACurrentMediaTime(), room, speed)
        link = displayLink(target: self, selector: #selector(step))
        link?.add(to: .main, forMode: .common)
    }

    private func speed(at time: CFTimeInterval) -> CGFloat { Motion.spring.velocity(fromValue: start.room, toValue: target, initialVelocity: start.speed, time: time - start.time) }

    @objc private func step(_ link: CADisplayLink) {
        let time = link.targetTimestamp - start.time
        if time > Motion.spring.settlingDuration || window == nil {
            link.invalidate()
            self.link = nil
            setRoom(target)
        } else {
            setRoom(max(0, Motion.spring.value(fromValue: start.room, toValue: target, initialVelocity: start.speed, time: max(0, time))))
        }
    }

    /// Someone who scrolled all the way down still sees the last tab.
    private func setRoom(_ room: CGFloat) {
        self.room = room
        guard let spaces, spaces.frame != fitted else { return }
        let ends = RTViews(RTRadianTabList).filter { $0.isDescendant(of: spaces) }.compactMap { RTObject($0, "scrollView") as? NSScrollView }.filter { scroll in
            let shown = scroll.contentView.bounds
            return shown.minY > 0 && shown.maxY >= (scroll.documentView?.frame.maxY ?? .infinity) - 1
        }
        spaces.frame = full
        for scroll in ends {
            scroll.layoutSubtreeIfNeeded()
            guard let end = scroll.documentView?.frame.maxY else { continue }
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, end - scroll.contentView.bounds.height)))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    // MARK: Pointer

    /// The card itself. The rest of this view is only there for when it opens.
    private var area: NSRect {
        let height = state.isOpen ? PlayerView.height(of: Player.song) : Self.small
        return NSRect(x: Self.margin, y: bounds.height - height, width: state.width, height: height)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let inside = isShown && area.contains(superview.map { convert(point, from: $0) } ?? point)
        return inside ? super.hitTest(point) ?? host : nil
    }

    override func mouseEntered(with event: NSEvent) { point(at: event) }
    override func mouseMoved(with event: NSEvent) { point(at: event) }
    override func mouseExited(with event: NSEvent) { setPointed(false) }
    private func point(at event: NSEvent) { setPointed(isShown && area.contains(convert(event.locationInWindow, from: nil))) }

    /// Up is louder, whichever way things scroll on this Mac. What rolls on after letting go doesn't count.
    override func scrollWheel(with event: NSEvent) {
        guard isShown, event.momentumPhase.isEmpty, event.scrollingDeltaY != 0, abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) else { return }
        let up = event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
        Player.turnVolume(by: event.hasPreciseScrollingDeltas ? up / 250 : up < 0 ? -0.05 : 0.05)
    }

    private var isPointed = false
    private var opening: DispatchWorkItem?

    /// Opens right away. It waits a moment before it closes, for a pointer that slips off the edge.
    private func setPointed(_ pointed: Bool) {
        guard pointed != isPointed else { return }
        isPointed = pointed
        if pointed { change() } else { changeSoon(after: 0.12) }
    }

    private func change() {
        opening?.cancel()
        // Dragging the position can go outside the card.
        if state.isDragging { return changeSoon(after: 0.2) }
        withAnimation(Motion.animation) { state.isOpen = isPointed }
    }

    private func changeSoon(after delay: Double) {
        opening?.cancel()
        let change = DispatchWorkItem { [weak self] in self?.change() }
        opening = change
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: change)
    }

    private func close() {
        opening?.cancel()
        isPointed = false
        Player.pointAtVolume(false)
        withAnimation(Motion.animation) { state.isOpen = false }
    }
}

private final class Host: NSHostingView<PlayerView> {
    override var acceptsFirstResponder: Bool { false }  // typing stays in the page
    override var mouseDownCanMoveWindow: Bool { false }
    override func scrollWheel(with event: NSEvent) { superview?.scrollWheel(with: event) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
