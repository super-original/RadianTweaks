import SwiftUI

private final class DevButton: NSButton {
    override init(frame: CGRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInActiveApp, .mouseEnteredAndExited], owner: self))
    }
    required init?(coder: NSCoder) { nil }
    private(set) var pressTime:TimeInterval = 0
    override func mouseDown(with event:NSEvent) {
        pressTime = event.timestamp
        if !normal.isEmpty { glyph.alphaValue = 0.65 }
        super.mouseDown(with:event)
        if !normal.isEmpty {
            NSAnimationContext.runAnimationGroup {
                $0.duration = DevMotion.enabled ? 0.11 : 0
                glyph.animator().alphaValue = 1
            }
        }
    }
    private let highlightLayer = CALayer()
    override func layout() {
        super.layout()
        if highlightLayer.superlayer == nil {
            highlightLayer.opacity = 0
            layer?.insertSublayer(highlightLayer, at: 0)
        }
        // Keep the hit target wider than the visible circle. Both the
        // highlight and its icon use the same centre at every backing scale.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        highlightLayer.frame = normal.isEmpty ? bounds : bounds.insetBy(dx:(bounds.width-bounds.height)/2,dy:0)
        highlightLayer.cornerRadius = bounds.height/2
        let correction:CGPoint
        switch current {
        case "xmark","ellipsis": correction = CGPoint(x:-0.5,y:0)
        case "checkmark": correction = CGPoint(x:-0.5,y:-0.5)
        case "link": correction = CGPoint(x:0.5,y:-0.5)
        case "doc.viewfinder": correction = CGPoint(x:0,y:-0.5)
        case "photo": correction = CGPoint(x:0.5,y:0)
        default: correction = .zero
        }
        glyph.frame = bounds.insetBy(dx:4,dy:3).offsetBy(dx:correction.x,dy:isFlipped ? correction.y : -correction.y)
        CATransaction.commit()
    }
    private let glyph = NSImageView()
    private var normal = "", alternate = "", current = ""
    func configure(_ symbol:String) {
        normal = symbol
        alternate = ["chevron.left.forwardslash.chevron.right":"xmark","link":"checkmark"][symbol] ?? symbol
        let optical: [String:CGFloat] = ["chevron.left.forwardslash.chevron.right":12.5,
            "lock":11.5,"lock.open":11.5,"ruler":13.5,"ellipsis":15,"link":13.5,"doc.viewfinder":14.5]
        glyph.symbolConfiguration = .init(pointSize:optical[symbol] ?? 14,weight:.medium)
        glyph.wantsLayer = true
        glyph.imageScaling = .scaleProportionallyDown
        glyph.contentTintColor = .secondaryLabelColor
        addSubview(glyph)
        refresh()
    }
    override func hitTest(_ point:NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }
    func confirm() {
        selectedTool = true
        confirmation?.invalidate()
        confirmation = Timer.scheduledTimer(withTimeInterval:1.2,repeats:false) { [weak self] _ in self?.selectedTool = false }
    }
    private var confirmation:Timer?
    private var inside = false
    var selectedTool = false { didSet { if selectedTool != oldValue { refresh() } } }
    override func mouseEntered(with event: NSEvent) { inside = true; refresh() }
    override func mouseExited(with event: NSEvent) { inside = false; refresh() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refresh() }
    override func viewDidHide() {
        super.viewDidHide()
        if inside { inside = false; refresh() }
    }
    private func refresh() {
        let active = selectedTool || inside
        let alpha: CGFloat = selectedTool ? 0.11 : (inside ? 0.085 : 0)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            highlightLayer.backgroundColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor
        }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && window != nil {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = highlightLayer.presentation()?.opacity ?? 0
            fade.duration = active ? 0.10 : 0.18
            highlightLayer.add(fade, forKey: "hover")
        }
        highlightLayer.opacity = Float(alpha / 0.14)
        CATransaction.commit()
        glyph.contentTintColor = normal == "link" && selectedTool ? .controlAccentColor : (active ? .labelColor : .secondaryLabelColor)
        let symbol = selectedTool ? alternate : normal
        if !normal.isEmpty, current != symbol,
           let image = NSImage(systemSymbolName:symbol,accessibilityDescription:nil) ?? NSImage(systemSymbolName:normal,accessibilityDescription:nil) {
            if DevMotion.enabled, window != nil, !current.isEmpty {
                let swap = CATransition()
                swap.type = .fade
                swap.duration = 0.12
                glyph.layer?.add(swap,forKey:"icon")
            }
            glyph.image = image
            current = symbol
            needsLayout = true
        }
    }
}

