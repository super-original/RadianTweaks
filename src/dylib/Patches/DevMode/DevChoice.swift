import SwiftUI

/// Visible buttons share a 26 pt row. The outer curve is the inner
/// curve plus its inset, so both arcs turn around the same centre.
enum DevStrip {
    static let side:CGFloat = 26
    static let inset:CGFloat = 4
    static let height = side + 2*inset
    static let radius:CGFloat = 9
    static let outerRadius = radius + inset
}

/// A text-first choice strip with the same inset selection as Radian's sidebar.
/// Each option remains an AppKit button for focus, VoiceOver and keyboard use.
final class DevChoice: NSView {
    // Keep real buttons for key focus, accessibility presses and actions.
    // Only pointer tracking is shared, so a drag can cross button boundaries.
    private final class Option: NSButton {
        // AppKit's clear glass mirrors complete rows of glyphs on short
        // strips. Keep the native glass over the rail, then refract the
        // button face (including its symbol) once in the foreground.
        var lens: CGRect = .null
        var curvature: CGFloat = 0
        var amount: CGFloat = 0

        override func draw(_ dirtyRect:NSRect) {
            guard amount > 0, lens.intersects(bounds), let output = NSGraphicsContext.current?.cgContext else {
                super.draw(dirtyRect)
                return
            }
            let scale = window?.backingScaleFactor ?? 2
            let w = Int(ceil(bounds.width*scale)), h = Int(ceil(bounds.height*scale))
            guard w > 1, h > 1,
                  let ink = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                                      space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue),
                  let pixels = ink.data?.assumingMemoryBound(to:UInt8.self),
                  let image = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                                        space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue),
                  let rgba = image.data?.assumingMemoryBound(to:UInt8.self)
            else { super.draw(dirtyRect); return }
            ink.scaleBy(x:scale,y:scale)
            if isFlipped { ink.translateBy(x:0,y:bounds.height); ink.scaleBy(x:1,y:-1) }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext:ink,flipped:isFlipped)
            super.draw(bounds)
            NSGraphicsContext.restoreGraphicsState()

            let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
            let r = min(curvature,lens.height/2)
            let flat = lens.width/2-r
            let cx = lens.midX*scale
            let gain = amount*scale
            func alpha(_ x:CGFloat,_ y:CGFloat) -> CGFloat {
                guard x >= 0, y >= 0, x < CGFloat(w-1), y < CGFloat(h-1) else { return 0 }
                let i = 4*(Int(y)*w+Int(x))
                let dx = x-CGFloat(Int(x)), dy = y-CGFloat(Int(y))
                func weight(_ offset:Int) -> CGFloat {
                    dark ? CGFloat(pixels[offset]) : max(0,CGFloat(pixels[offset+3])-CGFloat(pixels[offset]))
                }
                let t = weight(i)*(1-dx) + weight(i+4)*dx
                let b = weight(i+w*4)*(1-dx) + weight(i+w*4+4)*dx
                return t*(1-dy)+b*dy
            }
            for row in 0..<h {
                let y = CGFloat(row)
                let dy = (y+0.5-CGFloat(h)/2)/scale
                let ny = max(0,abs(dy)-lens.height/2+r)
                for col in 0..<w {
                    let i = row*w+col
                    let x = CGFloat(col)
                    let dx = (x+0.5-cx)/scale
                    let nx = max(0,abs(dx)-flat)
                    let distance = (nx*nx+ny*ny).squareRoot()
                    let depth = r-distance
                    let dst = rgba.advanced(by:4*i)
                    if depth <= 0 {
                        dst.update(from:pixels.advanced(by:i*4),count:4)
                        continue
                    }
                    // Mild center magnification. Dispersion is confined to
                    // the last few points along the rounded leading edges.
                    let edge = max(0,1-depth/7.5)
                    let bend = edge*edge*gain/max(1,distance)
                    let sx = nx*(dx<0 ? -bend : bend)
                    let sy = ny*(dy<0 ? -bend : bend)
                    let u = x-dx*0.044*gain-2.55*sx
                    let v = y-dy*0.045*gain-2.55*sy
                    let red = alpha(u-0.82*sx,v-0.82*sy)
                    let green = alpha(u,v)
                    let blue = alpha(u+0.82*sx,v+0.82*sy)
                    let a = max(red,green,blue)
                    let tint = 1 - 0.09*amount
                    dst[0] = UInt8((dark ? red : a-red) * tint)
                    dst[1] = UInt8((dark ? green : a-green) * tint)
                    dst[2] = UInt8((dark ? blue : a-blue) * tint)
                    dst[3] = UInt8(a * tint)
                }
            }
            guard let result = image.makeImage() else { super.draw(dirtyRect);return }
            output.saveGState()
            if isFlipped { output.translateBy(x:0,y:bounds.height); output.scaleBy(x:1,y:-1) }
            output.draw(result,in:bounds)
            output.restoreGState()
        }

        override func mouseDown(with event:NSEvent) { (superview as? DevChoice)?.begin(self,event) }
        override func mouseDragged(with event:NSEvent) { (superview as? DevChoice)?.move(event) }
        override func mouseUp(with event:NSEvent) { (superview as? DevChoice)?.end(event) }
    }
    private var radius: CGFloat { equalWidths ? 8 : DevStrip.radius }
    private let resting = NSView()
    private let glass = NSGlassEffectView()
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private var target = CGRect.zero
    private var center = CGFloat.zero, speed = CGFloat.zero
    private var lift = CGFloat.zero, liftSpeed = CGFloat.zero
    private var width = CGFloat.zero, widthSpeed = CGFloat.zero
    private let equalWidths:Bool
    private var grab:CGFloat?
    private var trackingDrag = false
    private var compression: CGFloat = 0, compressionSpeed: CGFloat = 0
    private var contact: CGFloat = 0
    private var lastDrag: (x: CGFloat, time: TimeInterval)?
    private var icons:[NSImage?] = []
    private var buttons: [Option] = []
    var changed: (Int) -> Void
    private var current = -1
    private var widths: [CGFloat] = []
    init(_ names:[String], symbols:[String] = [], equalWidths:Bool = false, changed:@escaping (Int) -> Void) {
        precondition(!names.isEmpty)
        self.equalWidths = equalWidths
        self.changed = changed
        super.init(frame:.zero)
        wantsLayer = true
        resting.wantsLayer = true
        resting.layer?.cornerCurve = .continuous
        resting.layer?.cornerRadius = radius
        resting.setAccessibilityElement(false)
        addSubview(resting)
        updateFill()
        // The idle fill is independent of the background sampled by the
        // surrounding glass. Only expose the interactive lens during a drag.
        glass.alphaValue = 0
        glass.style = .clear
        glass.cornerRadius = radius
        glass.effectIsInteractive = DevMotion.enabled
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.16)
        shadow.shadowBlurRadius = 4
        shadow.shadowOffset = CGSize(width:0,height:-2)
        glass.shadow = shadow
        glass.setAccessibilityElement(false)
        clipsToBounds = false
        addSubview(glass)
        for (i,name) in names.enumerated() {
            let b = Option(title:name,target:self,action:#selector(choose(_:)))
            b.isBordered = false
            b.font = .systemFont(ofSize:12,weight:.medium)
            b.tag = i
            b.contentTintColor = .labelColor
            b.setAccessibilityLabel(name)
            if symbols.indices.contains(i) {
                b.image = NSImage(systemSymbolName:symbols[i], accessibilityDescription:nil)
                b.imagePosition = .imageLeading
                b.imageHugsTitle = true
                b.symbolConfiguration = .init(pointSize:11,weight:.medium)
            }
            b.focusRingType = .exterior
            widths.append(ceil((name as NSString).size(withAttributes:[.font:b.font!]).width) + (b.image == nil ? 18 : 36))
            icons.append(b.image)
            buttons.append(b)
            addSubview(b)
        }
        frame.size = intrinsicContentSize
        if equalWidths { setContentCompressionResistancePriority(.defaultLow,for:.horizontal) }
        select(0)
    }
    required init?(coder:NSCoder) { nil }
    override var intrinsicContentSize:NSSize { NSSize(width:widths.reduce(0,+)+CGFloat(max(0,widths.count-1))*2,height:DevStrip.side) }
    override func layout() {
        super.layout()
        let count = CGFloat(buttons.count)
        let step = (bounds.width + 2) / count
        let symbolsFit = !equalWidths || step - 2 >= (widths.max() ?? 0)
        var x:CGFloat = 0
        for (i,b) in buttons.enumerated() {
            let next = equalWidths ? (step*CGFloat(i+1)).rounded() : x + widths[i] + 2
            b.frame = CGRect(x:x,y:0,width:max(0,next-x-2),height:bounds.height)
            let icon = symbolsFit ? icons[i] : nil
            if b.image !== icon {
                b.image = icon
                b.imagePosition = icon == nil ? .noImage : .imageLeading
            }
            x = next
        }
        if grab == nil, buttons.indices.contains(current), target != buttons[current].frame {
            aim(at:buttons[current].frame, animated:false)
        } else { drawIndicator() }
    }
    override func hitTest(_ point:NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else { return nil }
        // Include the two-point gaps without letting the glass intercept clicks.
        return buttons[index(at:convert(point,from:superview).x)]
    }
    private func index(at x:CGFloat) -> Int {
        buttons.firstIndex { x < $0.frame.maxX + 1 } ?? buttons.count-1
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateFill()
    }
    private func updateFill() {
        let high = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let dark = effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        let color = dark ? NSColor.white : NSColor.black
        resting.layer?.backgroundColor = color.withAlphaComponent(high ? 0.25 : dark ? 0.18 : 0.115).cgColor
    }
    private func begin(_ button:NSButton,_ event:NSEvent) {
        guard button.isEnabled else { return }
        let point = convert(event.locationInWindow,from:nil)
        grab = point.x-button.frame.midX
        lastDrag = (point.x, event.timestamp)
        trackingDrag = false
        glass.effectIsInteractive = DevMotion.enabled
        aim(at:button.frame)
    }
    private func move(_ event:NSEvent) {
        guard let grab else { return }
        let point = convert(event.locationInWindow,from:nil)
        if !trackingDrag, let lastDrag, abs(point.x-lastDrag.x) < 2 { return }
        trackingDrag = true
        // Preserve the grab offset. Blend widths when moving between unequal labels.
        let x = point.x-grab
        let right = buttons.firstIndex { $0.frame.midX >= x } ?? buttons.count-1
        let b = buttons[right].frame
        let a = buttons[max(0,right-1)].frame
        let t = min(1,max(0,(x-a.midX)/max(1,b.midX-a.midX)))
        let frame = CGRect(x:a.minX+(b.minX-a.minX)*t,y:0,
                           width:a.width+(b.width-a.width)*t,height:bounds.height)
        let over = x-frame.midX
        // Compress against the end stop only on impact. Slow drags have
        // resistance but no kick, and a held pointer cannot retrigger it.
        let side:CGFloat = over == 0 ? 0 : (over < 0 ? -1 : 1)
        if side != 0, contact == 0, let lastDrag, DevMotion.enabled {
            let velocity = (point.x-lastDrag.x)/max(1.0/240,event.timestamp-lastDrag.time)
            compressionSpeed = min(310,max(0,side*velocity-180)*0.32)
        }
        contact = side
        lastDrag = (point.x,event.timestamp)
        aim(at:frame.offsetBy(dx:2.5*over/(abs(over)+15),dy:0))
    }
    private func end(_ event:NSEvent) {
        guard grab != nil else { return }
        let point = convert(event.locationInWindow,from:nil)
        let destination = bounds.insetBy(dx:-3,dy:-3).contains(point) ? index(at:point.x) : current
        finish(at:destination)
        if destination != current { changed(destination) }
    }
    private func finish(at destination:Int? = nil) {
        guard grab != nil else { return }
        grab = nil
        lastDrag = nil
        trackingDrag = false
        contact = 0
        let index = destination ?? current
        aim(at:buttons[index].frame)
    }

    // A single interruptible motion drives the resting fill and the lens.
    // Retargeting while settling keeps both position and velocity continuous.
    private func aim(at frame:CGRect, animated:Bool = true) {
        target = frame
        guard animated, DevMotion.enabled, window != nil, !isHiddenOrHasHiddenAncestor else {
            settle()
            return
        }
        guard link == nil else { return }
        lastTick = CACurrentMediaTime()
        let clock = displayLink(target:self,selector:#selector(tick(_:)))
        link = clock
        clock.add(to:.main,forMode:.common)
    }
    private func settle() {
        link?.invalidate()
        link = nil
        center = target.midX
        width = target.width
        lift = grab == nil || !DevMotion.enabled ? 0 : 1
        speed = 0
        widthSpeed = 0
        liftSpeed = 0
        compression = 0
        compressionSpeed = 0
        drawIndicator()
    }
    @objc private func tick(_ clock:CADisplayLink) {
        let now = clock.targetTimestamp
        let dt = min(0.05,max(0,now-lastTick))
        lastTick = now
        guard DevMotion.enabled else { settle(); return }
        let held = grab != nil
        let motion = Spring(duration:trackingDrag ? 0.105 : 0.39,bounce:trackingDrag ? 0 : 0.04)
        motion.update(value:&center,velocity:&speed,target:target.midX,deltaTime:dt)
        motion.update(value:&width,velocity:&widthSpeed,target:target.width,deltaTime:dt)
        Spring(duration:0.29,bounce:0.48)
            .update(value:&compression,velocity:&compressionSpeed,target:0,deltaTime:dt)
        let height:CGFloat = held ? 1 : 0
        Spring(duration:held ? 0.30 : 0.38,bounce:held ? 0.08 : 0)
            .update(value:&lift,velocity:&liftSpeed,target:height,deltaTime:dt)
        if abs(compression)<0.01 && abs(compressionSpeed)<0.1 &&
           abs(center-target.midX)<0.04 && abs(speed)<0.5 &&
           abs(width-target.width)<0.04 && abs(widthSpeed)<0.5 &&
           abs(lift-height)<0.002 && abs(liftSpeed)<0.08 {
            settle()
        } else { drawIndicator() }
    }
    private func drawIndicator() {
        let phase = min(1,max(0,lift))
        let squash = min(5,max(-2,compression))*phase
        let stretch = min(3,abs(speed)*0.003)*phase
        let rise = min(3,2.25*phase + squash*0.22 - stretch*0.14)
        let inset = 2*phase + stretch - squash*0.5
        let base = CGRect(x:center-width/2,y:0,width:width,height:bounds.height)
        var rect = base.insetBy(dx:-inset,dy:-rise)
        // Preserve the outer edge during compression. Keep a small reveal
        // inside the parent material, also on the two narrower palette rows.
        rect.origin.x += contact*squash*0.5
        let limit = bounds.insetBy(dx:-2.5,dy:-3)
        if rect.minX < limit.minX { rect.origin.x = limit.minX }
        if rect.maxX > limit.maxX { rect.origin.x = limit.maxX - rect.width }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glass.cornerRadius = radius + rise
        glass.frame = rect
        resting.frame = rect
        resting.layer?.cornerRadius = glass.cornerRadius
        resting.alphaValue = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 1 : 1-0.65*phase
        glass.alphaValue = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 0 : phase
        let inactive: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.8 : 0.61
        for button in buttons {
            // Follow the visible lens, independently of the release target.
            // A half-covered label is already halfway to full contrast.
            let area = button.frame.intersection(rect).width
            let t = min(1,max(0,area/max(1,button.frame.width)))
            button.alphaValue = inactive + (1-inactive)*t
            let amount = area > 2 ? phase : 0
            let lens = rect.offsetBy(dx:-button.frame.minX,dy:0)
            if amount != button.amount || (amount > 0 && lens != button.lens) {
                button.lens = lens
                button.curvature = glass.cornerRadius
                button.amount = amount
                button.needsDisplay = true
            }
        }
        CATransaction.commit()
    }
    @objc private func cancelTracking(_ note:Notification) { finish() }
    override func viewDidHide() {
        finish()
        settle()
        super.viewDidHide()
    }
    override func viewWillMove(toWindow newWindow:NSWindow?) {
        finish()
        settle()
        NotificationCenter.default.removeObserver(self,name:NSWindow.didResignKeyNotification,object:window)
        super.viewWillMove(toWindow:newWindow)
        if let newWindow {
            NotificationCenter.default.addObserver(self,selector:#selector(cancelTracking(_:)),name:NSWindow.didResignKeyNotification,object:newWindow)
        }
    }
    @objc private func choose(_ sender:NSButton) { changed(sender.tag) }
    // Opening Photo may run a modal picker and then leave the value unchanged.
    func restoreSelection() {
        guard grab == nil else { return }
        aim(at:buttons[current].frame)
    }
    func select(_ index:Int) {
        guard current != index, buttons.indices.contains(index) else { return }
        finish()
        let animate = current >= 0 && window != nil && DevMotion.enabled && !isHidden
        current = index
        for b in buttons {
            b.setAccessibilityValue(b.tag == index)
        }
        aim(at:buttons[index].frame,animated:animate)
    }
}
