import AppKit

/// Viewport axes stay outside the document. Values are CSS pixels, never Retina pixels.
struct DevRuler {
    struct Guide {
        let vertical:Bool
        var at:CGFloat
        func coordinate(_ p:CGPoint) -> CGFloat { vertical ? p.x : p.y }
    }
    var guides:[Guide] = []
    var grid = false, columns = false, connected = false
    var rem = RTDefaults().bool(forKey:"devRulerRem")
    var rootSize:CGFloat = 16
    var trail:[CGPoint] = []
    var flagged:[CGRect] = []
    var review = false
    var rules:[String]=[]
    var showRules=false
    var position=""
    var elementSize=""
    var unit:String { rem ? "rem" : "px" }
    func number(_ pixels:CGFloat) -> String {
        let v = rem ? pixels/rootSize : pixels
        var s = String(format:rem ? "%.3f" : "%.1f",Double(v))
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s == "-0" ? "0" : s
    }
    func length(_ pixels:CGFloat) -> String { number(pixels)+" "+unit }
    func formatCSS(_ text:String) -> String {
        guard rem else { return text }
        return text.replacing(#/-?[0-9]+(?:\.[0-9]+)?px/#) { match in
            guard let n = Double(match.output.dropLast(2)), n.isFinite else { return String(match.output) }
            return number(n)+"rem"
        }
    }
    func guideHit(_ point:CGPoint) -> Int? {
        guides.indices.reversed().first { abs(guides[$0].coordinate(point)-guides[$0].at) <= 4 }
    }
    func drawGrid(bounds:CGRect,scale:CGFloat) {
        let accent=NSColor.controlAccentColor
        if columns {
            let margin=min(32/scale,bounds.width*0.06)
            let gutter=min(16/scale,bounds.width/36)
            let col=(bounds.width-margin*2+gutter)/12
            accent.withAlphaComponent(0.075).setFill()
            for i in 0..<12 {
                CGRect(x:margin+CGFloat(i)*col,y:0,width:col-gutter,height:bounds.height).fill()
            }
        }
        if grid {
            let step=8/scale
            for major in [false,true] {
                let lines=NSBezierPath()
                for vertical in [true,false] {
                    let size = vertical ? bounds.width : bounds.height
                    for i in 1...max(1,Int(size/step)) where (i%5 == 0) == major {
                        let u=CGFloat(i)*step
                        lines.move(to:vertical ? CGPoint(x:u,y:0) : CGPoint(x:0,y:u))
                        lines.line(to:vertical ? CGPoint(x:u,y:bounds.height) : CGPoint(x:bounds.width,y:u))
                    }
                }
                accent.withAlphaComponent(major ? 0.33 : 0.16).setStroke()
                lines.lineWidth=0.5
                lines.stroke()
            }
        }
        if review {
            NSColor.systemOrange.withAlphaComponent(0.85).setStroke()
            for r in flagged {
                let path=NSBezierPath(rect:r)
                path.lineWidth=2
                path.stroke()
            }
        }
    }
    func drawGuides(in bounds:CGRect, scale:CGFloat, moving:Int?) {
        for (index,g) in guides.enumerated() {
            let active = moving == index
            let ink=NSColor.systemTeal
            let line=NSBezierPath()
            line.move(to:g.vertical ? CGPoint(x:g.at,y:0) : CGPoint(x:0,y:g.at))
            line.line(to:g.vertical ? CGPoint(x:g.at,y:bounds.height) : CGPoint(x:bounds.width,y:g.at))
            NSColor.white.withAlphaComponent(0.7).setStroke()
            line.lineWidth=2
            line.stroke()
            ink.setStroke()
            line.lineWidth=active ? 1.5 : 1
            line.stroke()
            ink.setFill()
            NSBezierPath(ovalIn:g.vertical ? CGRect(x:g.at-3,y:8,width:6,height:6) : CGRect(x:8,y:g.at-3,width:6,height:6)).fill()
            if active {
                let value=length(g.at*scale) as NSString
                let attrs:[NSAttributedString.Key:Any]=[.font:NSFont.monospacedDigitSystemFont(ofSize:11,weight:.semibold),.foregroundColor:NSColor.white]
                let width=ceil(value.size(withAttributes:attrs).width)+14
                let r=CGRect(x:g.vertical ? max(22,min(bounds.width-width-4,g.at+6)) : 30,
                             y:g.vertical ? 30 : max(22,min(bounds.height-24,g.at+6)),width:width,height:20)
                NSColor(white:0.15,alpha:0.9).setFill()
                NSBezierPath(roundedRect:r,xRadius:7,yRadius:7).fill()
                value.draw(at:CGPoint(x:r.minX+7,y:r.minY+3),withAttributes:attrs)
            }
        }
    }

