import AppKit

/// Use the gap between Radian's navigation and site controls. Leave the
/// editor, suggestions, loading indicators and the two button groups intact.
final class DevToolbar {
    weak var shell: NSView?
    weak var press: NSView?
    private weak var field: NSView?
    private weak var domain: CATextLayer?
    private weak var hover: CALayer?
    private let domainMask = CALayer(), hoverMask = CALayer()
    private weak var leading: NSView?
    private weak var trailing: NSView?

    init?(_ page: NSView) {
        guard let window = page.window,
              let shell = RTDevToolbars().first(where: { $0.window === window && $0.frame.width > 0 && !$0.isHiddenOrHasHiddenAncestor }),
              let field = RTObject(shell, "omnibox") as? NSView, !field.isHiddenOrHasHiddenAncestor,
              !RTBool(field, "presentsSplits"), RTBool(field,"isMounted"),
              let press = RTObject(field, "press") as? NSView,
              let domain = RTObject(field, "domain") as? CATextLayer, domain.mask == nil,
              let hover = RTObject(field, "domainHover") as? CALayer, hover.mask == nil,
              let leading = RTObject(shell, "leading") as? NSView,
              let trailing = RTObject(shell, "trailingGroup") as? NSView else { return nil }
        self.shell = shell
        self.field = field
        self.press = press
        self.domain = domain
        self.hover = hover
        self.leading = leading
        self.trailing = trailing
        guard slot != nil else { return nil }
    }

    var slot: CGRect? {
        guard let shell, let parent = shell.superview, !shell.isHiddenOrHasHiddenAncestor,
              let field, !field.isHiddenOrHasHiddenAncestor, let leading, let trailing,
              let right = trailing.subviews.filter({ !$0.isHidden && $0.frame.width > 0 }).map({ $0.frame.minX }).min()
        else { return nil }
        let start = leading.convert(leading.bounds, to: parent).maxX + 4
        let end = trailing.convert(CGPoint(x: right, y: 0), to: parent).x - 4
        guard end-start >= 160 else { return nil }
        return CGRect(x: start, y: shell.frame.minY, width: end-start, height: 36)
    }

    var editing: Bool {
        guard let field, let press else { return true }
        return RTBool(field, "isOpen") || RTBool(field, "isCollapsing") || press.frame.isEmpty
    }

    // The press view can return before the editor has faded away.
    var returning: Bool {
        guard let field, !editing, let plane = RTObject(field,"domainPlane") as? CALayer else { return false }
        return plane.opacity < 0.999 && (RTObject(field,"material") as? NSView)?.isHidden == false
    }

    func replaceLabel(_ flag: Bool) {
        for (layer, mask) in [(domain as CALayer?, domainMask), (hover, hoverMask)] {
            guard let layer else { continue }
            if flag && layer.mask == nil { layer.mask = mask }
            if !flag && layer.mask === mask { layer.mask = nil }
        }
    }
    deinit { replaceLabel(false) }
}

/// Compact has a dormant copy of the same toolbar. Give its editor a real
/// presentation only during an explicit URL click. Radian owns the text,
/// suggestions, focus and expansion. New Tab uses a different view entirely.
@objc(RTDevCompactURL) final class DevCompactURL: NSObject {
    private static let active = NSMapTable<NSView,DevCompactURL>.weakToWeakObjects()
    private weak var anchor: NSView?
    private weak var domainPlane: CALayer?
    private weak var clip: NSView?
    private weak var shell: NSView?
    private weak var field: NSView?
    private weak var state: AnyObject?
    private var frames = (CGRect.zero, CGRect.zero)
    private var masks: [(CALayer,CALayer)] = []
    private var timer: Timer?
    private var pending = false
    private var dismissed = false
    private var reopen = false
    private var monitor: Any?
    private var closing: CFTimeInterval?
    private var started: CFTimeInterval = 0

