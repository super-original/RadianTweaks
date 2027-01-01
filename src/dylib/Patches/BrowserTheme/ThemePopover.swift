import SwiftUI

// One glass surface across the body and arrow, like the Downloads panel.
private struct ThemeOutline: Shape {
    let tip: CGFloat

    func path(in rect: CGRect) -> Path {
        let x = rect.minX + 11, y = rect.minY + tip
        let right = rect.maxX, bottom = rect.maxY, top = rect.minY
        var p = Path()
        p.move(to: CGPoint(x: x, y: y - 16))
        func corner(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) {
            p.addArc(tangent1End: CGPoint(x: a, y: b), tangent2End: CGPoint(x: c, y: d), radius: 20)
        }
        corner(x, top, right, top)
        corner(right, top, right, bottom)
        corner(right, bottom, x, bottom)
        corner(x, bottom, x, top)
        p.addLine(to: CGPoint(x: x, y: y + 16))
        p.addCurve(to: CGPoint(x: x - 10, y: y + 2), control1: CGPoint(x: x, y: y + 11), control2: CGPoint(x: x - 7, y: y + 6))
        p.addQuadCurve(to: CGPoint(x: x - 10, y: y - 2), control: CGPoint(x: x - 12, y: y))
        p.addCurve(to: CGPoint(x: x, y: y - 16), control1: CGPoint(x: x - 7, y: y - 6), control2: CGPoint(x: x, y: y - 11))
        p.closeSubpath()
        return p
    }
}

final class ThemePopover: NSPanel {
    // Swift stores this callback with a direct Bool argument. Keep its concrete
    // calling convention when reading the field through a generic pointer.
    private struct OverlayHandler { let run: (Bool) -> Void }
    private var releaseSidebar: (() -> Void)?
    private var monitor: Any?
    private var dismissing = false
    private var hitPath = Path()
    private var pivot = CGPoint.zero

    private func hold(_ sidebar: NSView) {
        guard let state = child(sidebar, "state") as AnyObject?,
              child(state, "overlayChanged") is (Bool) -> Void,
              let field = class_getInstanceVariable(object_getClass(state), "overlayChanged"),
              let holds = child(sidebar, "holdsPeek") as? (list: Bool, omnibox: Bool, footer: Bool) else { return }
        let slot = Unmanaged.passUnretained(state).toOpaque().advanced(by: ivar_getOffset(field))
            .assumingMemoryBound(to: OverlayHandler.self)
        let original = slot.pointee
        // Radian combines list, omnibox and Downloads holds here. Preserve the
        // latest combined value while the context menu finishes dismissing.
        var nativeHold = holds.list || holds.omnibox || holds.footer
        slot.pointee = OverlayHandler { nativeHold = $0 }
        releaseSidebar = { [state] in
            withExtendedLifetime(state) {
                slot.pointee = original
                original.run(nativeHold)
            }
        }
        original.run(true)
    }