/// Match Radian's transient address confirmation without consuming clicks.
private final class DevNotice: NSGlassEffectView {
    private let label = NSTextField(labelWithString:"")
    init(_ text:String) {
        super.init(frame:.zero)
        style = .regular
        cornerRadius = 18
        label.stringValue = text
        label.font = .systemFont(ofSize:13,weight:.medium)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        contentView = NSView()
        contentView?.addSubview(label)
    }
    required init?(coder:NSCoder) { nil }
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
    func position(in viewport:CGRect, compact:Bool) {
        let width = min(max(0,viewport.width-12),ceil(label.intrinsicContentSize.width)+28)
        let x = round(viewport.midX-width/2)
        frame = CGRect(x:x,y:viewport.minY+(compact ? -24 : 12),width:width,height:36)
        label.frame = CGRect(x:8,y:10,width:max(0,width-16),height:17)
    }
    func present() {
        DevMotion.appear(self,lift:3)
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo:[
            .announcement:label.stringValue, .priority:NSAccessibilityPriorityLevel.medium.rawValue])
    }
}

final class DevBar: NSView, NSPopoverDelegate {
    weak var container: NSView?
    let site: DevSite, top: CGFloat
    var original: CGRect?
    private var toolbar: DevToolbar?
    private var returningSince: CFTimeInterval?
    private var awaitingFrame = false
    private let compactURL = DevCompactURL()
    private var pageParent: NSView? { container?.superview?.superview?.superview }
    private var inset: CGFloat = 0
    private let url = DevButton(), code = DevButton(), connection = DevButton()
    private var receipt:DevCaptureResult?
    private func clearReceipt() {
        receipt?.removeFromSuperview()
        receipt=nil
    }
    private var instructions = ""
    private let info = NSTextField(labelWithString: "")
    private var buttons: [DevButton] = []
    private var overlay: DevOverlay?
    private var toast: Timer?
    private var message: Timer?
    private var notice: DevNotice?
    private var portrait: NSPopover?
    private var escapeMonitor: Any?
    private func stopMonitoringEscape() {
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
    }
    private weak var popoverButton:DevButton?
    private var background = DevBackdrop()
    private var portraitMode = false
    private let separator = NSBox()
    private var quickCopy = false
    override var isFlipped: Bool { true }
    required init?(coder: NSCoder) { nil }