    // Only the geometry fields of the toolbar presentation are used. Verify
    // the field names, types, storage extent and original values before use.
    private struct Geometry {
        var controls, collapse, compact, pinned, width: CGFloat
        var fullscreen: Bool
        var bar: CGRect
        var mini: CGFloat
        init?(_ shell:NSView) {
            guard let value = Mirror(reflecting:shell).descendant("presentation") else { return nil }
            let fields = Array(Mirror(reflecting:value).children.prefix(8))
            guard fields.compactMap({ $0.label }) == ["controlsProgress","collapse","compact","pinned","windowWidth","fullscreen","bar","mini"],
                  let controls = fields[0].value as? CGFloat, let collapse = fields[1].value as? CGFloat,
                  let compact = fields[2].value as? CGFloat, let pinned = fields[3].value as? CGFloat,
                  let width = fields[4].value as? CGFloat, let fullscreen = fields[5].value as? Bool,
                  let bar = fields[6].value as? CGRect, let mini = fields[7].value as? CGFloat else { return nil }
            self.controls = controls; self.collapse = collapse; self.compact = compact
            self.pinned = pinned; self.width = width; self.fullscreen = fullscreen
            self.bar = bar; self.mini = mini
        }
        func replace(in shell:NSView, with next:Geometry) -> Bool {
            let cls = type(of:shell)
            guard let property = class_getInstanceVariable(cls,"presentation"),
                  let end = class_getInstanceVariable(cls,"dragArea"),
                  ivar_getOffset(end)-ivar_getOffset(property) >= MemoryLayout<Self>.size,
                  let pin = MemoryLayout<Self>.offset(of:\.pinned),
                  let span = MemoryLayout<Self>.offset(of:\.width),
                  let rect = MemoryLayout<Self>.offset(of:\.bar),
                  let mode = MemoryLayout<Self>.offset(of:\.mini) else { return false }
            let ptr = Unmanaged.passUnretained(shell).toOpaque().advanced(by:ivar_getOffset(property))
            guard ptr.load(fromByteOffset:pin,as:CGFloat.self) == pinned,
                  ptr.load(fromByteOffset:span,as:CGFloat.self) == width,
                  ptr.load(fromByteOffset:rect,as:CGRect.self) == bar,
                  ptr.load(fromByteOffset:mode,as:CGFloat.self) == mini else { return false }
            ptr.storeBytes(of:next.pinned,toByteOffset:pin,as:CGFloat.self)
            ptr.storeBytes(of:next.width,toByteOffset:span,as:CGFloat.self)
            ptr.storeBytes(of:next.bar,toByteOffset:rect,as:CGRect.self)
            ptr.storeBytes(of:next.mini,toByteOffset:mode,as:CGFloat.self)
            return true
        }
    }
    private var prior: Geometry?
    private var applied: CGRect = .null
    private var bounds = CGRect.zero
    private var showing: Bool { prior != nil }