    struct Pin {
        let bounds: CGRect
        let text: String
        let line: (CGPoint,CGPoint)?
        let trail: [CGPoint]
        func matches(_ rect:CGRect,_ segment:(CGPoint,CGPoint)?,_ earlier:[CGPoint]) -> Bool {
            guard trail == earlier else { return false }
            guard rect == bounds else { return false }
            switch (line,segment) {
            case (nil,nil): return true
            case let (a?,b?): return a == b || (trail.isEmpty && a.0 == b.1 && a.1 == b.0)
            default: return false
            }
        }
    }
    var kept: [Pin] = []
    var line: (CGPoint,CGPoint)?
    var outlining = false
    var measurement: (name:String,names:[String],values:[String])?
    var boxes: [CGRect] = []
    var summary = ""
    var properties: [String] = []
    var note = ""
    var issues = ""
    var expanded = false
    private var lastSnap: CGPoint?
    private var lastTick: CFTimeInterval = 0

    mutating func tick(_ point: CGPoint?, pin: Bool = false) {
        let old = lastSnap
        lastSnap = point
        let now = CACurrentMediaTime()
        guard pin || (point != nil && old != point),
              now-lastTick > (pin ? 0.045 : 0.09) else { return }
        lastTick = now
        NSHapticFeedbackManager.defaultPerformer.perform(pin ? .generic : .alignment, performanceTime: .now)
    }

