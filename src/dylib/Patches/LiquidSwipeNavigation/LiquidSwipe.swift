import AppKit
import SwiftUI

/// Follow Radian's selection instead of guessing the threshold from distance or
/// velocity. Only check for the presence of an entry, never read its contents.
private struct Swipe: Equatable {
    let touchesActive: Bool
    let forward: Bool
    let progress: CGFloat
    let selected: Bool
    let completing: Bool

    init?(_ notices: NSView) {
        guard let state = Mirror(reflecting: notices).descendant("swipeState", 0) else { return nil }
        let fields = Mirror(reflecting: state)
        guard let direction = fields.descendant("direction"), let progress = fields.descendant("progress") as? Double,
              progress.isFinite, let selected = fields.descendant("selected"),
              Mirror(reflecting: selected).displayStyle == .optional,
              let completing = fields.descendant("isCompleting") as? Bool else { return nil }
        switch String(describing: direction) {
        case "back": forward = false
        case "forward": forward = true
        default: return nil
        }
        touchesActive = fields.descendant("touchesActive") as? Bool ?? true
        self.progress = max(0, progress)
        self.selected = !Mirror(reflecting: selected).children.isEmpty
        self.completing = completing
    }
}

/// The sheet extends past the opening. Its closing edge stays outside
/// the pane so the frame and the neck read as one continuous surface.
private final class Bubble: NSView {
    private struct Sheet: View {
        let outline: Path
        let clear: Bool