    init(_ tab: DevTab) {
        container = tab.container
        top = tab.top
        site = tab.site
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityLabel("Dev Mode")
        NotificationCenter.default.addObserver(self,selector:#selector(reposition(_:)),name:NSWindow.didMoveNotification,object:nil)
        func add(_ button: DevButton, _ name: String, _ icon: String?, _ action: Selector) {
            button.isBordered = false
            button.wantsLayer = true
            button.layer?.cornerRadius = 14
            button.title = ""
            if let icon { button.configure(icon) }
            button.contentTintColor = .secondaryLabelColor
            button.toolTip = name
            button.setAccessibilityLabel(name)
            button.target = self
            button.action = action
            addSubview(button)
        }
        add(code, "Developer Tools", "chevron.left.forwardslash.chevron.right", #selector(codePressed))
        separator.boxType = .separator
        addSubview(separator)
        add(url, "Edit URL", nil, #selector(edit))
        let https = site.address.lowercased().hasPrefix("https:")
        add(connection,https ? "HTTPS connection details" : "HTTP connection details",
            https ? "lock" : "lock.open",#selector(showConnection))
        url.alignment = .center
        url.lineBreakMode = .byTruncatingMiddle
        url.toolTip = site.address
        let title = NSMutableAttributedString(string: site.address, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor])
        let host = site.host + (site.port.map { ":\($0)" } ?? "")
        let domain = (site.address as NSString).range(of: host, options: .caseInsensitive)
        if domain.location != NSNotFound {
            title.addAttributes([.foregroundColor: NSColor.labelColor, .font: NSFont.systemFont(ofSize: 13, weight: .medium)], range: domain)
        }
        url.attributedTitle = title
        url.setAccessibilityValue(site.address)
        info.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        info.textColor = .secondaryLabelColor
        info.toolTip = "Page size in window points"
        addSubview(info)
        let actions: [(String, String, Selector)] = [
            ("Copy URL", "link", #selector(copyURL)),
            ("Capture Element or Area", "camera", #selector(tool(_:))),
            ("Measure", "ruler", #selector(tool(_:))),
            ("Pick Color", "eyedropper", #selector(tool(_:))),
            ("Portrait Capture", "photo", #selector(styleCapture(_:))),
            ("More Dev Tools", "ellipsis", #selector(more(_:))),
            ("Capture Full Page", "doc.viewfinder", #selector(tool(_:)))]
        for (i, action) in actions.enumerated() {
            let button = DevButton()
            add(button, action.0, action.1, action.2)
            button.tag = i == 6 ? 5 : (i >= 4 ? -1 : i)
            buttons.append(button)
        }
    }
    func attach(to page: NSView) {
        DevMotion.appear(self)
        if top >= 36, let host = DevToolbar(page), let clip = host.shell?.superview {
            toolbar = host
            clip.addSubview(self, positioned: .above, relativeTo: host.shell)
            NotificationCenter.default.addObserver(self, selector: #selector(syncToolbar),
                name: NSView.frameDidChangeNotification, object: host.press)
            syncToolbar()
        } else {
            page.superview?.addSubview(self, positioned: .above, relativeTo: page)
        }
    }
    func detach() {
        compactURL.finish()
        NotificationCenter.default.removeObserver(self)
        stopMonitoringEscape()
        portrait?.close()
        toolbar?.replaceLabel(false)
        toolbar = nil
        removeFromSuperview()
    }
    @objc private func syncToolbar() {
        guard let toolbar else { return }
        let slot = toolbar.slot
        if let slot, frame != slot { frame = slot }
        let waiting = toolbar.returning && slot != nil
        if !waiting { returningSince = nil }
        if waiting && returningSince == nil { returningSince = CACurrentMediaTime() }
        let settling = returningSince.map { CACurrentMediaTime() - $0 < 0.45 } ?? false
        if settling && !awaitingFrame {
            awaitingFrame = true
            DispatchQueue.main.asyncAfter(deadline:.now()+1.0/60) { [weak self] in
                self?.awaitingFrame = false
                if self?.returningSince != nil { self?.syncToolbar() }
            }
        }
        let hide = toolbar.editing || settling || slot == nil
        toolbar.replaceLabel(slot != nil)
        if isHidden != hide { isHidden = hide }
        if hide && overlay != nil { stop() }
    }
    var mounted: Bool {
        guard let toolbar else { return superview === pageParent }
        syncToolbar()
        return toolbar.shell?.superview === superview && toolbar.slot != nil
    }
    func adjust(_ rect: CGRect) -> CGRect {
        original = rect
        inset = toolbar == nil && rect.height > top + 96 && rect.width >= 180 ? 36 : 0
        if toolbar == nil {
            frame = CGRect(x: rect.minX, y: rect.minY + top, width: rect.width, height: inset)
            isHidden = inset == 0
        } else {
            syncToolbar()
        }
        if let overlay, overlay.frame.size != viewport.size { stop() }
        receipt?.position(in:viewport)
        notice?.position(in:viewport,compact:toolbar == nil)
        if overlay == nil { dimensions() }
        return CGRect(x: rect.minX, y: rect.minY + inset, width: rect.width, height: rect.height - inset)
    }
    private var viewport: CGRect {
        guard let original else { return .zero }
        let y = original.minY + top + inset
        // The native toolbar can extend the render surface below the pane.
        let bottom = min(original.maxY,pageParent?.bounds.maxY ?? original.maxY)
        return CGRect(x: original.minX, y: y, width: original.width, height: max(0, bottom-y))
    }
    private func dimensions() {
        let value = "\(Int(viewport.width)) × \(Int(viewport.height))"
        if info.stringValue != value { info.stringValue = value }
    }
    override func draw(_ dirtyRect: NSRect) {
        if toolbar == nil {
            NSColor.controlBackgroundColor.setFill()
            bounds.fill()
            NSColor.separatorColor.withAlphaComponent(0.10).setFill()
            CGRect(x: 0, y: bounds.maxY-0.5, width: bounds.width, height: 0.5).fill()
        }
        // A single pitch continues behind the address and both tool groups.
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let stripes=NSBezierPath()
        let dx=bounds.height
        for x in stride(from:-dx,to:bounds.width,by:16) {
            stripes.move(to:CGPoint(x:x,y:bounds.maxY))
            stripes.line(to:CGPoint(x:x+dx,y:0))
        }
        stripes.lineWidth=5.5
        site.accent.withAlphaComponent(dark ? 0.085 : 0.052).setStroke()
        stripes.stroke()
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden else { return nil }
        let hit = super.hitTest(point)
        return hit === self || hit === info ? nil : hit
    }
    @objc private func reposition(_ event:Notification) {
        if event.object as? NSWindow === window { needsLayout = true }
    }
    override func layout() {
        super.layout()
        let compact = toolbar == nil
        let width = bounds.width
        // A 36 pt toolbar has an 18 pt corner. Inset its 28 pt discs
        // by 4 pt on both axes, including the hidden space in a 32 pt slot.
        let slot:CGFloat = 32
        let side:CGFloat = 28
        let inset = (bounds.height-side)/2
        let pad = compact ? (bounds.height-slot)/2 : 0
        let expanded = width >= 480
        let visible: Set<Int> = expanded ? [5,3,2,1,4,6,0] : (width >= 352 ? [5,3,2,1] : [5])
        code.isHidden = false
        code.frame = CGRect(x:pad+1,y:inset,width:slot-2,height:side)
        var left = pad + slot
        var right = width-pad
        // AppKit keeps the popover body inside a screen margin. Leave room
        // for that margin, its corner and both shoulders of the arrow.
        if let window, let screen = window.screen {
            let edge = window.convertToScreen(convert(bounds,to:nil)).maxX
            let available = screen.visibleFrame.maxX-edge+pad+16
            right -= min(66,max(0,ceil(88-available)))
        }
        // Keep the same targets when switching tools, even in a narrow split.
        separator.isHidden = !expanded
        for i in [5,3,2,1,4,6,0] {
            let b = buttons[i]
            b.isHidden = !visible.contains(i)
            if b.isHidden { continue }
            if i == 0 {
                right -= 6
                separator.frame = CGRect(x: right, y: 11, width: 1, height: 14)
                right -= 6
            }
            right -= slot
            b.frame = CGRect(x:right+1,y:inset,width:slot-2,height:side)
        }
        if let overlay, overlay.mode != 1 {
            connection.isHidden=true
            url.isHidden = true
            let span = max(0,right-left-20)
            let font = NSFont.systemFont(ofSize:12,weight:.medium)
            var variants = [instructions]
            switch overlay.mode {
            case 1:
                let short = instructions.hasPrefix("Arrows") ? "Return to capture" :
                    instructions.hasPrefix("Drag") ? "Drag an area" : "Click or drag to capture"
                variants += [short,"Capture"]
            case 2: variants += ["Measure"]
            case 3:
                variants += [instructions.components(separatedBy:"   ·").first ?? "", "Pick color"]
            case 6: variants += ["Click to copy styles","Type"]
            default: break
            }
            let fit = variants.first { ($0 as NSString).size(withAttributes:[.font:font]).width + 6 <= span }
            info.stringValue = fit ?? ""
            info.toolTip = instructions
            info.isHidden = fit == nil
            info.alignment = .center
            info.font = font
            info.textColor = .labelColor
            info.frame = CGRect(x:left+10,y:10,width:span,height:16)
            return
        }
        info.alignment = .left
        info.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        info.textColor = .secondaryLabelColor
        info.lineBreakMode = .byTruncatingTail
        info.isHidden = width < 700 || !compact
        if !info.isHidden {
            let space = min(ceil(info.intrinsicContentSize.width)+5, max(0,right-left-12))
            info.frame = CGRect(x: left + 3, y: 10, width: space, height: 16)
            left += space + 9
        }
        let available = max(0, right-left-8)
        let leading:CGFloat = available >= 142 ? 26 : 0
        let size = min(available, ceil(url.attributedTitle.size().width) + 18 + leading)
        let center = compact ? bounds.midX : (toolbar?.press?.frame.midX ?? bounds.midX) - frame.minX
        let x = max(left+4, min(center-size/2, right-size-4))
        connection.isHidden = leading == 0
        connection.frame = CGRect(x:x.rounded(),y:inset,width:side,height:side)
        url.frame = CGRect(x:x.rounded()+leading,y:inset,width:size-leading,height:side)
        url.isHidden = size < 72
    }
    func rulerHint(_ hint: String) {
        instructions = hint
        needsLayout = true
    }
    private func showTool(_ index: Int?) {
        let close = index != nil
        if close != code.selectedTool && index != 1 && !url.isHidden && close { DevMotion.appear(info) }
        let hint = close ? "Exit Tool (Esc)" : "Developer Tools"
        code.toolTip = hint
        code.setAccessibilityLabel(hint)
        code.selectedTool = close
        for button in buttons {
            guard button.tag > 0 else { continue }
            button.selectedTool = button.tag == index
            button.setAccessibilityValue(button.selectedTool)
        }
        info.toolTip = close ? nil : "Page size in window points"
        switch index {
        case 1: instructions = "Click to capture   ·   Drag an area   ·   ↑ Parent"
        case 2: instructions = "Click two points or drag a box"
        case 3: instructions = "Click to copy HEX   ·   Tab to switch   ·   H to hide"
        case 6: instructions = "Click to copy text styles   ·   ↑ Parent"
        case 4,5: instructions = "Capturing…"
        default: dimensions()
        }
        needsLayout = true
    }
    var valid: Bool {
        guard let host = container?.superview?.superview, let tab = DevTab(host) else { return false }
        return tab.site == site && tab.container === container
    }
    func stop() {
        clearReceipt()
        toast?.invalidate()
        url.alphaValue = 1
        overlay?.dismiss()
        overlay = nil
        showTool(nil)
        clearNotice()
    }
    private func clearNotice() {
        message?.invalidate()
        message = nil
        notice?.removeFromSuperview()
        notice = nil
    }
    func tell(_ text: String) {
        clearNotice()
        guard let parent = pageParent else { return }
        let bubble = DevNotice(text)
        notice = bubble
        bubble.position(in:viewport,compact:toolbar == nil)
        parent.addSubview(bubble)
        if toolbar == nil { url.alphaValue = 0 }
        bubble.present()
        message = Timer.scheduledTimer(withTimeInterval:1.45,repeats:false) { [weak self,weak bubble] _ in
            guard let self, let bubble, self.notice === bubble else { return }
            NSAnimationContext.runAnimationGroup {
                $0.duration = DevMotion.enabled ? 0.14 : 0
                bubble.animator().alphaValue = 0
            } completionHandler: { [weak self,weak bubble] in
                guard let self, let bubble, self.notice === bubble else { return }
                self.clearNotice()
                if self.toolbar == nil {
                    self.url.alphaValue = 1
                    DevMotion.appear(self.url)
                }
            }
        }
    }
    private func perform(_ name: String, in menu: String = "View") {
        stop()
        if !DevMode.run(menu, name, in: window) { tell("Unavailable") }
    }
    @objc private func showConnection() {
        guard shouldOpen(connection) else {return}
        stop()
        let pop=NSPopover()
        pop.contentViewController=NSHostingController(rootView:DevConnection(site:site,container:container) { [weak self,weak pop] certificates in
            guard let self,self.valid,let window=self.window else {return}
            pop?.close()
            DevConnection.show(certificates,in:window)
        })
        present(pop,from:connection)
    }
    @objc private func edit() {
        guard valid else { return }
        stop()
        // Prefer Radian’s toolbar editor in either layout.
        if let press = toolbar?.press, let open = Mirror(reflecting: press).descendant("action") as? () -> Void {
            open()
            syncToolbar()
        } else if !compactURL.open(url,page:container?.superview?.superview),
                  !DevMode.run("Edit", "Edit URL", in:window) {
            tell("Unavailable")
        }
    }
    @objc private func reload() { perform("Force Reload Page") }
    @objc private func source() { perform("View Page Source") }
    @objc private func inspector() { perform("Developer Tools") }
    @objc private func codePressed() {
        if overlay != nil { stop() } else { inspector() }
    }
    @objc private func turnOff() {
        if overlay != nil { stop() } else if valid { DevMode.toggle(site) }
    }
    @objc private func copyURL() {
        guard valid else { return }
        stop()
        // Ask Radian to copy the active tab and show its own toast. Never use
        // the active tab command for a different pane or a credentialed URL.
        if let host = container?.superview?.superview,
           let tab = DevTab(host), tab.safeToCopy,
           RTBool(RTObject(host, "attachedSession"), "isTabActive"),
           DevMode.run("Edit", "Copy URL", in: window) {
            buttons[0].confirm()
            if toolbar == nil {
                url.alphaValue = 0
                toast?.invalidate()
                toast = Timer.scheduledTimer(withTimeInterval:1.55,repeats:false) { [weak self] _ in
                    guard let self else { return }
                    self.url.alphaValue = 1
                    DevMotion.appear(self.url)
                }
            }
            return
        }
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(site.address, forType: .string) else { tell("Copy failed"); return }
        buttons[0].confirm()
        tell("URL copied")
    }
    // A transient popover can dismiss on mouse-down, before NSButton
    // sends the action on mouse-up. Consume only that same physical press.
    private var dismissedPress:(button:DevButton,time:TimeInterval)?
    func popoverWillClose(_ notification:Notification) {
        guard notification.object as? NSPopover === portrait else { return }
        stopMonitoringEscape()
        guard let button = popoverButton, let event = NSApp.currentEvent,
              event.type == .leftMouseDown || event.type == .leftMouseUp,
              event.window === button.window,
              button.bounds.contains(button.convert(event.locationInWindow,from:nil)) else { return }
        dismissedPress = (button,event.timestamp)
    }
    private func shouldOpen(_ button:DevButton) -> Bool {
        defer { dismissedPress = nil }
        if let click = dismissedPress, click.button === button,
           click.time == button.pressTime || click.time == NSApp.currentEvent?.timestamp { return false }
        if let portrait, popoverButton === button {
            portrait.close()
            return false
        }
        return valid
    }
    @objc private func more(_ sender: NSButton) {
        guard shouldOpen(buttons[5]) else { return }
        stop()
        let pop = NSPopover()
        pop.contentViewController = NSHostingController(rootView:DevPalette(narrow:buttons[0].isHidden) { [weak self,weak pop] id in
            pop?.close()
            DispatchQueue.main.async {
                guard let self, self.valid else { return }
                self.window?.makeKey()
                switch id {
                case 0: self.copyURL()
                case 1...6: self.activate(id)
                case 7: self.styleCapture(self.buttons[5])
                case 8: self.inspector()
                case 9: self.source()
                case 10: self.reload()
                default: self.turnOff()
                }
            }
        })
        present(pop,from:buttons[5])
    }
    private func present(_ pop:NSPopover,from button:DevButton) {
        stopMonitoringEscape()
        portrait?.close()
        popoverButton?.selectedTool = false
        popoverButton = button
        portrait = pop
        pop.behavior = .transient
        pop.animates = DevMotion.enabled
        pop.delegate = self
        button.selectedTool = true
        pop.show(relativeTo:button.bounds.insetBy(dx:10,dy:-5),of:button,preferredEdge:.maxY)
        guard pop.isShown else {
            button.selectedTool = false
            popoverButton = nil
            portrait = nil
            return
        }
        // Focus can stay in the web view for a transient palette. Give this
        // press to the visible popover, never to the page or a file chooser.
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak pop] event in
            guard event.keyCode == 53, let self, let pop, self.portrait === pop,
                  let window = event.window,
                  window === self.window || window === pop.contentViewController?.view.window else { return event }
            pop.close()
            return nil
        }
    }
    func popoverDidClose(_ notification:Notification) {
        guard notification.object as? NSPopover === portrait else { return }
        popoverButton?.selectedTool = false
        popoverButton = nil
        portrait = nil
    }
    @objc private func tool(_ sender: NSButton) { activate(sender.tag) }
    private func activate(_ tag:Int) {
        guard valid else { return }
        quickCopy = RTDefaults().bool(forKey: "devQuickCopy") || NSApp.currentEvent?.modifierFlags.contains(.shift) == true
        portraitMode = false
        launch(tag)
    }
    @objc private func styleCapture(_ sender: AnyObject) {
        // The menu can launch Portrait from the ellipsis in a narrow pane.
        if sender === buttons[4], !shouldOpen(buttons[4]) { return }
        stop()
        guard valid, let container, let page = RTDevPage(container: container) else { return }
        let pop = NSPopover()
        pop.contentViewController = DevPortrait.controller(page: page, viewport: viewport.size, top:top, initial: background) { [weak self, weak pop] style in
            pop?.close()
            guard let self, self.valid else { return }
            self.background = style
            self.portraitMode = true
            self.quickCopy = false
            self.launch(1)
        }
        let anchor = buttons[4].isHidden ? buttons[5] : buttons[4]
        present(pop,from:anchor)
    }
    func captured(_ png: Data, mode: Int, scaled: Bool) {
        guard valid else { stop(); return }
        stop()
        if quickCopy {
            NSPasteboard.general.clearContents()
            let ok = NSPasteboard.general.setData(png, forType: .png)
            tell(ok ? (scaled ? "Scaled PNG copied" : "PNG copied") : "Copy failed")
            return
        }
        let originalFrame = portraitMode ? background : nil
        let edit = { [weak self] in
            guard let self,self.valid else {return}
            DevStudio.present(png:png,style:originalFrame,window:self.window,scaled:scaled) { [weak self] in
                guard let self,self.valid else {return}
                self.stop()
                self.quickCopy=false
                self.portraitMode=originalFrame != nil
                if let originalFrame { self.background=originalFrame }
                self.launch(mode)
            }
        }
        guard let parent=pageParent,viewport.width>=224 else {edit();return}
        let output:Data
        var reduced=scaled
        if let originalFrame {
            guard let drawing=DevDrawing(data:png,style:originalFrame),let framed=drawing.png() else {edit();return}
            output=framed
            reduced = reduced || drawing.exportScale<1
        } else {output=png}
        guard let result=DevCaptureResult(png:output,scaled:reduced,edit:edit,dismiss:{ [weak self] in self?.clearReceipt() }) else {
            edit()
            return
        }
        receipt=result
        parent.addSubview(result)
        result.position(in:viewport)
        DevMotion.appear(result)
    }
    func capturePage(_ tag:Int) {
        guard valid,overlay?.mode==1,tag==4 || tag==5 else {return}
        launch(tag)
    }
    private func launch(_ tag: Int) {
        clearReceipt()
        guard overlay?.mode != tag else { stop();return }
        overlay?.dismiss()
        overlay = nil
        clearNotice()
        guard let container, let page = RTDevPage(container: container), let parent = pageParent else { stop();tell("Page unavailable"); return }
        let view = DevOverlay(frame: viewport, mode: tag, bar: self, page: page)
        overlay = view
        parent.addSubview(view, positioned: .above, relativeTo: container.superview?.superview)
        showTool(tag)
        view.start()
        DevMotion.appear(view)
    }
}

private struct DevPalette: View {
    let narrow: Bool
    let run: (Int) -> Void
    @DevState private var quick = RTDefaults().bool(forKey: "devQuickCopy")
    @DevState private var hover: Int?
    @FocusState private var focused: Int?
    private func highlighted(_ id:Int) -> Bool { (hover ?? focused) == id }
    @Environment(\.accessibilityReduceMotion) var reduced
    private func hoverEffect(_ id:Int, _ inside:Bool) {
        withAnimation(reduced ? nil : .easeOut(duration:0.13)) {
            if inside { hover = id } else if hover == id { hover = nil }
        }
    }
    private func symbol(_ name:String) -> some View {
        Image(systemName:name).font(.system(size:14,weight:.medium))
            .foregroundStyle(.secondary).frame(width:20,height:20)
    }
    private func row(_ id:Int, _ icon:String, _ name:String) -> some View {
        Button { run(id) } label: {
            HStack(spacing:10) {
                symbol(icon)
                Text(name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength:0)
            }.padding(.horizontal,11).frame(height:32)
                .background(.primary.opacity(highlighted(id) ? 0.09 : 0),in:RoundedRectangle(cornerRadius:10))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).focused($focused,equals:id)
            .onHover { hoverEffect(id,$0) }.accessibilityLabel(name)
    }
    private var rule:some View { Divider().padding(.horizontal,10).padding(.vertical,6) }
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:5) {
                ForEach(1...3,id:\.self) { i in
                    Button { run(i) } label: {
                        VStack(spacing:5) {
                            Image(systemName:["camera","ruler","eyedropper"][i-1])
                                .font(.system(size:15,weight:.medium)).frame(height:20)
                            Text(["Capture","Measure","Color"][i-1]).font(.system(size:11,weight:.medium))
                        }.frame(width:84,height:56)
                            .background(.primary.opacity(highlighted(i) ? 0.11 : 0.045),in:RoundedRectangle(cornerRadius:14))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).focused($focused,equals:i)
                        .onHover { hoverEffect(i,$0) }
                }
            }.padding(.bottom,7)
            row(6,"textformat","Inspect Typography")
            row(8,"terminal","Developer Tools")
            row(9,"doc.text","View Page Source")
            row(10,"arrow.clockwise","Force Reload")
            if narrow { row(0,"link","Copy URL") }
            rule
            row(4,"rectangle.dashed","Capture Visible Area")
            row(5,"doc.viewfinder","Capture Full Page")
            if narrow { row(7,"photo","Portrait Capture") }
            Toggle(isOn:$quick) {
                HStack(spacing:10) {
                    symbol("doc.on.doc")
                    Text("Copy without preview").font(.system(size:13))
                    Spacer(minLength:4)
                }
            }.toggleStyle(.switch).controlSize(.small)
                .padding(.horizontal,11).frame(height:34)
                .help("Send screenshots straight to the clipboard. Portrait keeps the preview so you can adjust the frame.")
                .onChange(of:quick) { RTDefaults().set(quick,forKey:"devQuickCopy") }
            rule
            row(11,"power","Turn off for this page")
        }.font(.system(size:13)).padding(10).frame(width:282)
            .background(Color(nsColor:.windowBackgroundColor).opacity(0.86))
            .onChange(of:focused) { if focused != nil { hover = nil } }
    }
}