    func draw(bounds:CGRect, selection:CGRect, scale:CGFloat) {
        let box = selection.intersection(bounds)
        let ink = NSColor.labelColor
        let edge: CGFloat = 18
        let font = NSFont.monospacedDigitSystemFont(ofSize:9,weight:.medium)
        func text(_ string:String,_ p:CGPoint,_ color:NSColor) {
            (string as NSString).draw(at:p,withAttributes:[.font:font,.foregroundColor:color])
        }
        NSColor.systemOrange.withAlphaComponent(0.62).setStroke()
        for r in boxes { NSBezierPath(rect:r).stroke() }
        for pin in kept {
            if pin.matches(selection,line,trail) { continue }
            let r = pin.bounds, value = pin.text
            NSColor.controlAccentColor.setStroke()
            if let line = pin.line {
                let path = NSBezierPath()
                path.move(to:pin.trail.first ?? line.0)
                for vertex in pin.trail.dropFirst() { path.line(to:vertex) }
                if !pin.trail.isEmpty { path.line(to:line.0) }
                path.line(to:line.1)
                path.lineWidth = 1.5
                path.stroke()
            } else { NSBezierPath(rect:r).stroke() }

            let w = ceil((value as NSString).size(withAttributes:[.font:font]).width)
            guard w+edge+14 <= bounds.width else { continue }
            let p = CGPoint(x:min(bounds.width-w-14,max(edge,r.minX)),
                            y:max(edge,min(bounds.height-17,r.maxY+3)))
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect:CGRect(x:p.x,y:p.y,width:w+10,height:15),xRadius:5,yRadius:5).fill()
            text(value,CGPoint(x:p.x+5,y:p.y+2),.white)
        }
        func axis(_ extent:CGFloat,_ first:CGFloat,_ last:CGFloat) {
            NSColor.windowBackgroundColor.withAlphaComponent(0.92).setFill()
            CGRect(x:0,y:0,width:extent,height:edge).fill()
            if !box.isNull {
                NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
                CGRect(x:first,y:0,width:max(1,last-first),height:edge).fill()
            }
            // Keep major labels roughly 60–130 points apart across page zoom levels.
            let multiple:CGFloat = rem ? rootSize : 1
            let step = ([0.25,0.5,1,2,4,5,10,20,25,50,100,200,500,1000] as [CGFloat])
                .map { $0*multiple }.first { $0/scale >= 6 && (rem || $0 >= 1) } ?? max(1000,scale*10)
            let ticks = NSBezierPath()
            ticks.move(to:CGPoint(x:0,y:edge))
            ticks.line(to:CGPoint(x:extent,y:edge))
            for tick in 1...max(1,Int(extent*scale/step)) {
                let i = CGFloat(tick)*step
                let x = (CGFloat(i)/scale).rounded()
                let major = tick % 10 == 0
                ticks.move(to:CGPoint(x:x,y:edge))
                ticks.line(to:CGPoint(x:x,y:edge-(major ? 7 : (tick % 5 == 0 ? 5 : 3))))
                if major && x < extent-14 && (box.isNull || min(abs(first-x),abs(last-x)) > 32) {
                    let w = (number(i) as NSString).size(withAttributes:[.font:font]).width
                    text(number(i),CGPoint(x:x-w/2,y:0),.secondaryLabelColor)
                }
            }
            ticks.lineWidth = 0.5
            ink.withAlphaComponent(0.65).setStroke()
            ticks.stroke()
            guard !box.isNull else { return }
            var previous = edge - 2
            let ends = abs(last-first)*scale < 0.1 ? [first] : [first,last]
            for x in ends where x >= 0 && x <= extent {
                let str = number(x*scale)
                let width = ceil((str as NSString).size(withAttributes:[.font:font]).width)+8
                let left = min(extent-width,max(previous+2,x-width/2))
                guard left >= previous+1 else {continue}
                let rect = CGRect(x:left,y:0,width:width,height:13)
                NSColor.controlAccentColor.setFill()
                NSBezierPath(roundedRect:rect,xRadius:6,yRadius:6).fill()
                CGRect(x:x-0.5,y:13,width:1,height:5).fill()
                text(str,CGPoint(x:left+4,y:1),.white)
                previous = rect.maxX
            }
        }
        axis(bounds.width,box.minX,box.maxX)
        NSGraphicsContext.saveGraphicsState()
        let flip = NSAffineTransform()
        flip.translateX(by:edge,yBy:0)
        flip.rotate(byDegrees:90)
        flip.concat()
        axis(bounds.height,box.minY,box.maxY)
        NSGraphicsContext.restoreGraphicsState()
        NSColor.windowBackgroundColor.withAlphaComponent(0.92).setFill()
        CGRect(x:0,y:0,width:edge,height:edge).fill()

    }
}