        var body: some View {
            Color.clear
                .glassEffect(clear ? .clear : .regular, in: outline)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    let clear = !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    private let host = NSHostingView(rootView: Sheet(outline: Path(), clear: false))
    private let forward: Bool
    private let scale: CGFloat

    init(forward: Bool, scale: CGFloat) {
        self.forward = forward
        self.scale = scale
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        host.sizingOptions = []
        addSubview(host)
    }

    required init?(coder: NSCoder) { nil }

    func update(frame rect: CGRect, drop: Drop) {
        if frame != rect {
            frame = rect
            host.frame = bounds.insetBy(dx: -36, dy: -24)
        }
        let transform = CGAffineTransform(translationX: forward ? bounds.maxX + 36 : 36, y: host.bounds.midY)
            .scaledBy(x: forward ? -scale : scale, y: scale)
        let outline = Path(drop.glass).applying(transform)
        host.rootView = Sheet(outline: outline, clear: clear)
        // Keep the native material in the same transaction as the pane cutout.
        host.layoutSubtreeIfNeeded()
        alphaValue = drop.glassOpacity
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@objc(RTLiquidSwipe) final class LiquidSwipe: NSObject {
    private static var key: UInt8 = 0
    private weak var pane: NSView?
    private weak var border: NSView?
    private weak var indicator: NSView?
    private final class Cover: CALayer {
        var ended: Swipe?
    }
    private let cover = Cover(), backing = CALayer()
    private var watch: Timer?
    private var monitor: Any?
    private var released: CFTimeInterval?
    private var retracting = false
    private weak var material: NSView?
    private weak var frameMaterial: NSView?
    private var tints: [CALayer] = []
    private let edge = CAShapeLayer()
    private let transition = CAGradientLayer()
    private let backdrop = CAGradientLayer()
    private let pageMask = CAShapeLayer(), borderMask = CAShapeLayer()
    private let surface = CALayer(), arrow = CAShapeLayer()
    private let bubble: Bubble
    private let scale: CGFloat = 29.0 / 22
    private var link: CADisplayLink?
    private var swipe: Swipe
    private var last: CFTimeInterval = 0
    private var speed: CGFloat = 0
    private var start: CFTimeInterval = 0
    private var split: CGFloat = 0
    private var fromSplit: CGFloat = 0

    private static func current(_ view: NSView) -> LiquidSwipe? {
        objc_getAssociatedObject(view, &key) as? LiquidSwipe
    }

    @objc static func update(_ view: NSView) {
        guard !view.isHidden, view.window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let notices = view.superview, let sample = Swipe(notices) else { return restore(view) }
        // An interrupted gesture can leave Radian's own arrow visible. Keep
        // just its empty mask until Radian hides it or starts a new gesture.
        if let cover = view.layer?.mask as? Cover, let ended = cover.ended {
            guard sample.touchesActive && !sample.completing && sample != ended else { return }
            view.layer?.mask = nil
        }
        if let old = current(view), old.swipe.forward != sample.forward || (old.swipe.completing && !sample.completing) {
            restore(view)
        }
        guard let drop = current(view) ?? LiquidSwipe(view, sample) else { return }
        drop.track(sample)
    }

    @objc static func restore(_ view: NSView) {
        current(view)?.detach()
        if view.layer?.mask is Cover { view.layer?.mask = nil }
    }

    private func detach() {
        guard cover.ended == nil else { return }
        cover.ended = swipe
        watch?.invalidate()
        watch = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        NotificationCenter.default.removeObserver(self)
        link?.invalidate()
        link = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if pane?.layer?.mask === pageMask { pane?.layer?.mask = nil }
        if border?.layer?.mask === borderMask { border?.layer?.mask = nil }
        backing.removeFromSuperlayer()
        for tint in tints { tint.removeFromSuperlayer() }
        surface.removeFromSuperlayer()
        bubble.removeFromSuperview()
        CATransaction.commit()
        if let indicator, Self.current(indicator) === self {
            objc_setAssociatedObject(indicator, &Self.key, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
    }

    @objc private func interrupted(_ notification: Notification) { detach() }

    // setFrame: can stop before setHidden: arrives. Observe finger lift even
    // when the arrow has settled and its display link is no longer running.
    private func observeRelease(in window: NSWindow) {
        for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(interrupted(_:)), name: name, object: window)
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self, weak window] event in
            guard let self, let window, event.window === window || (event.window == nil && window.isKeyWindow) else { return event }
            if !event.phase.intersection([.ended, .cancelled]).isEmpty {
                self.released = CACurrentMediaTime()
            } else if event.phase.contains(.began) {
                self.released = nil
            }
            return event
        }
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.checkRelease()
        }
        watch = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func checkRelease() {
        guard let view = indicator, let notices = view.superview, view.window != nil,
              !view.isHiddenOrHasHiddenAncestor, let live = Swipe(notices) else { return detach() }
        let now = CACurrentMediaTime()
        if live != swipe { Self.update(view); return }
        if retracting || swipe.completing {
            if now - start > 0.32 { detach() }
            return
        }
        guard let released, now - released >= 0.10 else { return }
        // Give Radian first chance to finish or continue with momentum.
        // This changes the presentation only. Never issue a history command.
        retracting = true
        start = now
        fromSplit = split
        draw(now)
    }

    private init?(_ view: NSView, _ sample: Swipe) {
        guard !sample.completing, let paneClass = RTClass(RTRadianPane), let borderClass = RTClass(RTRadianPaneBorder),
              let pane = sequence(first: view, next: { $0.superview }).first(where: { $0.isKind(of: paneClass) }),
              let root = pane.superview, let host = root.layer, let page = pane.layer, page.mask == nil,
              let native = view.layer, native.mask == nil, let notices = view.superview,
              abs(notices.bounds.width - pane.bounds.width) < 1 else { return nil }
        let border = root.subviews.first { $0.isKind(of: borderClass) && $0.frame == pane.frame && !$0.isHidden }
        guard border?.layer?.mask == nil else { return nil }
        self.pane = pane
        self.border = border
        indicator = view
        swipe = sample
        let dark = root.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        bubble = Bubble(forward: sample.forward, scale: scale)
        super.init()

        // Radian cuts the page out of its backdrop too. Extend just this patch of
        // material under the opening without replacing the browser's own mask.
        if let frameClass = RTClass(RTRadianFrame), let materialClass = RTClass(RTRadianMaterial),
           let frame = root.subviews.first(where: { $0.isKind(of: frameClass) }),
           let material = frame.subviews.flatMap(\.subviews).first(where: { $0.isKind(of: materialClass) && !$0.isHidden }) {
            self.frameMaterial = frame
            if let mask = material.layer?.mask as? CAShapeLayer {
                guard mask.fillRule == .evenOdd, mask.frame == material.bounds else { return nil }
                self.material = material
                backing.backgroundColor = NSColor.black.cgColor
                mask.addSublayer(backing)
            } else if material.layer?.mask != nil {
                return nil
            }

            // Radian cuts the pane out of the space's colour layers too.
            // Extend each fill under the opening within its own blending group.
            for section in frame.subviews {
                for case let wash as CAShapeLayer in section.layer?.sublayers ?? [] {
                    guard wash.fillRule == .evenOdd, wash.frame == section.bounds,
                          let color = wash.fillColor, let path = wash.path else { continue }
                    let x = sample.forward ? pane.bounds.maxX : pane.bounds.minX
                    func painted(_ offset: CGFloat) -> Bool {
                        let point = CGPoint(x: x + (sample.forward ? -offset : offset), y: pane.bounds.midY)
                        return path.contains(wash.convert(point, from: page), using: .evenOdd)
                    }
                    guard painted(-2), !painted(2) else { continue }
                    let tint = CALayer()
                    tint.backgroundColor = color
                    wash.addSublayer(tint)
                    tints.append(tint)
                }
            }
        }

        // Keep the page opening and the border independent. The native hairline
        // sits just outside the pane, so cutting both to its bounds would erase it.
        for mask in [pageMask, borderMask] {
            mask.fillRule = .evenOdd
            mask.contentsScale = view.window?.backingScaleFactor ?? 2
        }
        page.mask = pageMask
        border?.layer?.mask = borderMask
        native.mask = cover
        surface.anchorPoint = .zero
        surface.bounds = CGRect(x: 0, y: -60, width: 108, height: 120)
        surface.masksToBounds = true
        arrow.contentsScale = view.window?.backingScaleFactor ?? 2
        arrow.fillColor = nil
        arrow.lineJoin = .round
        arrow.lineCap = .round
        // A light web page can sit beneath a dark window (and vice versa).
        // Give the chevron a narrow contrasting edge without tinting the glass.
        let contrast: NSColor = dark ? .black : .white
        arrow.lineWidth = 3.45
        arrow.strokeColor = contrast.withAlphaComponent(0.42).cgColor
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 3.5, y: -7))
        path.addLine(to: CGPoint(x: -3.5, y: 0))
        path.addLine(to: CGPoint(x: 3.5, y: 7))
        arrow.path = path
        arrow.shadowColor = contrast.cgColor
        arrow.shadowOpacity = 0.6
        arrow.shadowOffset = CGSize(width: 0, height: 0.5)
        arrow.shadowRadius = 1.5
        let ink = CAShapeLayer()
        ink.contentsScale = arrow.contentsScale
        ink.lineJoin = .round
        ink.lineCap = .round
        ink.lineWidth = 2.55
        ink.path = path
        ink.fillColor = nil
        ink.strokeColor = dark ? NSColor.white.cgColor : NSColor.black.cgColor
        arrow.addSublayer(ink)
        // Crossfade at the join only. Keep some of the actual space behind
        // the page all the way through separation, even under the far rim.
        // Regular glass diffuses more of the background than clear glass.
        for fade in [transition, backdrop] {
            fade.colors = [0, 0.035, 0.5, 0.965, 1].map { NSColor.black.withAlphaComponent($0).cgColor }
            fade.locations = [0, 0.15, 0.5, 0.85, 1]
        }
        backdrop.startPoint = CGPoint(x: sample.forward ? 1 : 0, y: 0.5)
        bubble.layer?.mask = transition
        pageMask.addSublayer(backdrop)
        bubble.alphaValue = 0
        root.addSubview(bubble, positioned: .above, relativeTo: pane)
        // AppKit can reorder the backing layers when the sidebar changes.
        bubble.layer?.zPosition = 1

        // Continue the pane's own stroke around the moving contour.
        let paint = border?.layer?.sublayers?.compactMap { $0 as? CAGradientLayer }.first
        edge.strokeColor = (paint?.colors as? [CGColor])?.first ?? (dark ? NSColor.white : NSColor.black).withAlphaComponent(0.1).cgColor
        edge.lineWidth = ((paint?.mask as? CAShapeLayer)?.lineWidth ?? 0.5) / scale
        edge.fillColor = nil
        edge.contentsScale = (view.window?.backingScaleFactor ?? 2) * scale
        edge.lineCap = .round
        surface.addSublayer(edge)
        surface.addSublayer(arrow)
        surface.zPosition = 2
        host.addSublayer(surface)
        objc_setAssociatedObject(view, &Self.key, self, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        if let window = view.window { observeRelease(in: window) }
    }

    private func track(_ next: Swipe) {
        let now = CACurrentMediaTime()
        if retracting {
            guard next != swipe else { return }
            retracting = false
            released = nil
            start = now
            fromSplit = split
        }
        if next.touchesActive && !swipe.touchesActive {
            released = nil
        } else if (!next.touchesActive && released == nil) || (released != nil && next.progress != swipe.progress) {
            released = now
        }
        if now - last > 0.09 {
            speed = 0
        } else if !next.completing, now > last {
            let velocity = abs(next.progress - swipe.progress) / (now - last)
            speed = 0.65 * speed + 0.35 * min(1, velocity / 9)
        }
        last = now
        if next.selected != swipe.selected || next.completing != swipe.completing || (next.selected && start == 0) {
            start = now
            fromSplit = split
        }
        swipe = next
        draw(now)
    }

    @objc private func tick(_ sender: CADisplayLink) { draw(CACurrentMediaTime()) }

    private func draw(_ now: CFTimeInterval) {
        guard let view = indicator, let pane, let page = pane.layer, let root = pane.superview,
              page.mask === pageMask, view.layer?.mask === cover, view.window != nil,
              surface.superlayer === root.layer, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            if let indicator { Self.restore(indicator) } else { detach() }
            return
        }
        let elapsed = now - start
        var progress = swipe.progress
        var exit: CGFloat = 0
        var moving = false
        if swipe.completing || retracting {
            let duration = retracting ? 0.16 : 0.22 - speed * 0.055
            let t = min(1, elapsed / duration)
            if t >= 1 { return detach() }
            moving = true
            if swipe.selected {
                split = 1 - (1 - fromSplit) * pow(max(0, 1 - 4 * t), 2)
                exit = t * t * (3 - 2 * t)
            } else {
                split = fromSplit * max(0, 1 - 5 * t)
                progress = min(1.25, progress) * (1 - t * t * (3 - 2 * t))
            }
        } else if swipe.selected {
            let t = min(1, elapsed / 0.25)
            split = 1 - (1 - fromSplit) * exp(-6 * t) * cos(9 * t)
            moving = t < 1
            if !moving { split = 1 }
        } else {
            let remaining = max(0, 1 - elapsed / 0.06)
            split = fromSplit * remaining * remaining * (3 - 2 * remaining)
            moving = split > 0
        }

        // Don't leave an island behind on a fast reversal across the threshold.
        if split > 0 && progress < 1 {
            split *= max(0, 1 - (1 - progress) * 6)
        }
        render(Drop(progress: progress, separation: split, exit: exit), in: pane, view: view, root: root)
        if moving && link == nil {
            link = view.displayLink(target: self, selector: #selector(tick(_:)))
            link?.add(to: .main, forMode: .common)
        } else if !moving {
            link?.invalidate()
            link = nil
        }
    }

    private func render(_ drop: Drop, in pane: NSView, view: NSView, root: NSView) {
        let y = pane.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), from: view).y
        let x = swipe.forward ? pane.bounds.width : 0
        let sign: CGFloat = swipe.forward ? -1 : 1
        let transform = CGAffineTransform(translationX: x, y: y).scaledBy(x: sign * scale, y: scale)
        let mask = CGMutablePath()
        mask.addRect(pane.bounds)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let strip = surface.bounds.applying(transform)
        // Without bezels Radian may end its material just inside the sidebar.
        // Never open a hole beyond that material or show its rectangular end.
        let coverage = frameMaterial.map { $0.convert(strip, from: pane).intersection($0.bounds).width } ?? 0
        if coverage > 0 {
            if let material { backing.frame = material.convert(strip, from: pane) }
            mask.addPath(drop.contour, transform: transform)
        }
        let full = coverage >= strip.width - 1
        let span = full ? 0.52 : max(0.01, coverage / strip.width)
        backdrop.endPoint = CGPoint(x: swipe.forward ? 1 - span : span, y: 0.5)
        backdrop.opacity = full ? (bubble.clear ? 0.48 : 0.38) : 1
        for tint in tints {
            if let wash = tint.superlayer { tint.frame = wash.convert(strip, from: pane.layer) }
        }
        pageMask.frame = pane.bounds
        pageMask.path = mask
        // The border is half a point outside the pane. Hide just the segment
        // between the two tangents, then route the stroke through the drop.
        let cutout = CGMutablePath()
        borderMask.frame = pane.bounds.insetBy(dx: -1, dy: -1)
        cutout.addRect(borderMask.bounds)
        if drop.shoulder > 0, let edge = border?.layer?.convert(CGPoint(x: x, y: y), from: pane.layer) {  // it counts from the bottom
            let h = scale * drop.shoulder
            cutout.addRect(CGRect(x: edge.x, y: edge.y + 1 - h, width: 2, height: 2 * h))
        }
        borderMask.path = cutout
        edge.path = drop.contour
        surface.position = root.convert(CGPoint(x: x, y: y + surface.bounds.minY * scale), from: pane)
        surface.setAffineTransform(CGAffineTransform(scaleX: sign * scale, y: scale))
        backdrop.frame = strip
        transition.frame = CGRect(origin: .zero, size: strip.size)
        let start = drop.glassInset / surface.bounds.width
        let end = start + 20 / surface.bounds.width
        transition.startPoint = CGPoint(x: swipe.forward ? 1 - start : start, y: 0.5)
        transition.endPoint = CGPoint(x: swipe.forward ? 1 - end : end, y: 0.5)
        bubble.update(frame: root.convert(strip, from: pane), drop: drop)
        arrow.position = CGPoint(x: drop.center - 1, y: 0)
        arrow.opacity = Float(drop.ink * (0.7 + 0.3 * min(1, split)))
        let iconScale = drop.radius / 22 * (0.82 + 0.18 * drop.ink)
        arrow.setAffineTransform(CGAffineTransform(scaleX: iconScale, y: iconScale))
        CATransaction.commit()
    }

    @objc static func verify(_ view: NSView, enabled: Bool) -> Bool {
        guard let notices = view.superview,
              Mirror(reflecting: notices).children.contains(where: { $0.label == "swipeState" }) else { return false }
        guard let drop = current(view) else { return true }
        return enabled && !view.isHidden && view.layer?.mask === drop.cover && drop.pane?.layer?.mask === drop.pageMask
    }
}