    private static func compact(_ root:NSView) -> Bool {
        Mirror(reflecting:root).descendant("settings","compact") as? Bool == true
    }
    func open(_ url:NSView, page:NSView?) -> Bool {
        if showing {
            if closing != nil || dismissed { reopen = true }
            return true
        }
        guard let window = url.window, window.isKeyWindow,
              let page, RTBool(RTObject(page,"attachedSession"),"isTabActive"),
              let shell = RTDevToolbars().first(where:{ $0.window === window && $0.superview?.isHidden == true }),
              let clip = shell.superview, let root = clip.superview,
              Self.compact(root),
              !root.isHiddenOrHasHiddenAncestor, Self.active.object(forKey:clip) == nil,
              let state = RTObject(shell,"toolbarState") as AnyObject?, !RTBool(state,"_isMounted"),
              let field = RTObject(shell,"omnibox") as? NSView, !RTBool(field,"isMounted"),
              RTDevCanRefresh(field), !RTBool(field,"presentsSplits"),
              let press = RTObject(field,"press") as? NSView,
              let action = Mirror(reflecting:press).descendant("action") as? () -> Void,
              let domain = RTObject(field,"domain") as? CATextLayer, domain.mask == nil,
              let hover = RTObject(field,"domainHover") as? CALayer, hover.mask == nil,
              let plane = RTObject(field,"domainPlane") as? CALayer, plane.mask == nil,
              let leading = (RTObject(shell,"leading") as? NSView)?.layer, leading.mask == nil,
              let trailing = (RTObject(shell,"trailingGroup") as? NSView)?.layer, trailing.mask == nil,
              let old = Geometry(shell), root.bounds.width >= 400 else { return false }
        let frame = url.convert(url.bounds,to:root)
        guard frame.width >= 48, frame.height > 0, root.bounds.contains(frame) else { return false }
        var layout = old
        layout.pinned = 1
        layout.mini = 1
        layout.width = root.bounds.width
        let radius = min(frame.midX,root.bounds.maxX-frame.midX)
        layout.bar = CGRect(x:frame.midX-radius,y:0,width:radius*2,height:36)
        guard old.replace(in:shell,with:layout) else { return false }
        anchor = url
        self.state = state
        self.shell = shell
        self.field = field
        self.clip = clip
        prior = old
        applied = layout.bar
        bounds = root.bounds
        frames = (clip.frame,shell.frame)
        Self.active.setObject(self,forKey:clip)
        // The native domain is host-only. Keep it masked through both ends
        // of the animation and give the full address the same visibility.
        domainPlane = plane
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in [leading,trailing,domain,hover,plane] {
            let mask = CALayer()
            layer.mask = mask
            masks.append((layer,mask))
        }
        CATransaction.commit()
        clip.frame = root.bounds
        let y = max(0,frame.midY-18)
        shell.frame = CGRect(x:0,y:y,width:bounds.width,height:bounds.height-y)
        clip.isHidden = false
        mount(true)
        RTDevRefresh(field,false)
        shell.needsLayout = true
        shell.layoutSubtreeIfNeeded()
        field.needsLayout = true
        field.layoutSubtreeIfNeeded()
        url.alphaValue = 0
        started = CACurrentMediaTime()
        dismissed = false
        Self.beginExpansion(field)
        action()
        monitor = NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.leftMouseDown]) { [weak self] event in
            guard let self, let field = self.field, self.showing, event.window === field.window else { return event }
            if event.type == .keyDown {
                if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command && event.charactersIgnoringModifiers == "t" {
                    // Commit the dismissal before handing New Tab to Radian.
                    self.dismiss()
                    let window = field.window
                    DispatchQueue.main.async { [weak window] in
                        guard let window else { return }
                        _ = DevMode.run("File","New Tab",in:window)
                    }
                    return nil
                }
            } else if let anchor = self.anchor, self.closing != nil || self.dismissed,
                      anchor.bounds.contains(anchor.convert(event.locationInWindow,from:nil)) {
                self.reopen = true
                return nil
            } else if let surface = RTObject(field,"material") as? NSView,
                      !surface.bounds.contains(surface.convert(event.locationInWindow,from:nil)) {
                self.dismiss()
            }
            return event
        }
        let check = Timer(timeInterval:1.0/60,repeats:true) { [weak self] _ in self?.check() }
        timer = check
        RunLoop.main.add(check, forMode:.common)
        return true
    }

    // During a quick reopen the dormant toolbar's frame link can still
    // hold the last collapse tick. Its first delta then includes time spent
    // hidden. Start with the same nil clock as the first native expansion.
    // Only touch this editor's clock on the verified executable, after its
    // spring has fully stopped. Radian still owns the spring and frame rate.
    private static func beginExpansion(_ field:NSView) {
        guard RTDevCanRefresh(field), DevMotion.enabled, !RTBool(field,"isOpen"),
              let progress = Mirror(reflecting:field).descendant("progress"),
              (Mirror(reflecting:progress).descendant("value") as? NSNumber)?.doubleValue == 0,
              let link = Mirror(reflecting:field).descendant("link",0),
              String(reflecting:type(of:link)) == "Radian.ShellFrameLink",
              let stamp = Mirror(reflecting:link).descendant("lastTime"),
              type(of:stamp) == Optional<Double>.self, let time = stamp as? Double,
              let cls:AnyClass = object_getClass(link as AnyObject),
              let ivar = class_getInstanceVariable(cls,"lastTime") else { return }
        let offset = ivar_getOffset(ivar)
        guard offset >= 16, offset % MemoryLayout<Double?>.alignment == 0,
              offset + MemoryLayout<Double?>.size <= class_getInstanceSize(cls) else { return }
        withExtendedLifetime(link) {
            let address = Unmanaged.passUnretained(link as AnyObject).toOpaque().advanced(by:offset)
            let clock = address.assumingMemoryBound(to:Double?.self)
            if clock.pointee == time { clock.pointee = nil }
        }
    }

    private func mount(_ flag:Bool) {
        RTSetBool(state,"_isMounted",flag)
        RTSetBool(field,"isMounted",flag)
    }

    @objc static func keepVisible(_ view:NSView) -> Bool {
        guard let editor = active.object(forKey:view) else { return false }
        // Avoid tearing down the native text session during Compact layout.
        // Restore the mounted flags as soon as that layout pass completes.
        editor.mount(false)
        if !editor.pending {
            editor.pending = true
            DispatchQueue.main.async { [weak editor] in
                guard let editor, editor.showing, editor.pending else { return }
                editor.pending = false
                editor.mount(true)
                // A layout pass can finish before the field processes its
                // model change. Let Radian reconcile and animate it now.
                if let field = editor.field { RTDevRefresh(field, true) }
            }
        }
        return true
    }

    private func check() {
        guard let field, let window = field.window, let root = clip?.superview,
              anchor?.window === window,
              Self.compact(root) else { finish();return }
        let editing = (window.firstResponder as? NSView)?.isDescendant(of: field) == true
        if !pending && CACurrentMediaTime() - started > 0.18 {
            if (!editing || root.bounds != bounds) && !dismissed { dismiss() }
            if RTBool(field,"isOpen") { closing = nil; return }
            // The material can still be shrinking after the model closes.
            // Never leave a second surface behind another focused control.
            let now = CACurrentMediaTime()
            if closing == nil { closing = now }
            if let anchor, anchor.alphaValue == 0, let plane = domainPlane, plane.opacity >= 0.999 {
                anchor.alphaValue = 1
                DevMotion.appear(anchor)
            }
            let visible = (RTObject(field,"material") as? NSView)?.isHidden == false
            // Losing focus precedes the last collapse frame, especially on
            // a page click. Unmounting here freezes the native spring halfway
            // open and the next nonanimated refresh jumps to full width.
            if (visible || RTBool(field,"isCollapsing")) && now - (closing ?? now) < 0.42 { return }
            let button = reopen && root.bounds == bounds ? anchor as? NSButton : nil
            finish()
            if let button, window.isKeyWindow, button.window === window {
                button.sendAction(button.action,to:button.target)
            }
        }
    }
    private func dismiss() {
        guard !dismissed, let field, RTBool(field,"isOpen") else { return }
        dismissed = true
        let cancel = Mirror(reflecting:field).descendant("core","coordinator","parent","cancel",0) as? () -> Void
        cancel?()
    }
    func finish() {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        timer?.invalidate()
        timer = nil
        guard let old = prior else { return }
        prior = nil
        reopen = false
        pending = false
        closing = nil
        dismiss()
        if let clip { Self.active.removeObject(forKey:clip) }
        domainPlane = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        anchor?.alphaValue = 1
        if let shell, let clip, let current = Geometry(shell), current.bar == applied {
            if let field, RTBool(field,"isOpen") {
                mount(true)
                RTDevRefresh(field, false)
            }
            clip.isHidden = true
            mount(false)
            _ = current.replace(in:shell,with:old)
            shell.frame = frames.1
            clip.frame = frames.0
            shell.needsLayout = true
        }
        for (layer,mask) in masks where layer.mask === mask { layer.mask = nil }
        masks.removeAll()
        CATransaction.commit()
        clip?.superview?.needsLayout = true
    }
    deinit { finish() }
}