final class DevRulerHUD: NSGlassEffectView {
    private let status = NSTextField(labelWithString:"")
    private static let css = ["Layout","Type","Padding","Margin","Gap","Motion"]
    private let labels = css.map { NSTextField(labelWithString:$0) }
    private let values = (0..<6).map { _ in NSTextField(labelWithString:"—") }
    private let rulesButton=NSButton(title:"CSS rules",target:nil,action:nil)
    private let position=NSTextField(labelWithString:"")
    private let declarations = NSTextField(wrappingLabelWithString:"")
    private let audit = NSButton(title:"",target:nil,action:nil)
    private let note = NSTextField(labelWithString:"")
    private let actions = ["Pin","Outlines","Note"].map { NSButton(title:$0,target:nil,action:nil) }
    private var showingCheck = false
    private let toggle = NSButton(), copy = NSButton(), icon = NSImageView()
    private let panel = NSView(), divider = NSView()
    private(set) var target = CGRect.zero
    private var dockTop = false
    weak var owner: DevOverlay?
    override init(frame:CGRect) {
        super.init(frame:frame)
        style = .regular
        tintColor = NSColor(name:nil) { a in
            a.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
                ? NSColor.windowBackgroundColor.withAlphaComponent(0.72) : .white.withAlphaComponent(0.56)
        }
        cornerRadius = 18
        wantsLayer = true
        contentView = panel
        panel.clipsToBounds = true
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor.systemGray.withAlphaComponent(0.25).cgColor
        panel.addSubview(divider)
        icon.image = NSImage(systemSymbolName:"ruler",accessibilityDescription:nil)
        icon.contentTintColor = .labelColor
        for b in [copy,toggle] {
            b.target = self
            b.isBordered = false
            b.showsBorderOnlyWhileMouseInside = true
            b.borderShape = .capsule
            b.controlSize = .regular
            b.font = .systemFont(ofSize:12,weight:.medium)
            panel.addSubview(b)
        }
        toggle.action = #selector(expand)
        copy.action = #selector(send)
        copy.image = NSImage(systemSymbolName:"doc.on.doc",accessibilityDescription:"Copy report")
        copy.setAccessibilityLabel("Copy report")
        copy.imagePosition = .imageOnly
        toggle.imagePosition = .imageOnly
        for b in actions + [toggle,copy] {
            b.symbolConfiguration = .init(pointSize:13,weight:.medium)
        }
        status.font = .monospacedDigitSystemFont(ofSize:13,weight:.semibold)
        status.textColor = .labelColor
        // Resolve against the glass view's appearance even when Radian
        // uses a different theme from the rest of the desktop.
        let caption = NSColor(name:nil) { appearance in
            appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
                ? NSColor.white.withAlphaComponent(0.73)
                : NSColor.black.withAlphaComponent(0.63)
        }
        for label in labels {
            label.font = .systemFont(ofSize:12)
            label.textColor = caption
        }
        for field in values + [note] {
            field.font = .monospacedDigitSystemFont(ofSize:12,weight:.regular)
            field.textColor = .labelColor
        }
        for (i,button) in actions.enumerated() {
            button.target = self
            button.action = #selector(run(_:))
            button.tag = i
            button.image = NSImage(systemSymbolName:["pin","square.dashed","note.text"][i], accessibilityDescription:nil)
            button.imagePosition = .imageOnly
            button.controlSize = .small
            button.isBordered = false
            button.showsBorderOnlyWhileMouseInside = true
            button.borderShape = .capsule
            button.setButtonType(.toggle)
            button.toolTip = ["Pin or release this measurement (⌥S)","Outline visible elements (X)","Add or edit a note (N)"][i]
            panel.addSubview(button)
        }
        audit.font = .systemFont(ofSize:11,weight:.medium)
        audit.contentTintColor = caption
        for field in [status,note] + labels + values {
            field.lineBreakMode = .byTruncatingTail
            panel.addSubview(field)
        }
        rulesButton.target=self
        rulesButton.action = #selector(toggleRules)
        rulesButton.font = .systemFont(ofSize:11,weight:.medium)
        rulesButton.toolTip="Show matching rules from accessible stylesheets (R)"
        rulesButton.isBordered=false
        rulesButton.imagePosition = .imageLeading
        rulesButton.contentTintColor = .controlAccentColor
        panel.addSubview(rulesButton)
        position.font = .monospacedDigitSystemFont(ofSize:11,weight:.medium)
        position.textColor=caption
        position.lineBreakMode = .byTruncatingTail
        panel.addSubview(position)
        declarations.font = .monospacedSystemFont(ofSize:11,weight:.regular)
        declarations.maximumNumberOfLines = 5
        declarations.lineBreakMode = .byWordWrapping
        panel.addSubview(declarations)
        audit.isBordered = false
        audit.alignment = .left
        audit.font = .systemFont(ofSize:11,weight:.medium)
        audit.imagePosition = .imageLeading
        audit.target = self
        audit.action = #selector(reviewFindings)
        panel.addSubview(audit)
        panel.addSubview(icon)
    }
    required init?(coder:NSCoder){ nil }
    @objc private func run(_ button:NSButton) {
        switch button.tag {
        case 0: owner?.togglePin()
        case 1: owner?.toggleOutlines()
        default: button.state = .off;owner?.annotate()
        }
    }
    @objc private func toggleRules() { owner?.toggleRules() }
    @objc private func reviewFindings() { owner?.toggleFindings() }
    @objc private func expand() { owner?.toggleDetails() }
    @objc private func send() { owner?.copyReport() }
    func update(_ ruler:DevRuler, hint:String, bounds:CGRect, selection:CGRect, pointer:CGPoint) {
        let firstLine = ruler.summary.split(separator:"\n").first.map(String.init)
        let parts = firstLine?.components(separatedBy:"   ") ?? []
        var name = parts.first ?? "Measure"
        var compact = name
        if let m = ruler.measurement {
            compact = m.name == "Rectangle" ? m.values[4].replacingOccurrences(of:" "+ruler.unit,with:"")+" × "+m.values[5] : m.name
            name = compact
        } else if parts.count > 1 {
            compact = ruler.elementSize.isEmpty ? parts[1] : ruler.elementSize
            name = parts[0]+"   "+compact
        }
        let copied = hint.hasPrefix("Copied")
        let symbol = copied ? "checkmark" : "doc.on.doc"
        if showingCheck != copied {
            showingCheck = copied
            copy.image = NSImage(systemSymbolName:symbol,accessibilityDescription:"Copy report")
            DevMotion.appear(copy)
        }
        if ruler.connected && ruler.measurement == nil { name = "Click to add points";compact = "Connect" }
        if copied { name = hint; compact = "Copied" }
        if hint == "Copy failed" { name = hint; compact = hint }
        if hint.hasPrefix("Click the second") { name = hint; compact = "Pick end" }
        let textWidth = ceil((name as NSString).size(withAttributes:[.font:status.font!]).width)
        let desired = ruler.expanded ? 404 : min(404,max(280,210 + textWidth))
        let width = min(desired,max(0,bounds.width-(bounds.width < 420 ? 32 : 56)))
        let columns = width >= 360 ? 2 : 1
        let shortcuts = width >= 280
        let element=ruler.measurement==nil
        let showRules=element && ruler.showRules
        let extra:CGFloat = (element ? 25 : 0) + (ruler.issues.isEmpty ? 0 : 22)+(ruler.note.isEmpty ? 0 : 22)
        let fullHeight = 44 + 20 + CGFloat(showRules ? 3 : 6/columns)*24 + extra
        let expanded = ruler.expanded && bounds.height >= fullHeight+68
        let height:CGFloat = expanded ? fullHeight : 44
        isHidden = width < 240 || bounds.height < height+68
        guard !isHidden else { return }
        let x = round((bounds.width-width)/2)
        let bottom = CGRect(x:x,y:bounds.height-height-14,width:width,height:height)
        let top = CGRect(x:x,y:30,width:width,height:height)
        // Move to the other edge only if it clears the target. Avoid chasing
        // the pointer across the page when inspecting a viewport-sized box.
        let focus = selection.intersection(bounds).insetBy(dx:-8,dy:-8)
        if !selection.isNull {
            if bottom.intersects(focus) && !top.intersects(focus) { dockTop = true }
            else if top.intersects(focus) && !bottom.intersects(focus) { dockTop = false }
            else if bottom.contains(pointer) && !top.contains(pointer) { dockTop = true }
            else if top.contains(pointer) && !bottom.contains(pointer) { dockTop = false }
        }
        let next = dockTop ? top : bottom
        if target != next {
            let initial = target.isEmpty
            let switched = !initial && (target.minY < 40) != dockTop
            target = next
            if !initial && !switched && DevMotion.enabled {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.2
                    context.timingFunction = CAMediaTimingFunction(controlPoints:0.2,0.88,0.2,1)
                    animator().frame = next
                }
            } else {
                frame = next
                DevMotion.appear(self,lift:dockTop ? -3 : 3)
            }
            let header = height-44
            divider.frame = CGRect(x:16,y:header,width:width-32,height:0.5)
            icon.frame = CGRect(x:14,y:header+12,width:17,height:20)
            toggle.image = NSImage(systemSymbolName:expanded ? "chevron.up" : "chevron.down",accessibilityDescription:nil)
            toggle.setAccessibilityLabel(expanded ? "Collapse details" : "Show details")
            toggle.frame = CGRect(x:width-37,y:header+7,width:30,height:30)
            copy.frame = toggle.frame.offsetBy(dx:-31,dy:0)
            var edge = copy.frame.minX
            for b in actions.reversed() {
                if shortcuts { edge -= 30 }
                b.frame = CGRect(x:edge,y:header+7,width:30,height:30)
            }
            status.frame = CGRect(x:39,y:header+13,width:edge-43,height:18)
        }
        // Compare each axis across a row. For CSS keep related properties
        // together in columns. Switching targets need not resize the panel.
        let header = height-44
        let span = floor((width-32)/CGFloat(columns))
        for i in labels.indices {
            let slot = ruler.measurement != nil && columns == 2 ? [0,3,1,4,2,5][i] : i
            let col = slot/(6/columns)
            let x = 14+CGFloat(col)*(span+8)
            let y = header-28-CGFloat(slot%(6/columns))*24
            labels[i].frame = CGRect(x:x,y:y,width:67,height:17)
            values[i].frame = CGRect(x:x+68,y:y,width:span-78,height:17)
        }
        let footer:CGFloat=9+(ruler.issues.isEmpty ? 0 : 22)+(ruler.note.isEmpty ? 0 : 22)
        position.frame=CGRect(x:14,y:footer+2,width:width-126,height:16)
        position.stringValue=ruler.position
        position.isHidden = !expanded || !element
        rulesButton.frame=CGRect(x:width-108,y:footer-1,width:96,height:22)
        rulesButton.title=showRules ? "Computed" : "CSS rules"
        rulesButton.image = NSImage(systemSymbolName:showRules ? "list.bullet" : "curlybraces",accessibilityDescription:nil)
        rulesButton.isHidden = !expanded || !element
        declarations.isHidden = !expanded || !showRules
        let rules = ruler.rules.isEmpty ? "No accessible matching rules" : ruler.rules.joined(separator:"\n")
        declarations.stringValue = rules
        declarations.toolTip = rules
        declarations.frame = CGRect(x:14,y:header-81,width:width-28,height:70)
        audit.frame = CGRect(x:14,y:9,width:width-28,height:16)
        note.frame = CGRect(x:14,y:ruler.issues.isEmpty ? 9 : 31,width:width-28,height:16)
        audit.title = ruler.issues
        audit.image = NSImage(systemSymbolName:ruler.review ? "eye.fill" : "eye",accessibilityDescription:nil)
        audit.contentTintColor = ruler.review ? .systemOrange : .secondaryLabelColor
        audit.toolTip = "Highlight possible clipping and images without alt attributes in this viewport. Intentional cropping can be fine."
        audit.isHidden = !expanded || ruler.issues.isEmpty
        for field in labels + values { field.isHidden = !expanded || showRules }
        divider.isHidden = !expanded
        let text = (name as NSString).size(withAttributes:[.font:status.font!]).width <= status.frame.width ? name : compact
        if status.stringValue != text { status.stringValue = text }
        actions[0].toolTip = ruler.kept.isEmpty ? "Pin measurement (⌥S)" : "Pin or unpin (⌥S) · \(ruler.kept.count) pinned"
        status.toolTip = (firstLine ?? name)+" · "+hint
        copy.toolTip = "Copy report (⌘C)"
        toggle.isEnabled = bounds.height >= fullHeight+68
        toggle.toolTip = "Toggle details (Space)"
        for (i, value) in values.enumerated() {
            let captions = ruler.measurement?.names ?? Self.css
            if labels[i].stringValue != captions[i] { labels[i].stringValue = captions[i] }
            let data = ruler.measurement?.values ?? ruler.properties
            let text = i < data.count ? ruler.formatCSS(data[i]) : "—"
            if value.stringValue != text {
                value.stringValue = text
                value.toolTip = text
            }
        }
        for button in actions { button.isHidden = !shortcuts }
        actions[0].isEnabled = !selection.isNull
        let pinned = ruler.kept.contains { $0.matches(selection,ruler.line,ruler.trail) }
        actions[0].state = pinned ? .on : .off
        let actionName = pinned ? "Unpin" : "Pin"
        if actions[0].title != actionName { actions[0].title = actionName }
        actions[1].state = ruler.outlining ? .on : .off
        actions[1].contentTintColor = ruler.outlining ? .controlAccentColor : .labelColor
        actions[0].contentTintColor = pinned ? .controlAccentColor : .labelColor
        actions[2].state = ruler.note.isEmpty ? .off : .on
        note.isHidden = !expanded || !shortcuts || ruler.note.isEmpty || note.frame.width < 65
        note.toolTip = ruler.note

        copy.isEnabled = !selection.isNull || !ruler.kept.isEmpty || !ruler.note.isEmpty || !ruler.issues.isEmpty || !ruler.guides.isEmpty
        if !ruler.note.isEmpty { note.stringValue = "Note   "+ruler.note }
    }
}