    private func stopTracking() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        NotificationCenter.default.removeObserver(self, name: NSApplication.didResignActiveNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: parent)
        let release = releaseSidebar
        releaseSidebar = nil
        release?()
    }

    @objc private func dismiss(_ notification: Notification) { close() }

    // Match Downloads' transform and opacity springs around the arrow tip.
    private func animate(opening: Bool) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let layer = contentView?.subviews.first?.layer else {
            if !opening { orderOut(nil) }
            return
        }
        let offset = CGPoint(x: pivot.x - layer.bounds.width * layer.anchorPoint.x,
                             y: pivot.y - layer.bounds.height * layer.anchorPoint.y)
        var small = CATransform3DMakeScale(0.05, 0.05, 1)
        small.m41 = offset.x * 0.95
        small.m42 = offset.y * 0.95
        let current = layer.presentation() ?? layer
        func spring(_ key: String, _ from: Any, _ to: Any) -> CASpringAnimation {
            let animation = CASpringAnimation(keyPath: key)
            animation.mass = 1
            animation.stiffness = 400
            animation.damping = 32
            animation.fromValue = from
            animation.toValue = to
            animation.duration = animation.settlingDuration
            return animation
        }
        let scale = spring("transform", NSValue(caTransform3D: opening ? small : current.transform),
                           NSValue(caTransform3D: opening ? CATransform3DIdentity : small))
        let fade = spring("opacity", opening ? 0 : current.opacity, opening ? 1 : 0)
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = scale.duration
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if !opening {
            layer.opacity = 0
            CATransaction.setCompletionBlock { [self] in orderOut(nil) }
        }
        layer.add(group, forKey: "radian.popover")
        CATransaction.commit()
    }

    override func close() {
        guard !dismissing else { return }
        dismissing = true
        ignoresMouseEvents = true
        stopTracking()
        animate(opening: false)
    }

    override var canBecomeKey: Bool { !dismissing }
    override func cancelOperation(_ sender: Any?) { close() }
    override func resignKey() {
        super.resignKey()
        if isVisible { close() }
    }

    func present(_ editor: ThemeEditor, from anchor: NSView, point: NSPoint, sidebar: NSView?) {
        guard let parent = anchor.window, let screen = parent.screen else { return }
        if let sidebar { hold(sidebar) }
        let tip = parent.convertPoint(toScreen: anchor.convert(point, to: nil))
        let visible = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let host = NSHostingView(rootView: editor)
        let size = host.fittingSize
        let width = size.width + 11
        let left = min(tip.x, visible.maxX - width)
        let base = max(visible.minY, min(tip.y - size.height/2, visible.maxY - size.height))
        let outline = ThemeOutline(tip: max(40, min(size.height - 40, base + size.height - tip.y)))
        let glass = NSHostingView(rootView: outline.fill(Color(nsColor: .windowBackgroundColor).opacity(0.01))
            .glassEffect(.regular, in: outline)
            // The editor covers the page, so temper bright content while retaining
            // the moving backdrop and the glass highlight around the arrow.
            .overlay(outline.fill(Color(nsColor: .windowBackgroundColor).opacity(0.15)))
            .overlay(outline.stroke(.white.opacity(0.24), lineWidth: 0.5)))
        // Keep the glass away from the window boundary. AppKit's window
        // shadow otherwise outlines the rectangular backing on light pages.
        let margin: CGFloat = 28
        let surface = NSRect(x: margin, y: margin, width: width, height: size.height)
        let body = NSView(frame: surface.insetBy(dx: -margin, dy: -margin))
        body.wantsLayer = true
        let shadow = CALayer()
        shadow.frame = surface
        shadow.shadowPath = outline.path(in: shadow.bounds).cgPath
        shadow.shadowRadius = 10
        shadow.shadowOpacity = 0.24
        shadow.shadowOffset = CGSize(width: 0, height: -2)
        body.layer?.addSublayer(shadow)
        glass.frame = surface
        body.addSubview(glass)
        host.frame = NSRect(origin: NSPoint(x: margin + 11, y: margin), size: size)
        body.addSubview(host)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
        let container = NSView(frame: body.bounds)
        container.wantsLayer = true
        container.addSubview(body)
        contentView = container
        pivot = CGPoint(x: margin, y: margin + size.height - outline.tip)
        hitPath = ThemeOutline(tip: size.height - outline.tip).path(in: surface)
        setFrame(NSRect(x: left, y: base, width: width, height: size.height).insetBy(dx: -margin, dy: -margin), display: false)
        parent.addChildWindow(self, ordered: .above)
        makeKeyAndOrderFront(nil)
        animate(opening: true)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(dismiss(_:)), name: NSApplication.didResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(dismiss(_:)), name: NSWindow.willCloseNotification, object: parent)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self else { return event }
            if event.window !== self || !self.hitPath.contains(event.locationInWindow) {
                self.close()
            }
            return event
        }
    }

    override func orderOut(_ sender: Any?) {
        dismissing = true
        stopTracking()
        parent?.removeChildWindow(self)
        super.orderOut(sender)
    }
}
