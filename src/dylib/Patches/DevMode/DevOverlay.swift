import AppKit

/// The selection stays in browser chrome. No styles, handlers or elements are
/// added to the document and the highlight cannot end up in the PNG.
final class DevOverlay: NSView {
    let mode: Int
    private weak var bar: DevBar?
    private let page: RTDevPage
    private weak var prior: NSResponder?
    private var pointer = CGPoint.zero
    private var deferredCrop: CGRect?
    private var cropping = false
    private var shape = DevShape()
    private var editing = false
    private var snapping = !RTDefaults().bool(forKey:"devFreeMovement")
    private var grip: (origin:CGPoint, box:CGRect, x:Int, y:Int)?
    private var pendingGrip: (origin:CGPoint, box:CGRect, x:Int, y:Int)?
    private var alignment: Int = 0 // left, top, right, bottom
    private var confirmPending = false
    private let tools = NSGlassEffectView()
    private let captureHint=NSTextField(labelWithString:"")
    private let captureDivider=NSBox()
    private let pageActions=["Visible","Whole Page",""].map { NSButton(title:$0,target:nil,action:nil) }
    private let snapButton = NSButton()
    private let toolContent = NSView()
    private let accept = NSButton(title:"Capture",target:nil,action:nil)

    private let clearBox = NSButton()
    private let sizeField = NSTextField(labelWithString:"")
    private var replacing = false
    // Auto-Snap suggests whole elements only for new selections. After
    // release, moving and resizing always use the ruler's edge magnetism.
    private let automatic = DevCapturePreferences.automatic
    private var snapName:String { automatic ? "Auto-Snap" : "Edge Snap" }
    private var areaOnly:Bool { mode == 1 && !snapping }
    private var suggestedParent = false
    private lazy var targetKind = DevChoice([snapName,"Freehand"],symbols:["viewfinder","rectangle.dashed"]) { [weak self] i in
        guard let self else { return }
        if self.snapping != (i == 0) { self.toggleSnap() }
        self.window?.makeFirstResponder(self)
    }
    @objc private func resetSelection() {
        guard !commit else { return }
        editing = false
        replacing = false
        confirmPending = false
        alignment = 0
        pendingGrip = nil
        grip = nil
        ruler.trail=[]
        vertex=nil
        segment=nil
        measuringLine=false
        choosingEnd=false
        anchor = nil
        dragEnd = nil
        queued = false
        locked = false
        depth = 0
        copySelector = false
        suggestedParent = false
        ruler.measurement = nil
        ruler.summary = ""
        ruler.properties = []
        ruler.tick(nil)
        stopGlide()
        selection = .null
        shape = DevShape()
        label = ""
        bar?.rulerHint(mode == 2 ? "Click two points or drag a box" :
            areaOnly ? "Drag to select an area   ·   Esc to cancel" : "Click to capture   ·   Drag an area   ·   ↑ Parent")
        window?.makeFirstResponder(self)
        if !areaOnly { inspect() }
    }
    private func installTools() {
        if mode == 1 {
            snapping = true
            freehand = false
            bar?.rulerHint(automatic ? "Click an element   ·   Drag across items" : "Click an element   ·   Drag to align edges")
        }
        if mode==1 {
            captureHint.font = .systemFont(ofSize:12,weight:.medium)
            captureHint.textColor = .secondaryLabelColor
            captureDivider.boxType = .separator
            toolContent.addSubview(captureHint)
            toolContent.addSubview(captureDivider)
            for (i,b) in pageActions.enumerated() {
                b.tag=i
                b.target=self
                b.action = #selector(captureAction(_:))
                b.font = .systemFont(ofSize:12,weight:.medium)
                b.isBordered=false
                b.image=NSImage(systemSymbolName:["macwindow","doc.viewfinder","xmark"][i],accessibilityDescription:nil)
                b.symbolConfiguration = .init(pointSize:12,weight:.medium)
                b.toolTip=["Capture visible area (V)","Capture full page (F)","Cancel (Esc)"][i]
                b.setAccessibilityLabel(b.toolTip)
                toolContent.addSubview(b)
            }
        }
        targetKind.setAccessibilityLabel("Capture mode")
        targetKind.toolTip = "Switch between "+snapName+" and Freehand (S)"
        snapButton.isBordered = false
        snapButton.image = NSImage(systemSymbolName:"viewfinder",accessibilityDescription:"Snap")
        snapButton.symbolConfiguration = .init(pointSize:13,weight:.medium)
        snapButton.font = .systemFont(ofSize:12,weight:.medium)
        snapButton.imagePosition = .imageLeading
        snapButton.imageHugsTitle = true
        snapButton.target = self
        snapButton.action = #selector(toggleSnap)
        snapButton.toolTip = "Align to nearby edges (S). Hold Option while dragging to bypass."
        accept.title = mode == 1 ? "Capture" : "Done"
        accept.target = self
        accept.action = #selector(confirmBox)
        accept.bezelStyle = .glass
        accept.controlSize = .small
        accept.bezelColor = .controlAccentColor
        accept.attributedTitle = NSAttributedString(string:accept.title,attributes:[
            .foregroundColor:NSColor.white,.font:NSFont.systemFont(ofSize:12,weight:.medium)
        ])
        clearBox.image = NSImage(systemSymbolName:"xmark",accessibilityDescription:"Clear selection")
        clearBox.symbolConfiguration = .init(pointSize:11,weight:.semibold)
        clearBox.isBordered = false
        clearBox.target = self
        clearBox.action = #selector(resetSelection)
        clearBox.contentTintColor = .secondaryLabelColor
        clearBox.toolTip = "Clear selection (Delete)"
        clearBox.setAccessibilityLabel("Clear selection")
        sizeField.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
        sizeField.toolTip = "Arrow keys move the box. Option resizes. Shift adjusts by 10 pixels."
        accept.toolTip = "Confirm (Return)"
        for item in [targetKind,clearBox,sizeField,snapButton,accept] as [NSView] { toolContent.addSubview(item) }
        tools.tintColor = NSColor(name:nil) { a in
            a.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
                ? .black.withAlphaComponent(0.56) : .white.withAlphaComponent(0.58)
        }
        accept.borderShape = .capsule
        tools.contentView = toolContent
        tools.cornerRadius = DevStrip.outerRadius
        addSubview(tools)
        positionTools()
    }
    @objc private func captureAction(_ button:NSButton) {
        if button.tag==2 { cancel() }
        else { bar?.capturePage(button.tag+4) }
    }
    private func arrangeCapture() -> CGFloat {
        let inset=DevStrip.inset
        let side=DevStrip.side
        let limit=bounds.width-20
        let choice=targetKind.intrinsicContentSize.width
        captureHint.stringValue=areaOnly ? "Drag an area" : "Click an element or drag an area"
        let hintWidth=ceil(captureHint.intrinsicContentSize.width)+2
        let full=choice+243
        let showHint=full+hintWidth+18<=limit
        let iconsOnly=limit<full
        let tiny=limit<choice+119
        captureHint.isHidden = !showHint || editing
        captureDivider.isHidden = tiny || editing
        var x=inset
        if showHint {
            captureHint.frame=CGRect(x:12,y:9,width:hintWidth,height:17)
            x+=hintWidth+17
        }
        targetKind.frame=CGRect(x:x,y:inset,width:choice,height:side)
        x+=choice+6
        captureDivider.frame=CGRect(x:x,y:8,width:1,height:18)
        if !tiny {x+=6}
        for (index,b) in pageActions.enumerated() {
            b.isHidden=editing || (tiny && index != 2) || limit<choice+40
            if b.isHidden {continue}
            b.imagePosition=iconsOnly || index==2 ? .imageOnly : .imageLeading
            let width=iconsOnly || index==2 ? side : ceil((b.title as NSString).size(withAttributes:[.font:b.font!]).width)+33
            b.frame=CGRect(x:x,y:inset,width:width,height:side)
            x+=width+3
        }
        return x-3+inset
    }
    private func positionTools() {
        guard mode == 1 || mode == 2 else { return }
        let entering = tools.isHidden || accept.isHidden == editing
        tools.isHidden = hideHUD || (mode == 2 && !editing) || (!editing && dragEnd != nil)
        guard !tools.isHidden else { return }
        targetKind.isHidden = editing || mode != 1
        targetKind.select(snapping ? 0 : 1)
        let caption = mode == 1 ? (snapping ? snapName : "Freehand") : "Snap"
        if snapButton.title != caption {
            snapButton.title = caption
            let symbol = mode == 1 && !snapping ? "rectangle.dashed" : "viewfinder"
            snapButton.image = NSImage(systemSymbolName:symbol,accessibilityDescription:nil)
        }
        snapButton.contentTintColor = snapping ? .controlAccentColor : .secondaryLabelColor
        snapButton.setAccessibilityValue(snapping)
        snapButton.setAccessibilityLabel(mode == 1 ? snapName : "Snap")
        snapButton.toolTip = mode == 1 ? "Switch to "+(snapping ? "Freehand" : snapName)+" (S)" : "Snap to edges (S)"
        let sw = ceil((caption as NSString).size(withAttributes:[.font:snapButton.font!]).width)+22
        let tw = ceil((label as NSString).size(withAttributes:[.font:sizeField.font!]).width)+3
        let aw = ceil(accept.intrinsicContentSize.width)
        let base:CGFloat = aw+44
        let small = base+tw+sw+24 > bounds.width
        let fits = base+tw+24+22 <= bounds.width
        sizeField.isHidden = !editing || !fits
        sizeField.stringValue = sizeField.isHidden ? "" : label
        snapButton.isHidden = !editing
        snapButton.imagePosition = small ? .imageOnly : .imageLeading
        clearBox.isHidden = !editing
        accept.isHidden = !editing
        let height = DevStrip.height
        let inset = DevStrip.inset
        let side = DevStrip.side
        // The system primary button is a capsule. Match its outer contour
        // only while editing. The mode selector uses a smaller inner radius.
        let radius = editing ? height/2 : DevStrip.outerRadius
        if tools.cornerRadius != radius { tools.cornerRadius = radius }
        targetKind.frame = CGRect(origin:CGPoint(x:inset,y:inset),size:targetKind.intrinsicContentSize)
        clearBox.frame = CGRect(x:inset,y:inset,width:side,height:side)
        var x = clearBox.frame.maxX + 3
        if !sizeField.isHidden {
            let th = sizeField.intrinsicContentSize.height
            sizeField.frame = CGRect(x:x,y:(height-th)/2,width:tw,height:th)
            x += tw + 7
        }
        snapButton.frame = CGRect(x:x,y:inset,width:small ? side : sw,height:side)
        x = snapButton.frame.maxX + 8
        accept.frame = CGRect(x:x,y:inset,width:aw,height:side)
        let captureWidth=mode==1 ? arrangeCapture() : 0
        let w = editing ? accept.frame.maxX+inset : captureWidth
        let fallback = CGRect(x:round((bounds.width-w)/2),y:bounds.height-height-20,width:w,height:height)
        if editing && !selection.isNull {
            let focus = selection.insetBy(dx:-12,dy:-12)
            func row(_ x:CGFloat,_ y:CGFloat) -> CGRect {
                CGRect(x:min(max(8,x),bounds.width-w-8).rounded(),y:y.rounded(),width:w,height:height)
            }
            let x = selection.midX-w/2
            let y = selection.midY-height/2
            let candidates = [row(x,focus.maxY),row(x,focus.minY-height),row(focus.maxX,y),row(focus.minX-w,y),
                              fallback,row(x,32),row(x,bounds.height-54)]
            let valid = candidates.filter { bounds.contains($0) && !(hud?.target.intersects($0) ?? false) }
            let safe = valid.filter { !$0.intersects(selection.insetBy(dx:-6,dy:-6)) }
            tools.frame = safe.first ?? valid.first(where: { !$0.insetBy(dx:-9,dy:-9).contains(pointer) }) ?? fallback
        } else { tools.frame = fallback }
        if entering { DevMotion.appear(tools) }
    }
    @objc private func toggleSnap() {
        snapping.toggle()
        if mode == 2 { RTDefaults().set(!snapping,forKey:"devFreeMovement") }
        freehand = !snapping
        if mode == 1 && !editing && dragEnd == nil {
            resetSelection()
            return
        }
        if editing {
            // Keep the original marquee so switching to Freehand can undo a
            // suggestion. Handle drags and nudges already update both points.
            if mode != 1 || anchor == nil || dragEnd == nil {
                anchor = selection.origin
                dragEnd = CGPoint(x:selection.maxX,y:selection.maxY)
            }
            inspect()
        }
        positionTools()
        window?.makeFirstResponder(self)
    }
    @objc private func confirmBox() {
        guard editing, !commit else { return }
        if busy { confirmPending = true; return }
        guard !selection.isEmpty else { return }
        if mode == 1 { captureVisible(selection) }
        else {
            editing = false
            bar?.rulerHint("Measure   ·   S to toggle snap")
            grip = nil
            updateReadout()
            window?.makeFirstResponder(self)
        }
    }
    private func adjust(_ p:CGPoint) {
        guard let g = grip else { return }
        func axis(_ low:CGFloat,_ high:CGFloat,_ delta:CGFloat,_ edge:Int,_ limit:CGFloat)->(CGFloat,CGFloat) {
            if g.x == 0 && g.y == 0 {
                let shift = min(limit-high,max(-low,delta))
                return (low+shift,high+shift)
            }
            if edge < 0 { return (max(0,min(high-1,low+delta)),high) }
            if edge > 0 { return (low,min(limit,max(low+1,high+delta))) }
            return (low,high)
        }
        let x = axis(g.box.minX,g.box.maxX,p.x-g.origin.x,g.x,bounds.width)
        let y = axis(g.box.minY,g.box.maxY,p.y-g.origin.y,g.y,bounds.height)
        anchor = CGPoint(x:x.0,y:y.0)
        dragEnd = CGPoint(x:x.1,y:y.1)
        inspect()
    }
    private func drawAlignment(_ r:CGRect) {
        guard alignment != 0 else { return }
        let corners = [CGPoint(x:r.minX,y:r.maxY),r.origin,CGPoint(x:r.maxX,y:r.minY),CGPoint(x:r.maxX,y:r.maxY)]
        let path = NSBezierPath()
        for i in 0..<4 where alignment & (1 << i) != 0 {
            path.move(to:corners[i])
            path.line(to:corners[(i+1)%4])
        }
        NSColor.systemGreen.setStroke()
        path.lineWidth = 1.5
        path.stroke()
    }

    private func drawGrips(_ r:CGRect) {
        let accent = NSColor.controlAccentColor
        accent.setStroke()
        NSBezierPath(rect:r).stroke()
        drawAlignment(r)
        let xs = r.width < 26 ? [r.minX,r.maxX] : [r.minX,r.midX,r.maxX]
        let ys = r.height < 26 ? [r.minY,r.maxY] : [r.minY,r.midY,r.maxY]
        let radius = min(4,max(2,min(r.width,r.height)/4))
        for x in xs {
            for y in ys where x != r.midX || y != r.midY {
                let edge = (x == r.minX ? 1 : x == r.maxX ? 4 : 0) | (y == r.minY ? 2 : y == r.maxY ? 8 : 0)
                (alignment & edge != 0 ? NSColor.systemGreen : accent).setStroke()
                let dot = NSBezierPath(ovalIn:CGRect(x:x-radius,y:y-radius,width:radius*2,height:radius*2))
                NSColor.white.setFill()
                dot.fill()
                dot.lineWidth = 1.5
                dot.stroke()
            }
        }
    }

    private var anchor: CGPoint?
    private var selection = CGRect.null
    private var painted = CGRect.null
    private var glide: Timer?
    private var leaving = false

    // Only the preview moves. Clipboard bounds and drag endpoints stay exact.
    private func highlight(_ target: CGRect) {
        let from = painted.isNull ? selection : painted
        selection = target
        glide?.invalidate()
        glide = nil
        painted = .null
        guard !from.isNull, from != target, !commit, anchor == nil,
              target.width < bounds.width*2, target.height < bounds.height*2,
              from.height < bounds.height*2, DevMotion.enabled else { return }
        let begin = CACurrentMediaTime()
        painted = from
        let timer = Timer(timeInterval:1/90,repeats:true) { [weak self] timer in
            guard let self, self.window != nil else { timer.invalidate();return }
            let t = min(1,(CACurrentMediaTime()-begin)/0.105)
            let progress = 1-pow(1-t,3)
            func value(_ a:CGFloat,_ b:CGFloat) -> CGFloat { a+(b-a)*progress }
            self.painted = CGRect(x:value(from.minX,target.minX),y:value(from.minY,target.minY),
                                  width:value(from.width,target.width),height:value(from.height,target.height))
            self.needsDisplay = true
            if t >= 1 { self.stopGlide() }
        }
        glide = timer
        RunLoop.main.add(timer,forMode:.common)
    }
    private func stopGlide() {
        glide?.invalidate()
        glide = nil
        painted = .null
        needsDisplay = true
    }
    // Rulers are in viewport coordinates. They live only for this session.
    private let rulerMenu = NSButton()
    private var guideDrag:Int?
    private var guideBefore:DevRuler.Guide?
    private var vertex:Int?
    private var lastGap:CGFloat = -1
    private var linkedPoints:[CGPoint] {
        guard let segment else { return [] }
        return ruler.trail + [segment.0,segment.1]
    }
    private func installRulerMenu() {
        rulerMenu.isBordered = false
        rulerMenu.image = NSImage(systemSymbolName:"chevron.down",accessibilityDescription:nil)
        rulerMenu.symbolConfiguration = .init(pointSize:9,weight:.bold)
        rulerMenu.frame = CGRect(x:0,y:0,width:19,height:19)
        rulerMenu.setAccessibilityLabel("Ruler options")
        rulerMenu.toolTip = "Units, guides and layout · Drag from either ruler to add a guide"
        rulerMenu.target = self
        rulerMenu.action = #selector(showRulerOptions)
        addSubview(rulerMenu)
    }
    @objc private func showRulerOptions() {
        let menu=NSMenu()
        func add(_ label:String,_ tag:Int,_ on:Bool=false,_ key:String="") {
            let item=menu.addItem(withTitle:label,action:#selector(changeRuler(_:)),keyEquivalent:key)
            item.keyEquivalentModifierMask=[]
            item.target=self
            item.tag=tag
            item.state=on ? .on : .off
            if tag==8 { item.isEnabled = !ruler.guides.isEmpty }
        }
        menu.autoenablesItems=false
        add("Pixels",0,!ruler.rem)
        add("Rems  ·  1 rem = "+String(format:"%g",Double(ruler.rootSize))+" px",1,ruler.rem)
        menu.addItem(.separator())
        add("Connect points",2,ruler.connected,"l")
        add("Snap to edges",3,snapping,"s")
        add("8 px grid",4,ruler.grid,"g")
        add("12 columns",5,ruler.columns,"c")
        menu.addItem(.separator())
        add("Add horizontal guide",6)
        add("Add vertical guide",7)
        add("Clear guides",8)
        menu.addItem(.separator())
        add("Highlight page findings",9,ruler.review,"i")
        add("Show CSS rules",11,ruler.showRules,"r")
        add("Clear measurements",10)
        menu.popUp(positioning:nil,at:CGPoint(x:3,y:20),in:self)
    }
    @objc private func changeRuler(_ item:NSMenuItem) { rulerAction(item.tag) }
    func toggleRules() {
        ruler.showRules.toggle()
        ruler.expanded=true
        ruler.rules=[]
        updateReadout()
        if anchor==nil { inspect() }
        window?.makeFirstResponder(self)
    }
    func toggleFindings() { rulerAction(9) }
    private func rulerAction(_ tag:Int) {
        switch tag {
        case 0,1:
            ruler.rem = tag==1
            RTDefaults().set(ruler.rem,forKey:"devRulerRem")
            if let segment { measure(from:segment.0,to:segment.1,gap:lastGap) }
            else if ruler.measurement != nil { measure(from:selection.origin,to:CGPoint(x:selection.maxX,y:selection.maxY)) }
            else if !selection.isNull { inspect() }
        case 2:
            ruler.connected.toggle()
            bar?.rulerHint(ruler.connected ? "Click to add points   ·   Delete to undo   ·   Return to finish" : "Click two points or drag a box")
        case 3: toggleSnap()
        case 4: ruler.grid.toggle()
        case 5: ruler.columns.toggle()
        case 6,7:
            let vertical=tag==7
            let limit=vertical ? bounds.width : bounds.height
            var position=round(limit/2)
            while ruler.guides.contains(where:{ $0.vertical==vertical && abs($0.at-position)<5 }) { position+=16 }
            if position<limit { ruler.guides.append(.init(vertical:vertical,at:position)) }
        case 8: ruler.guides.removeAll()
        case 9: ruler.review.toggle(); if ruler.review { ruler.expanded=true }
        case 10: ruler.kept=[]; resetSelection()
        case 11: toggleRules()
        default: return
        }
        window?.makeFirstResponder(self)
        updateReadout()
    }
    private func beginGuide(_ p:CGPoint, event:NSEvent) -> Bool {
        guard mode==2, !hideHUD else { return false }
        guideBefore=nil
        if p.x<18 || p.y<18 {
            ruler.guides.append(.init(vertical:p.x<18,at:0))
            guideDrag=ruler.guides.count-1
        } else if let i=ruler.guideHit(p), !event.modifierFlags.contains(.option) {
            if event.clickCount==2 {
                ruler.guides.remove(at:i)
                needsDisplay=true
                return true
            }
            guideDrag=i
            guideBefore=ruler.guides[i]
        } else { return false }
        updateGuide(p,event:event)
        return true
    }
    private func updateGuide(_ p:CGPoint,event:NSEvent) {
        guard let index=guideDrag else { return }
        let guide=ruler.guides[index]
        let value=guide.coordinate(p)
        let step:CGFloat = ruler.grid && snapping && !event.modifierFlags.contains(.option) ? 8 : 1
        ruler.guides[index].at=(value*cssScale/step).rounded()*step/cssScale
        needsDisplay=true
    }
    private func finishGuide(_ p:CGPoint?,event:NSEvent) {
        guard let index=guideDrag else {return}
        if let p {
            updateGuide(p,event:event)
            let g=ruler.guides[index]
            if !bounds.contains(p) || g.at < 18 || g.at > (g.vertical ? bounds.width : bounds.height) {
                ruler.guides.remove(at:index)
            } else { ruler.tick(nil,pin:true) }
        } else if let guideBefore { ruler.guides[index]=guideBefore }
        else { ruler.guides.remove(at:index) }
        guideBefore=nil
        guideDrag=nil
        needsDisplay=true
    }
    private func setPath(_ points:[CGPoint]) {
        guard points.count>=2 else {resetSelection();return}
        let start=points[points.count-2],end=points[points.count-1]
        ruler.trail=Array(points.dropLast(2))
        measuringLine=true
        anchor=start
        dragEnd=end
        choosingEnd=false
        locked=true
        measure(from:start,to:end)
    }
    private func moveVertex(_ p:CGPoint) {
        guard let vertex else {return}
        var points=linkedPoints
        guard points.indices.contains(vertex) else {return}
        pointer=p
        points[vertex]=CGPoint(x:min(bounds.width,max(0,p.x)),y:min(bounds.height,max(0,p.y)))
        setPath(points)
    }

    private var ruler = DevRuler()
    private var hud: DevRulerHUD?
    private var reportPage: RTDevPage?
    private var noting = false
    private var hideHUD = false
    private var reportFeedback: Timer?
    private var outlineRequest = 0
    private let readout = DevReadout()
    private let loupe = DevLoupe()
    private var strip: DevColorStrip?
    private var locked = false, freehand = false
    private var dragEnd: CGPoint?
    private var choosingEnd = false
    private var segment: (CGPoint, CGPoint)? {
        get { ruler.line }
        set { ruler.line = newValue }
    }
    private var measuringLine = false
    private var label = "" { didSet { updateReadout() } }
    private var image: NSBitmapImageRep?
    private var swatch: NSColor?
    private var scaleKnown = false
    private var cssScale: CGFloat = 1 { didSet { scaleKnown = true } }
    private var depth = 0
    private var copySelector = false
    private var busy = false, queued = false, commit = false
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    required init?(coder: NSCoder) { nil }
    init(frame: CGRect, mode: Int, bar: DevBar, page: RTDevPage) {
        self.mode = mode
        self.page = page
        self.bar = bar
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = true
        loupe.isHidden = true
        loupe.wantsLayer = true
        loupe.layer?.shadowRadius = 9
        loupe.layer?.shadowOpacity = 0.24
        loupe.layer?.shadowOffset = CGSize(width: 0, height: -3)
        addSubview(loupe)
        addSubview(readout)
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !leaving, frame.contains(point) else { return nil }
        let p = convert(point,from:superview)
        if mode==2 && !hideHUD && rulerMenu.frame.contains(p) { return rulerMenu }
        for panel in [hud as NSView?,strip as NSView?,tools as NSView?].compactMap({ $0 }) where !panel.isHidden && panel.frame.contains(p) {
            if let hit = panel.hitTest(p) { return hit }
        }
        return self
    }
    private func updateReadout() {
        updateHUD()
        positionTools()
        if mode == 3 && hideHUD { return }
        var available = bounds
        if let hud, !hud.isHidden {
            let edge:CGFloat = 22
            let top = hud.target.minY < 40
            available.origin = CGPoint(x:edge,y:top ? hud.target.maxY : edge)
            available.size = CGSize(width:bounds.width-edge,height:(top ? bounds.maxY : hud.target.minY)-available.minY)
        }
        if let strip, !strip.isHidden {
            available.size.height = strip.frame.minY
        }
        let hideLabel = (mode <= 2 && hideHUD) || (editing && !sizeField.isHidden)
        readout.update(hideLabel ? "" : label, mode: mode, swatch: swatch, selection: selection, pointer: pointer, in: available)
        if !readout.isHidden && tools.superview != nil && !tools.isHidden && readout.frame.intersects(tools.frame) {
            let above = tools.frame.minY-40
            let below = tools.frame.maxY+8
            let y = tools.frame.midY < selection.midY ? above : below
            if y >= 0 && y+32 <= bounds.height { readout.setFrameOrigin(CGPoint(x:readout.frame.minX,y:y)) }
        }
        if let image, swatch != nil, let source = image.cgImage {
            let point = pixels(CGRect(origin: pointer, size: .zero), in: image)
            let rect = CGRect(x: readout.frame.midX-55, y: readout.frame.minY-114, width: 110, height: 110)
            loupe.isHidden = rect.minY < 2 || rect.minX < 0 || rect.maxX > bounds.maxX
            guard !loupe.isHidden else { return }
            loupe.show(source, x: min(image.pixelsWide-1,Int(point.minX)),
                       y: min(image.pixelsHigh-1,Int(point.minY)), in: rect)
        }
        needsDisplay = true
    }
    func start() {
        guard let window else { return }
        prior = window.firstResponder
        window.makeFirstResponder(self)
        NotificationCenter.default.addObserver(self, selector: #selector(cancel), name: NSWindow.didResignKeyNotification, object: window)
        if mode == 2 {
            installRulerMenu()
            let panel = DevRulerHUD()
            panel.owner = self
            hud = panel
            addSubview(panel)
            updateHUD()
            if let container = bar?.container { reportPage = RTDevPage(container:container) }
            scan(outlines:false)
        }
        pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if mode == 1 || mode == 2 { installTools() }
        if mode == 5 {
            commit = true
            evaluate("[document.documentElement.scrollWidth,document.documentElement.scrollHeight,devicePixelRatio]") { [weak self] data in
                guard let self, self.window != nil else { return }
                guard let values = data as? [Double], values.count == 3,
                      values.allSatisfy({ $0.isFinite && $0 > 0 }) else { self.finish("Page unavailable");return }
                let zoom = values[2] / (self.window?.backingScaleFactor ?? 1)
                self.captureElement(CGRect(x:0,y:self.bar?.top ?? 0,width:values[0]*zoom,height:values[1]*zoom))
            }
            return
        }
        if mode == 4 { captureVisible(bounds); return }
        if mode == 3 {
            let saved = RTDefaults().integer(forKey:"devColorFormat")
            if (1...2).contains(saved) { chooseFormat(saved) }
            let picker = DevColorStrip()
            strip = picker
            picker.owner = self
            addSubview(picker)
            snapshot { [weak self] bitmap in
                self?.image = bitmap
                self?.sample()
            }
        } else {
            if bounds.contains(pointer) { inspect() }
        }
        needsDisplay = true
    }
    func dismiss() {
        guard !leaving else { return }
        leaving = true
        reportFeedback?.invalidate()
        stopGlide()
        bar = nil
        NotificationCenter.default.removeObserver(self)
        if window?.firstResponder === self { window?.makeFirstResponder(prior) }
        guard DevMotion.enabled, window != nil else { removeFromSuperview();return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            context.timingFunction = CAMediaTimingFunction(name:.easeOut)
            animator().alphaValue = 0
        } completionHandler: { [weak self] in self?.removeFromSuperview() }
    }
    @objc private func cancel() { if !noting { bar?.stop() } }
    private func finish(_ text: String) {
        guard window != nil else { return }
        let owner = bar
        owner?.stop()
        owner?.tell(text)
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved], owner: self)
        tracking = area
        addTrackingArea(area)
    }
    override func keyDown(with event: NSEvent) {
        if commit && event.keyCode != 53 { return }
        if (mode == 1 || mode == 2) && event.keyCode == 1 && event.modifierFlags.intersection([.command,.option,.control]).isEmpty { toggleSnap(); return }
        if mode==2 {
            if guideDrag != nil {
                if event.keyCode==53 { finishGuide(nil,event:event) }
                return
            }
            if event.modifierFlags.intersection([.command,.control,.option]).isEmpty {
                switch event.keyCode {
                case 15: toggleRules();return
                case 34: toggleFindings();return
                case 37: rulerAction(2);return
                case 5: rulerAction(4);return
                case 8: rulerAction(5);return
                case 32: rulerAction(ruler.rem ? 0 : 1);return
                case 51,117:
                    if measuringLine { setPath(Array(linkedPoints.dropLast()));return }
                case 36 where ruler.connected: rulerAction(2);return
                default: break
                }
            }
        }
        if editing {
            if event.keyCode == 36 { confirmBox();return }
            if [51,117].contains(event.keyCode) { resetSelection(); return }
            if (123...126).contains(event.keyCode) {
                nudge(event)
                return
            }
        }
        if mode==1 && !editing && anchor==nil && event.modifierFlags.intersection([.command,.option,.control]).isEmpty {
            if event.keyCode==9 {bar?.capturePage(4);return}
            if event.keyCode==3 {bar?.capturePage(5);return}
        }
        if mode == 1 && event.keyCode == 4 {
            hideHUD.toggle()
            updateReadout()
            return
        }
        if mode == 3 && event.keyCode == 4 {
            hideHUD.toggle()
            strip?.isHidden = hideHUD
            if hideHUD {
                readout.isHidden = true
                loupe.isHidden = true
            }
            chooseFormat(format)
            return
        }
        if mode == 3 && event.keyCode == 48 {
            chooseFormat((format + (event.modifierFlags.contains(.shift) ? 2 : 1)) % 3)
            return
        }
        if mode == 2 {
            switch event.keyCode {
            case 4:
                hideHUD.toggle()
                updateReadout()
                bar?.rulerHint(hideHUD ? "H to show controls" : "Measure")
                return
            case 49: hideHUD = false;bar?.rulerHint(ruler.connected ? "Click to add points   ·   Delete to undo   ·   Return to finish" : "Click two points or drag a box");toggleDetails(); return
            case 7: toggleOutlines();return
            case 1 where event.modifierFlags.contains(.option): togglePin();return
            case 45: annotate();return
            case 8 where event.modifierFlags.contains(.command): copyReport();return
            default: break
            }
        }
        switch event.keyCode {
        case 53: cancel()
        case 126, 125:
            guard mode <= 2 || mode == 6, anchor == nil, !areaOnly else { return }
            depth = min(24, max(suggestedParent || depth < 0 ? -1 : 0, depth + (event.keyCode == 126 ? 1 : -1)))
            inspect()
        case 36 where (mode == 1 || mode == 6) && !selection.isNull: commit = true; inspect()
        default: break
        }
    }
    // Keyboard movement uses the displayed box synchronously. This keeps key
    // repeats precise even inside the snap threshold or on a busy page.
    private func nudge(_ event:NSEvent) {
        guard !selection.isNull, grip == nil else { return }
        let step = (event.modifierFlags.contains(.shift) ? 10.0 : 1.0) / cssScale
        let dx = event.keyCode == 123 ? -step : event.keyCode == 124 ? step : 0
        let dy = event.keyCode == 126 ? -step : event.keyCode == 125 ? step : 0
        let resize = event.modifierFlags.contains(.option)
        let box = selection
        let x = resize ? 0 : min(bounds.maxX-box.maxX,max(-box.minX,dx))
        let y = resize ? 0 : min(bounds.maxY-box.maxY,max(-box.minY,dy))
        let a = CGPoint(x:box.minX+x,y:box.minY+y)
        let b = CGPoint(x:resize ? min(bounds.maxX,max(a.x+1,box.maxX+dx)) : box.maxX+x,
                        y:resize ? min(bounds.maxY,max(a.y+1,box.maxY+dy)) : box.maxY+y)
        guard a != box.origin || b.x != box.maxX || b.y != box.maxY else { return }
        pendingGrip = nil
        anchor = a
        dragEnd = b
        freehand = true
        alignment = 0
        shape = DevShape()
        ruler.tick(nil)
        measure(from:a,to:b)
        if busy { queued = true }
    }
    override func rightMouseDown(with event: NSEvent) { cancel() }
    override func scrollWheel(with event: NSEvent) { if !editing { cancel() } }
    private var pressedPanel = false
    private func onControls(_ point:CGPoint) -> Bool {
        if tools.superview != nil && !tools.isHidden && tools.frame.contains(point) { return true }
        if let hud, !hud.isHidden, hud.frame.contains(point) { return true }
        if let strip, !strip.isHidden, strip.frame.contains(point) { return true }
        return false
    }
    // Keep a move target in the middle even on small selections.
    private func edge(_ v:CGFloat,_ a:CGFloat,_ b:CGFloat) -> Int {
        let reach = v < a || v > b ? 7 : min(7,(b-a)*0.27)
        return min(abs(v-a),abs(v-b)) > reach ? 0 : (abs(v-a)<abs(v-b) ? -1 : 1)
    }
    override func mouseMoved(with event: NSEvent) {
        if mode==2 && !hideHUD {
            let p=convert(event.locationInWindow,from:nil)
            if onControls(p) || rulerMenu.frame.contains(p) {NSCursor.arrow.set();return}
            if let i=ruler.guideHit(p), !event.modifierFlags.contains(.option) {
                (ruler.guides[i].vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set()
                return
            }
            if p.x<18 || p.y<18 {NSCursor.openHand.set();return}
            if locked && linkedPoints.contains(where:{hypot($0.x-p.x,$0.y-p.y)<7}) {NSCursor.openHand.set();return}
            NSCursor.crosshair.set()
        }
        if editing {
            let p = convert(event.locationInWindow,from:nil)
            let near = selection.insetBy(dx:-7,dy:-7).contains(p)
            let x = edge(p.x,selection.minX,selection.maxX) != 0
            let y = edge(p.y,selection.minY,selection.maxY) != 0
            if onControls(p) { NSCursor.arrow.set() }
            else if !near { NSCursor.crosshair.set() }
            else if x && y {
                let left = p.x < selection.midX
                let corner:NSCursor.FrameResizePosition = p.y < selection.midY
                    ? (left ? .topLeft : .topRight) : (left ? .bottomLeft : .bottomRight)
                NSCursor.frameResize(position:corner,directions:.all).set()
            }
            else if x { NSCursor.resizeLeftRight.set() }
            else if y { NSCursor.resizeUpDown.set() }
            else { NSCursor.openHand.set() }
            return
        }
        guard !leaving, !commit, !locked, anchor == nil || choosingEnd else { return }
        let next = convert(event.locationInWindow, from: nil)
        if next == pointer || onControls(next) { return }
        pointer = next
        if choosingEnd { dragEnd = pointer }
        if mode <= 2 || mode == 6 { depth = 0; inspect() }
        if mode == 3 { sample() }
    }
    override func mouseDown(with event: NSEvent) {
        // AppKit forwards clicks in the empty margins between controls to us.
        // Those clicks must never sample the page or finish a measurement.
        let p = convert(event.locationInWindow, from:nil)
        pressedPanel = onControls(p)
        guard !commit, !pressedPanel else { return }
        if beginGuide(p,event:event) { pressedPanel=true;return }
        stopGlide()
        pointer = p
        freehand = !snapping || event.modifierFlags.contains(.option)
        confirmPending = false
        pendingGrip = nil
        if editing && selection.insetBy(dx:-7,dy:-7).contains(p) {
            grip = (p,selection,edge(p.x,selection.minX,selection.maxX),edge(p.y,selection.minY,selection.maxY))
            return
        }
        replacing = editing
        grip = nil
        editing = false
        alignment = 0
        shape = DevShape()
        positionTools()
        if mode == 6 {
            commit = true
            inspect()
        } else if mode == 1 {
            copySelector = event.modifierFlags.contains(.option)
            anchor = pointer
            dragEnd = nil
            locked = false
        } else if mode == 2 {
            if choosingEnd {
                dragEnd = pointer
                inspect()
                return
            }
            if locked, let line=segment {
                if let index=linkedPoints.firstIndex(where:{hypot($0.x-p.x,$0.y-p.y)<7}) {
                    vertex=index
                    return
                }
                if ruler.connected || event.modifierFlags.contains(.shift) {
                    ruler.trail.append(line.0)
                    anchor=line.1
                    dragEnd=p
                    locked=false
                    choosingEnd=true
                    inspect()
                    return
                }
            }
            ruler.trail=[]
            ruler.tick(nil)
            segment = nil
            measuringLine = false
            if locked { depth = 0 }
            locked = false
            anchor = pointer
            dragEnd = nil
        } else if mode == 3 {
            commit = true
            sample()
        }
    }
    override func mouseDragged(with event: NSEvent) {
        if guideDrag != nil { updateGuide(convert(event.locationInWindow,from:nil),event:event); return }
        if vertex != nil { moveVertex(convert(event.locationInWindow,from:nil));return }
        guard !pressedPanel else { return }
        if grip != nil {
            pointer = convert(event.locationInWindow,from:nil)
            adjust(pointer)
            return
        }
        guard mode <= 2, let anchor else { return }
        pointer = convert(event.locationInWindow, from: nil)
        guard hypot(pointer.x - anchor.x, pointer.y - anchor.y) > 2 || dragEnd != nil else { return }
        var end = CGPoint(x: min(bounds.width, max(0, pointer.x)), y: min(bounds.height, max(0, pointer.y)))
        if !measuringLine {
            if end.x == anchor.x { end.x += end.x+1 <= bounds.width ? 1 : -1 }
            if end.y == anchor.y { end.y += end.y+1 <= bounds.height ? 1 : -1 }
        }
        replacing = false
        dragEnd = end
        inspect()
    }
    override func mouseUp(with event: NSEvent) {
        if guideDrag != nil { finishGuide(convert(event.locationInWindow,from:nil),event:event); pressedPanel=false;return }
        if vertex != nil {
            // A quick release can arrive after the last coalesced drag event.
            let end = convert(event.locationInWindow,from:nil)
            if end != pointer { moveVertex(end) }
            vertex=nil
            return
        }
        if pressedPanel { pressedPanel = false; return }
        guard mode <= 2, anchor != nil else { return }
        if let grip = grip {
            pointer = convert(event.locationInWindow,from:nil)
            if pointer == grip.origin && selection == grip.box { self.grip = nil; return }
            adjust(pointer)
            pendingGrip = grip
            self.grip = nil
            return
        }
        mouseDragged(with: event)
        // An outside click dismisses a box. Only a subsequent click can
        // take a screenshot or start a point-to-point measurement.
        if replacing { resetSelection(); return }
        if mode == 1 && dragEnd == nil {
            anchor = nil
            if areaOnly {
                bar?.rulerHint("Drag across the page to draw a box")
                return
            }
            commit = true
            inspect()
            return
        }
        locked = true
        editing = !measuringLine && dragEnd != nil
        updateReadout()
        if mode == 2 { ruler.tick(nil,pin:true) }
        if choosingEnd {
            choosingEnd = false
            bar?.rulerHint(ruler.connected ? "Click to add points   ·   Delete to undo   ·   Return to finish" : "Click two points or drag a box")
        } else if dragEnd == nil {
            measuringLine = true
            choosingEnd = true
            locked = false
            dragEnd = anchor
            bar?.rulerHint("Click the second point")
            inspect()
        } else {
            bar?.rulerHint("Arrows move   ·   ⌥ Arrows resize   ·   Esc to cancel")
        }
    }
    private func measure(from start: CGPoint, to end: CGPoint, gap: CGFloat = -1) {
        selection = CGRect(x: min(start.x,end.x), y: min(start.y,end.y),
                           width: abs(end.x-start.x), height: abs(end.y-start.y))
        lastGap=gap
        let dx = selection.width * cssScale, dy = selection.height * cssScale
        func px(_ number:CGFloat) -> String {
            if mode==2 { return ruler.length(number) }
            let n = (number*10).rounded()/10
            return (n == n.rounded() ? String(Int(n)) : String(format:"%.1f",n)) + " px"
        }
        let names = ["Start X","Start Y","End X","End Y",measuringLine ? "Horizontal" : "Width",measuringLine ? "Vertical" : "Height"]
        let values = [start.x*cssScale,start.y*cssScale,end.x*cssScale,end.y*cssScale,dx,dy].map(px)
        ruler.measurement = (measuringLine ? "Point to point" : "Rectangle", names, values)
        if measuringLine {
            segment = (start, end)
            let distance = hypot(dx,dy)
            if distance == 0 && choosingEnd { label = "Start"; return }
            if !ruler.trail.isEmpty {
                let points=linkedPoints
                let total=zip(points,points.dropFirst()).reduce(CGFloat.zero) { sum,pair in
                    sum+hypot(pair.0.x-pair.1.x,pair.0.y-pair.1.y)*cssScale
                }
                ruler.measurement = ("Path · "+px(total),["Points","Segments","Length","Last leg","Δx","Δy"],
                    [String(points.count),String(points.count-1),px(total),px(distance),px(dx),px(dy)])
                label = px(distance)+"   ·   Total "+px(total)
            } else {
                let delta = "Δx "+ruler.number(dx)+"   Δy "+ruler.number(dy)
                let detail = gap >= 0 ? "Gap "+px(gap) : delta
                label = px(distance)+"   ·   "+detail
            }
            return
        }
        let size = (mode==2 ? ruler.number(dx) : px(dx).replacingOccurrences(of:" px",with:""))+" × "+px(dy)
        label = mode == 1 ? size : size+"  ·  ↗ "+px(hypot(dx,dy))
    }

    // CSS pixels per AppKit point. Width ratios include scrollbar gutters
    // and rounding at fractional zoom. Use the renderer's actual scales.
    private var coordinates: String {
        """
        const v=visualViewport, k=\(window?.backingScaleFactor ?? 1)/(devicePixelRatio*v.scale);
        const ox=v.offsetLeft, oy=v.offsetTop;
        """
    }

    // Probe just across each edge too, so dragging from a gap can snap to
    // a neighbour. Each axis can align with a different box.
    private func snap(_ start: CGPoint, _ end: CGPoint) {
        busy = true
        let handle = grip ?? pendingGrip
        let moving = handle?.x == 0 && handle?.y == 0
        let script = """
        (() => {
          \(coordinates)
          \(DevShape.script)
          \(mode == 1 && automatic && !freehand && handle == nil ? DevCrop.script : "")
          const limit=6*k;
          const midX=(\(start.x)+\(end.x))*k/2+ox,midY=(\(start.y)+\(end.y))*k/2+oy;
          const center=\(freehand) ? null : document.elementFromPoint(midX,midY);
          function snap(x,y) {
            if(\(freehand)) return [x,y,-1,-1];
            x=x*k+ox; y=y*k+oy;
            let dx=limit+1,dy=limit+1;
            // Rounded corners can be outside the hit region at both ends.
            // Probe the centre ancestry as well as the two pointer locations.
            const seen=new Set();
            if(!\(measuringLine)) for(let node=center;node;node=node.parentElement || node.getRootNode().host){
              const r=node.getBoundingClientRect();
              for(const a of [r.left,r.right]) if(Math.abs(a-x)<Math.abs(dx)) dx=a-x;
              for(const b of [r.top,r.bottom]) if(Math.abs(b-y)<Math.abs(dy)) dy=b-y;
            }
            function probe(px,py,axis){
              let node=document.elementFromPoint(px,py);
              for(let n=0;node && n<24 && !seen.has(node);n++){
                if(axis===0) seen.add(node);
                const r=node.getBoundingClientRect();
                if(axis!==2) for(const a of [r.left,r.right]) if(Math.abs(a-x)<Math.abs(dx)) dx=a-x;
                if(axis!==1) for(const b of [r.top,r.bottom]) if(Math.abs(b-y)<Math.abs(dy)) dy=b-y;
                node=node.parentElement || node.getRootNode().host;
              }
            }
            for(const i of [0,-limit,limit]) for(const j of [0,-limit,limit]) probe(x+i,y+j,0);
            // A rounded card can miss both corner probes while the marquee
            // centre falls in the gutter. Follow each edge on its own axis.
            if(!\(measuringLine)){
              for(const offset of [0,-limit,limit]){
                if(dx!==0 && Math.abs(y-midY)>limit) probe(x+offset,midY,1);
                if(dy!==0 && Math.abs(x-midX)>limit) probe(midX,y+offset,2);
              }
            }
            for(const [vertical,at] of [\(ruler.guides.map { "[\($0.vertical),\($0.at)]" }.joined(separator:","))]){
              const d=at*k+(vertical ? ox-x : oy-y);
              if(vertical && Math.abs(d)<=Math.abs(dx)) dx=d;
              if(!vertical && Math.abs(d)<=Math.abs(dy)) dy=d;
            }
            const sx=Math.abs(dx)<=limit,sy=Math.abs(dy)<=limit;
            return [(x-ox+(sx?dx:0))/k,(y-oy+(sy?dy:0))/k,sx?(x+dx): -1,sy?(y+dy): -1];
          }
          const a=[\(start.x),\(start.y)], b=[\(end.x),\(end.y)];
          let gap=-1;
          if(\(measuringLine && !freehand)){
            const box=([x,y])=>document.elementFromPoint(x*k+ox,y*k+oy)?.getBoundingClientRect();
            const l=box(a), r=box(b);
            if(l && r){
              const dx=Math.max(0,l.left-r.right,r.left-l.right);
              const dy=Math.max(0,l.top-r.bottom,r.top-l.bottom);
              if(dx || dy) gap=Math.hypot(dx,dy);
            }
          }
          if(\(mode == 1 && automatic && !freehand && handle == nil)){
            const group=suggestCrop(a,b,k,ox,oy,\(bounds.width),\(bounds.height));
            if(group) return [k,...group.bounds,group.bounds[2]*k,group.bounds[3]*k,-1,15,...group.mask];
          }
          const u=snap(...a),v2=snap(...b);
          if(\(!ruler.trail.isEmpty)){ u[0]=a[0]; u[1]=a[1]; }
          const snapped=[u.slice(),v2.slice()];
          const handles=[\(handle?.x ?? -2),\(handle?.y ?? -2)];
          for(let i=0;i<2;i++){
            if(\(moving)){
              const da=u[i]-a[i],db=v2[i]-b[i];
              const shift=u[i+2]<0?db:v2[i+2]<0?da:Math.abs(da)<Math.abs(db)?da:db;
              u[i]=a[i]+shift;v2[i]=b[i]+shift;
            }else if(handles[i]!==-2){
              if(handles[i]!==-1)u[i]=a[i];
              if(handles[i]!==1){v2[i]=b[i];v2[i+2]=handles[i]===-1?u[i+2]:-1;}
            }
            if(!\(measuringLine) && (v2[i]-u[i])*(b[i]-a[i])<=0){u[i]=a[i];v2[i]=b[i];}
          }
          const limits=[\(bounds.width),\(bounds.height)];
          for(let i=0;i<2;i++){
            if(\(moving)){
              const shift=Math.max(-u[i],Math.min(0,limits[i]-v2[i]));
              u[i]+=shift;v2[i]+=shift;
            }
            u[i]=Math.min(limits[i],Math.max(0,u[i]));
            v2[i]=Math.min(limits[i],Math.max(0,v2[i]));
          }
          let corners=[];
          if(\(mode == 1 && !freehand)){
            let node=document.elementFromPoint((u[0]+v2[0])*k/2+ox,(u[1]+v2[1])*k/2+oy);
            for(;node;node=node.parentElement || node.getRootNode().host){
              const r=node.getBoundingClientRect();
              if(Math.max(Math.abs(r.left-ox-Math.min(u[0],v2[0])*k),Math.abs(r.top-oy-Math.min(u[1],v2[1])*k),
                          Math.abs(r.right-ox-Math.max(u[0],v2[0])*k),Math.abs(r.bottom-oy-Math.max(u[1],v2[1])*k))<0.51*k){
                corners=radii(node);break;
              }
            }
          }
          // Only paint the edges that actually landed on a guide. Preserve
          // their physical order when drawing from the bottom or right.
          let edges=0;
          for(let i=0;i<2;i++){
            const reversed=u[i]>v2[i];
            if(snapped[0][2+i]>=0 && Math.abs(snapped[0][i]-u[i])<0.01) edges|=1<<(i+(reversed?2:0));
            if(snapped[1][2+i]>=0 && Math.abs(snapped[1][i]-v2[i])<0.01) edges|=1<<(i+(reversed?0:2));
          }
          return [k,...u.slice(0,2),...v2,gap,edges,...corners];
        })()
        """
        evaluate(script) { [weak self] data in
            guard let self, self.ready(forDrag: true), self.dragEnd != nil, let d = data as? [Double], (9...1034).contains(d.count),
                  d.allSatisfy({ $0.isFinite && abs($0) < 1e7 }), (0.01...100).contains(d[0]) else { return }
            self.cssScale = d[0]
            self.alignment = self.freehand ? 0 : Int(d[8])
            self.shape.values = Array(d.dropFirst(9))
            if !self.locked || handle != nil {
                let edge = d[5] < 0 && d[6] < 0 ? nil : CGPoint(x:d[5],y:d[6])
                self.ruler.tick(edge)
            }
            self.measure(from: CGPoint(x: d[1], y: d[2]), to: CGPoint(x: d[3], y: d[4]), gap: d[7])
            if self.confirmPending && !self.busy { self.confirmPending = false; self.confirmBox() }
        }
    }
    private func ready(forDrag: Bool = false) -> Bool {
        busy = false
        guard !leaving, window != nil else { return false }
        if let rect = deferredCrop { deferredCrop = nil; captureVisible(rect);return false }
        if queued {
            queued = false
            inspect()
            // Display intermediate positions during motion, but never
            // commit an earlier hit or overwrite a newly pinned point.
            return busy && !commit && (!locked || grip != nil) && forDrag == (dragEnd != nil)
        }
        return true
    }
    private func evaluate(_ expression: String, _ done: @escaping ([Any]?) -> Void) {
        page.request("Runtime.evaluate", params: ["expression": expression, "returnByValue": true]) { result in
            done((result?["result"] as? [String: Any])?["value"] as? [Any])
        }
    }
    private func inspect() {
        guard bounds.width > 0 else { return }
        if busy { queued = true; return }
        if let anchor, let dragEnd {
            if freehand && scaleKnown {
                shape = DevShape()
                alignment = 0
                ruler.tick(nil)
                measure(from:anchor,to:dragEnd)
                if confirmPending { confirmPending = false; confirmBox() }
            } else { snap(anchor, dragEnd) }
            return
        }
        if areaOnly { return }
        guard bounds.contains(pointer) else { return }
        busy = true
        let script = """
        (() => {
          \(coordinates)
          const x=\(pointer.x)*k+ox, y=\(pointer.y)*k+oy;
          let el=document.elementFromPoint(x,y);
          for(let i=0; i<12 && el?.shadowRoot; i++){
            const child=el.shadowRoot.elementFromPoint(x,y);
            if(!child || child===el) break;
            el=child;
          }
          if(!el) return [];
          const hit = el;
          // A banner title is often a transparent strip over the artwork.
          // Prefer a close, painted ancestor only for wide, shallow text.
          // Down selects the original hit. Option always addresses the raw node.
          if(\(mode == 1 && !copySelector && depth >= 0)){
            const leaf=el.getBoundingClientRect(), style=getComputedStyle(el);
            const clear=s=>s.backgroundImage==='none' && s.backgroundColor==='rgba(0, 0, 0, 0)';
            if(leaf.width>=200 && leaf.width>=4*leaf.height && leaf.height<=105 && clear(style)
                && !el.closest('button,a,input,textarea,select,[role=button],[contenteditable=true]')
                && el.childElementCount<16 && el.textContent.trim()){
              let parent=el.parentElement;
              for(let i=0;i<4 && parent && parent!==document.body;i++,parent=parent.parentElement){
                const box=parent.getBoundingClientRect(), css=getComputedStyle(parent);
                if(box.width>leaf.width*2 || box.height>Math.min(540,v.height*0.85)) break;
                if(box.height<leaf.height*1.7 || box.width<leaf.width) continue;
                const art=Array.from(parent.children).slice(0,12).some(child=>{
                  if(child.contains(hit)) return false;
                  const b=child.getBoundingClientRect();
                  return b.width>=box.width*0.8 && b.height>=box.height*0.8 &&
                         (child.matches('img,picture,svg,canvas') || getComputedStyle(child).backgroundImage!=='none');
                });
                if(art || css.backgroundImage!=='none' ||
                   getComputedStyle(parent,'::before').backgroundImage!=='none'){
                  el=parent;break;
                }
              }
            }
          }
          // A heading or decorative span inside a repeated, painted card
          // usually identifies the card. Preserve direct hits on controls,
          // images and stand-alone samples, and ↓ for the exact child.
          if(\(mode == 1 && !copySelector && depth >= 0) && el===hit &&
             el.matches('h1,h2,h3,h4,h5,h6,i,[aria-hidden=true]') &&
             !el.closest('a,button,[role=button],[contenteditable=true]')){
            const card=el.closest('article,li,[role=listitem]');
            if(card && card!==el){
              const r=card.getBoundingClientRect(), css=getComputedStyle(card);
              if(r.width<=v.width*0.8 && r.height<=v.height*0.75 &&
                 (css.backgroundColor!=='rgba(0, 0, 0, 0)' || css.backgroundImage!=='none') &&
                 (card.nextElementSibling?.localName===card.localName ||
                  card.previousElementSibling?.localName===card.localName)) el=card;
            }
          }
          const promoted=el!==hit;
          for(let i=0; i<\(depth); i++){
            const parent=el.parentElement || el.getRootNode().host;
            if(!parent) break;
            el=parent;
          }
          const r=el.getBoundingClientRect();
          let selector='';
          if(\(copySelector ? "true" : "false") && el.getRootNode()===document){
            for(let node=el; node; node=node.parentElement){
              const id=node.id && '#'+CSS.escape(node.id);
              let part=CSS.escape(node.localName);
              if(id && document.querySelectorAll(id).length===1) part=id;
              else if(node.parentElement) {
                const peers=Array.from(node.parentElement.children).filter(c=>c.localName===node.localName);
                if(peers.length>1) part+=':nth-of-type('+(peers.indexOf(node)+1)+')';
              }
              selector=part+(selector?' > '+selector:'');
              if(part===id) break;
            }
            if(document.querySelector(selector)!==el) selector='';
          }
          let details = '', properties=[], rules=[];
          if(\(mode == 2)){
            const style=getComputedStyle(el);
            properties=[style.display+' · '+style.position,style.fontSize+' / '+style.lineHeight,style.padding,style.margin,style.gap,style.animationName==='none' ? style.transitionDuration : style.animationName];
            if(\(ruler.showRules && ruler.expanded)){
              // Bounded, read-only CSSOM sampling. Skip unavailable cross-origin
              // sheets and conditional groups whose applicability is unknown.
              let budget=900;
              const remember=(name,style)=>{
                const props=[], shorthands=new Set();
                // Read CSSOM shorthands first so a single declaration such
                // as padding does not consume four lines of the inspector.
                for(let i=0;i<Math.min(48,style.length) && props.length<14;i++){
                  let key=style[i];
                  const group=['background','padding','margin','border-radius','gap','font','transition','animation','flex']
                    .find(g=>key.startsWith(g+'-')||(g==='gap'&&key.endsWith('-gap'))||
                      (g==='border-radius'&&key.startsWith('border-')&&key.endsWith('-radius')));
                  if(group && style.getPropertyValue(group)){
                    if(shorthands.has(group))continue;
                    shorthands.add(group);
                    key=group;
                  }
                  const value=style.getPropertyValue(key);
                  if(!value||key==='content'||value.toLowerCase().includes('url('))continue;
                  props.push(key+': '+value.slice(0,96)+(style.getPropertyPriority(key)?' !important':''));
                }
                if(props.length)rules.unshift(name.slice(0,110)+' { '+props.join('; ')+' }');
              };
              function visit(list){
                for(let i=0;i<list.length && --budget>=0;i++){
                  const rule=list[i];
                  if(rule instanceof CSSStyleRule && el.matches(rule.selectorText))remember(rule.selectorText,rule.style);
                  if(rule instanceof CSSMediaRule && matchMedia(rule.conditionText).matches)visit(rule.cssRules);
                  if(rule instanceof CSSSupportsRule && CSS.supports(rule.conditionText))visit(rule.cssRules);
                }
              }
              const root=el.getRootNode();
              for(const sheet of [...root.styleSheets,...(root.adoptedStyleSheets||[])].slice(0,60)){
                if(budget<=0)break;
                try{if(!sheet.disabled && (!sheet.media.length||matchMedia(sheet.media.mediaText).matches))visit(sheet.cssRules);}catch{}
              }
              if(el.style)remember('Inline',el.style);
              rules=rules.slice(0,3);
            }
            const id=el.localName+(el.id?'#'+CSS.escape(el.id):'');
            const n=v=>Math.round(10*v)/10;
            details=[id.slice(0,60)+'   '+n(r.width)+' × '+n(r.height)+' px   x '+n(r.left-ox)+'   y '+n(r.top-oy),
                style.display+' · '+style.position+' · '+style.fontSize+' / '+style.lineHeight+' · '+style.color,
                'Padding '+style.padding+'   Margin '+style.margin+'   Gap '+style.gap,
                'Transform '+style.transform+'   Animation '+style.animationName+'   Transition '+style.transitionDuration].join('\\n');
          }
          if(\(mode == 6)){
            const style=getComputedStyle(el);
            const props=['font-size','font-weight','line-height','letter-spacing','font-style','text-transform','color','font-family'];
            details=props.map(key=>key+': '+style.getPropertyValue(key)+';').join('\\n');
            selector=style.fontFamily.split(',')[0].replace(/["']/g,'').slice(0,48)+'   '+style.fontSize+' / '+style.lineHeight+'   '+style.fontWeight;
          }
          \(DevShape.script)
          return [k,r.left-ox,r.top-oy,r.width,r.height,scrollX+ox,scrollY+oy,devicePixelRatio,el.localName.slice(0,24),selector.slice(0,2049),details.slice(0,8193),properties.map(s=>s.slice(0,120)),radii(el),promoted,rules];
        })()
        """
        evaluate(script) { [weak self] data in
            guard let self, self.ready() else { return }
            guard self.anchor == nil, !self.cropping, !self.areaOnly else { return }
            guard let data, data.count == 15, let dims = Array(data.prefix(8)) as? [Double],
                  dims.allSatisfy({ $0.isFinite && abs($0) < 1e8 }), dims[0] > 0,
                  dims[3] > 0, dims[4] > 0, (0.01...100).contains(dims[7]),
                  let name = data[8] as? String else {
                self.stopGlide()
                self.selection = .null
                self.ruler.position=""
                self.ruler.rules=[]
                self.ruler.summary = ""
                self.ruler.measurement = nil
                self.ruler.properties = []
                self.label = "No element here  ·  Esc to cancel"
                self.copySelector = false
                self.commit = false
                self.needsDisplay = true
                return
            }
            let scale = 1 / dims[0]
            guard (0.01...100).contains(scale) else { self.finish("Invalid page size"); return }
            self.cssScale = 1 / scale
            self.suggestedParent = data[13] as? Bool ?? false
            self.shape.values = data[12] as? [Double] ?? []
            self.highlight(CGRect(x: dims[1]*scale, y: dims[2]*scale, width: dims[3]*scale, height: dims[4]*scale))
            if self.mode == 6 {
                self.label = data[9] as? String ?? ""
                guard self.commit else { return }
                guard let css = data[10] as? String, !css.isEmpty, css.count <= 8192, self.bar?.valid == true else {
                    self.finish("Styles unavailable"); return
                }
                NSPasteboard.general.clearContents()
                guard NSPasteboard.general.setString(css, forType:.string) else { self.finish("Copy failed"); return }
                self.finish("Typography copied")
                return
            }
            if self.mode == 2 {
                self.ruler.measurement = nil
                self.ruler.summary = data[10] as? String ?? ""
                self.ruler.properties = data[11] as? [String] ?? []
                self.ruler.rules = data[14] as? [String] ?? []
                self.ruler.position="X "+self.ruler.number(dims[1])+"   Y "+self.ruler.length(dims[2])
                self.ruler.elementSize=self.ruler.number(dims[3])+" × "+self.ruler.length(dims[4])
            }
            let full = self.mode == 1 && !self.bounds.contains(self.selection) ? "  ·  Full element" : ""
            func length(_ v:Double) -> String {
                let rounded = (v*10).rounded()/10
                return rounded == rounded.rounded() ? String(Int(rounded)) : String(format:"%.1f",rounded)
            }
            let promoted = self.suggestedParent && self.depth == 0
            let card = promoted && (name == "article" || name == "li")
            let target = promoted ? (card ? "Card" : "Banner") : String(name.prefix(24))
            if self.mode==2 {
                self.label = target+"   "+self.ruler.number(dims[3])+" × "+self.ruler.length(dims[4])
                return
            }
            self.label = "\(target)   \(length(dims[3])) × \(length(dims[4])) px" + full + (promoted ? (card ? "   ↓ Original" : "   ↓ Text") : "")
            guard self.commit else { return }
            if self.copySelector {
                guard let selector = data[9] as? String, !selector.isEmpty, selector.count <= 2048, self.bar?.valid == true else {
                    self.finish("No unique selector"); return
                }
                NSPasteboard.general.clearContents()
                guard NSPasteboard.general.setString(selector, forType: .string) else { self.finish("Copy failed"); return }
                self.finish("Selector copied")
            } else if self.bounds.contains(self.selection) {
                // Document clips can reflow viewport-relative elements. Crop
                // the same rendered surface the picker and overlay use.
                self.captureVisible(self.selection)
            } else {
                let zoom = dims[7] / (self.window?.backingScaleFactor ?? 1)
                let rect = CGRect(x: (dims[1]+dims[5])*zoom, y: (dims[2]+dims[6])*zoom + (self.bar?.top ?? 0),
                                  width: dims[3]*zoom, height: dims[4]*zoom)
                self.captureElement(rect)
            }
        }
    }
    // CEF's clip is in document points and includes the native top inset.
    // Let Chromium paint the full box without scrolling or stitching frames.
    private func captureElement(_ rect: CGRect) {
        guard let window, bar?.valid == true else { cancel(); return }
        let factor = window.backingScaleFactor
        let w = rect.width * factor, h = rect.height * factor
        guard w >= 1, h >= 1, max(w,h) <= 250000 else { finish("Unsupported element size"); return }
        let scale = min(1, 16000/max(w,h), sqrt(32_000_000/(w*h)))
        let clip = ["x": rect.minX, "y": rect.minY, "width": rect.width, "height": rect.height, "scale": scale]
        label = mode == 5 ? "Capturing full page…" : "Capturing full element…"
        page.request("Page.captureScreenshot", params: ["format":"png", "clip":clip,
                     "fromSurface":true, "captureBeyondViewport":true]) { [weak self] result in
            guard let self, self.window != nil, self.bar?.valid == true else { self?.cancel(); return }
            guard let raw = result?["data"] as? String, let png = Data(base64Encoded: raw),
                  let bitmap = NSBitmapImageRep(data: png),
                  abs(CGFloat(bitmap.pixelsWide)-w*scale) <= factor,
                  abs(CGFloat(bitmap.pixelsHigh)-h*scale) <= factor else { self.finish("Capture failed"); return }
            guard let cg = bitmap.cgImage, let output = self.shape.png(cg,original:png) else { self.finish("Capture failed");return }
            self.bar?.captured(output,mode:self.mode,scaled:scale < 1)
        }
    }
    private func snapshot(_ done: @escaping (NSBitmapImageRep) -> Void) {
        page.request("Page.captureScreenshot", params: ["format":"png", "fromSurface":true]) { [weak self] result in
            guard let self, self.window != nil, self.bar?.valid == true else { self?.cancel(); return }
            guard let raw = result?["data"] as? String, let bytes = Data(base64Encoded: raw),
                  let image = NSBitmapImageRep(data: bytes) else { self.finish("Capture failed"); return }
            done(image)
        }
    }
    // CEF may include both toolbar chrome and extra rows below the visible pane.
    // Never treat the lower rows as part of the top inset.
    private func pixels(_ rect: CGRect, in bitmap: NSBitmapImageRep) -> CGRect {
        let scale = CGFloat(bitmap.pixelsWide) / bounds.width
        let top = min((bar?.top ?? 0)*scale, max(0, CGFloat(bitmap.pixelsHigh) - bounds.height * scale))
        return CGRect(x: floor(rect.minX * scale), y: floor(rect.minY * scale + top),
                      width: (rect.width * scale).rounded(), height: (rect.height * scale).rounded())
    }
    private func captureVisible(_ rect: CGRect) {
        cropping = true
        queued = false
        commit = true
        if busy { deferredCrop = rect;return }
        snapshot { [weak self] bitmap in
            guard let self else { return }
            guard let image = bitmap.cgImage?.cropping(to: self.pixels(rect, in: bitmap)),
                  let png = self.shape.png(image) else {
                self.finish("Capture failed"); return
            }
            self.bar?.captured(png,mode:self.mode,scaled:false)
        }
    }
    private var format = 0
    func chooseFormat(_ index:Int) {
        guard (0...2).contains(index) else { return }
        RTDefaults().set(index,forKey:"devColorFormat")
        format = index
        window?.makeFirstResponder(self)
        bar?.rulerHint(hideHUD ? "Click to copy · H to show" : "Click to copy " + ["HEX","RGB","HSL"][index] + "   ·   Tab to switch   ·   H to hide")
        sample()
    }
    private func showColor(_ rgb: [Int]) {
        swatch = NSColor(srgbRed: CGFloat(rgb[0])/255, green: CGFloat(rgb[1])/255, blue: CGFloat(rgb[2])/255, alpha: 1)
        if let swatch, !hideHUD { strip?.update(swatch,format:format,in:bounds) }
        switch format {
        case 1: label = "rgb(\(rgb[0]), \(rgb[1]), \(rgb[2]))"
        case 2:
            let c = rgb.map { Double($0)/255 }
            let hi = c.max()!, lo = c.min()!, d = hi-lo, l = (hi+lo)/2
            let sat = d == 0 ? 0 : d/(1-abs(2*l-1))
            let sector = hi == c[0] ? (c[1]-c[2]) : (hi == c[1] ? c[2]-c[0]+2*d : c[0]-c[1]+4*d)
            let hue = d == 0 ? 0 : (Int((60*sector/d).rounded())+360)%360
            label = String(format:"hsl(%d, %.1f%%, %.1f%%)",hue,sat*100,l*100)
        default: label = String(format: "#%02X%02X%02X", rgb[0], rgb[1], rgb[2])
        }
    }
    private func sample() {
        guard let image, bounds.contains(pointer) else { return }
        let pixel = pixels(CGRect(origin: pointer, size: .zero), in: image)
        // Preserve the PNG profile. NSBitmapImageRep.colorAt interprets P3
        // components as calibrated RGB on wide-gamut displays.
        let x = min(image.pixelsWide-1, Int(pixel.minX)), y = min(image.pixelsHigh-1, Int(pixel.minY))
        guard let cg = image.cgImage?.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = ctx.data?.assumingMemoryBound(to: UInt8.self) else { finish("Color unavailable"); return }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let rendered = (0..<3).map { Int(bytes[$0]) }
        // Keep the loupe at the pointer even while the previous sample is
        // waiting for Chromium's color-space correction.
        showColor(rendered)
        if busy { queued = true; return }
        // A round trip through 8-bit P3 can lose one unit. Prefer the original
        // CSS value only for an opaque solid fill that agrees with this pixel.
        let script = """
        (() => {
          \(coordinates)
          let el=document.elementFromPoint(\(pointer.x)*k+ox,\(pointer.y)*k+oy);
          for(let i=0; el && i<8; i++,el=el.parentElement){
            const style=getComputedStyle(el), bg=style.backgroundColor;
            if(style.backgroundImage!=='none') break;
            if(bg.startsWith('rgb(')) return bg.slice(4,-1).split(',').map(Number);
            if(bg!=='rgba(0, 0, 0, 0)') break;
          }
          return [];
        })()
        """
        busy = true
        evaluate(script) { [weak self] data in
            guard let self, self.window != nil else { return }
            self.busy = false
            if self.queued { self.queued = false; self.sample(); return }
            var rgb = rendered
            if let fill = data as? [Int], fill.count == 3, fill.allSatisfy({ (0...255).contains($0) }),
               zip(fill, rendered).allSatisfy({ abs($0 - $1) <= 1 }) { rgb = fill }
            if rgb != rendered { self.showColor(rgb) }
            guard self.commit, self.bar?.valid == true else { return }
            NSPasteboard.general.clearContents()
            guard NSPasteboard.general.setString(self.label, forType: .string) else { self.finish("Copy failed"); return }
            self.finish(self.label + " copied")
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        let box = painted.isNull ? selection : painted
        let showRuler = mode==2 && !hideHUD
        if showRuler { ruler.drawGrid(bounds:bounds,scale:cssScale) }
        defer {
            if showRuler {
                ruler.draw(bounds:bounds,selection:selection,scale:cssScale)
                ruler.drawGuides(in:bounds,scale:cssScale,moving:guideDrag)
            }
        }
        guard !selection.isNull else { return }
        if let (start,end) = segment {
            let line = NSBezierPath()
            let points=ruler.trail+[start,end]
            line.move(to: points[0])
            for p in points.dropFirst() { line.line(to:p) }
            line.lineJoinStyle = .round
            line.lineWidth = 3.5
            NSColor.white.withAlphaComponent(0.85).setStroke()
            line.stroke()
            line.lineWidth = 1.5
            NSColor.controlAccentColor.setStroke()
            line.stroke()
            for point in points {
                let dot = NSBezierPath(ovalIn: CGRect(x: point.x-4, y: point.y-4, width: 8, height: 8))
                NSColor.controlAccentColor.setFill()
                dot.fill()
                NSColor.white.setStroke()
                dot.lineWidth = 2
                dot.stroke()
            }
            return
        }
        defer {
            if editing { drawGrips(box) }
            else if dragEnd != nil { drawAlignment(box) }
        }
        if mode == 1 {
            let mask = NSBezierPath(rect: bounds)
            var transform = CGAffineTransform(translationX:box.minX,y:box.maxY).scaledBy(x:1,y:-1)
            let outline = shape.outline(box.width,box.height)?.copy(using:&transform)
            let contour = outline.map { NSBezierPath(cgPath:$0) } ?? NSBezierPath(rect:box)
            mask.append(contour)
            mask.windingRule = .evenOdd
            NSColor.black.withAlphaComponent(0.21).setFill()
            mask.fill()
            let frame = contour
            NSColor.white.withAlphaComponent(0.65).setStroke()
            frame.stroke()
            if outline != nil || editing { return }
            let corners = NSBezierPath()
            let length = min(15, min(box.width, box.height)/3)
            let radius = min(5, length/2)
            for (x, dx) in [(box.minX-1, CGFloat(1)), (box.maxX+1, -1)] {
                for (y, dy) in [(box.minY-1, CGFloat(1)), (box.maxY+1, -1)] {
                    let corner = CGPoint(x:x,y:y)
                    corners.move(to: CGPoint(x:x+length*dx,y:y))
                    corners.appendArc(from: corner, to: CGPoint(x:x,y:y+length*dy), radius: radius)
                    corners.line(to: CGPoint(x:x,y:y+length*dy))
                }
            }
            corners.lineCapStyle = .round
            corners.lineWidth = 2.5
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.6)
            shadow.shadowBlurRadius = 3
            shadow.shadowOffset = .zero
            shadow.set()
            NSColor.white.setStroke()
            corners.stroke()
        } else {
            let radius = min(5, min(box.width,box.height)/4)
            let guide = NSBezierPath(roundedRect:box,xRadius:radius,yRadius:radius)
            let accent = NSColor.controlAccentColor
            accent.withAlphaComponent(0.08).setFill()
            guide.fill()
            guide.lineWidth = 3
            NSColor.white.withAlphaComponent(0.75).setStroke()
            guide.stroke()
            guide.lineWidth = 1.4
            accent.setStroke()
            guide.stroke()
            if mode == 2 && !editing && min(box.width, box.height) > 12 {
                for x in [box.minX,box.maxX] {
                    for y in [box.minY,box.maxY] {
                        let dot = NSBezierPath(ovalIn:CGRect(x:x-3,y:y-3,width:6,height:6))
                        NSColor.white.setFill()
                        dot.fill()
                        dot.lineWidth = 1.25
                        dot.stroke()
                    }
                }
            }
        }
    }

    private func updateHUD(_ message:String? = nil) {
        guard let hud else { return }
        rulerMenu.isHidden=hideHUD
        if hideHUD { hud.isHidden = true;return }
        let hint = editing ? "Drag to move or resize" : choosingEnd ? "Click the second point" : (locked ? "Click to start again" : "Click two points or drag a box")
        hud.update(ruler,hint:message ?? (reportFeedback?.isValid == true ? "Copied measurement" : hint),bounds:bounds,selection:selection,pointer:pointer)
    }
    func toggleDetails() {
        ruler.expanded.toggle()
        if ruler.expanded && ruler.showRules && anchor==nil {inspect()}
        updateReadout()
        window?.makeFirstResponder(self)
    }
    override func performKeyEquivalent(with event:NSEvent) -> Bool {
        if mode == 2 && event.keyCode == 8 && event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            copyReport()
            return true
        }
        return super.performKeyEquivalent(with:event)
    }
    func copyReport() {
        var lines: [String] = []
        if let m = ruler.measurement {
            lines.append(m.name + "   " + label)
            lines.append(zip(m.names,m.values).map { $0+" "+$1 }.joined(separator:"   "))
            if !ruler.summary.isEmpty { lines.append("Last inspected element\n"+ruler.summary) }
        } else if !ruler.summary.isEmpty {
            if ruler.rem { lines.append(ruler.elementSize+"   "+ruler.position) }
            lines.append(ruler.summary)
        }
        if !ruler.trail.isEmpty {
            for (i,pt) in linkedPoints.enumerated() {
                lines.append("Point "+String(i+1)+"   "+ruler.length(pt.x*cssScale)+", "+ruler.length(pt.y*cssScale))
            }
        }
        for guide in ruler.guides { lines.append((guide.vertical ? "Guide X " : "Guide Y ")+ruler.length(guide.at*cssScale)) }
        if ruler.measurement == nil && ruler.showRules && ruler.expanded { lines += ruler.rules }
        lines += [ruler.issues,ruler.note]
        lines += ruler.kept.map { "Pinned: "+$0.text }
        if ruler.rem { lines.insert("1 rem = "+String(format:"%g",Double(ruler.rootSize))+" px",at:0) }
        let report = lines.filter{ !$0.isEmpty }.joined(separator:"\n")
        guard !report.isEmpty else { return }
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(report,forType:.string) else { updateHUD("Copy failed"); return }
        reportFeedback?.invalidate()
        reportFeedback = Timer.scheduledTimer(withTimeInterval:1.3,repeats:false) { [weak self] _ in self?.updateHUD() }
        updateHUD("Copied measurement")
        window?.makeFirstResponder(self)

    }
    func togglePin() {
        guard !selection.isNull else { return }
        if let i = ruler.kept.firstIndex(where: { $0.matches(selection,segment,ruler.trail) }) { ruler.kept.remove(at:i) }
        else {
            if ruler.kept.count >= 24 { ruler.kept.removeFirst() }
            ruler.kept.append(DevRuler.Pin(bounds:selection,text:label,line:segment,trail:ruler.trail))
        }
        ruler.tick(nil,pin:true)
        window?.makeFirstResponder(self)
        updateReadout()
    }
    func toggleOutlines() {
        ruler.outlining.toggle()
        window?.makeFirstResponder(self)
        if ruler.outlining { scan(outlines:true) }
        else { outlineRequest += 1; ruler.boxes = [] }
        updateReadout()
    }
    func annotate() {
        guard let window, !noting else { return }
        noting = true
        let alert = NSAlert()
        alert.messageText = "Measurement Note"
        let input = NSTextField(string:ruler.note)
        input.frame = CGRect(x:0,y:0,width:280,height:24)
        alert.accessoryView = input
        alert.addButton(withTitle:"Save")
        alert.addButton(withTitle:"Cancel")
        alert.window.initialFirstResponder = input
        alert.beginSheetModal(for:window) { [weak self] result in
            guard let self else { return }
            self.noting = false
            if result == .alertFirstButtonReturn { self.ruler.note = input.stringValue; self.ruler.expanded = true }
            self.window?.makeFirstResponder(self)
            self.updateReadout()
        }
    }
    private func scan(outlines:Bool) {
        outlineRequest += 1
        let request = outlineRequest
        // Bound page work and return geometry and counts only.
        let script = """
        (() => {
            \(coordinates)
            const nodes=document.getElementsByTagName('*'), rows=[], flags=[];
            let clipped=0, missing=0;
            for(let i=0;i<Math.min(nodes.length,2500);i++){
                const el=nodes[i],r=el.getBoundingClientRect();
                if(!r.width||!r.height||r.right<ox||r.left>ox+v.width||r.bottom<oy||r.top>oy+v.height)continue;
                const image=el.localName==='img' && !el.hasAttribute('alt');
                const style=getComputedStyle(el);
                // Ignore intentional ellipses, carousels, line clamps and subpixel rounding.
                const hidden=el.clientWidth && style.textOverflow!=='ellipsis' && style.webkitLineClamp==='none' &&
                    [...el.childNodes].some(n=>n.nodeType===3 && n.textContent.trim()) &&
                    ((el.scrollWidth-el.clientWidth>2 && ['hidden','clip'].includes(style.overflowX)) ||
                     (el.clientHeight && el.scrollHeight-el.clientHeight>2 && ['hidden','clip'].includes(style.overflowY)));
                if(image) missing++;
                if(hidden) clipped++;
                if(image || hidden) flags.push([(r.x-ox)/k,(r.y-oy)/k,r.width/k,r.height/k]);
                if(\(outlines) && rows.length<600)rows.push([(r.x-ox)/k,(r.y-oy)/k,r.width/k,r.height/k]);
            }
            return [clipped,missing,rows,flags,parseFloat(getComputedStyle(document.documentElement).fontSize),k];
        })()
        """
        reportPage?.request("Runtime.evaluate",params:["expression":script,"returnByValue":true]) { [weak self] result in
            guard let self,self.window != nil,
                  let data = (result?["result"] as? [String:Any])?["value"] as? [Any], data.count == 6,
                  let clip = data[0] as? Int, let alt = data[1] as? Int, let rects = data[2] as? [[Double]] else { return }
            if let root=data[4] as? Double, root.isFinite && root>=0.01 { self.ruler.rootSize=root }
            if let k=data[5] as? Double, (0.01...100).contains(k) { self.cssScale=k }
            self.ruler.flagged=(data[3] as? [[Double]] ?? []).compactMap { r in
                guard r.count==4,r.allSatisfy({$0.isFinite && abs($0)<1e7}) else {return nil}
                return CGRect(x:r[0],y:r[1],width:r[2],height:r[3])
            }
            let overflow = "Possible text clipping · "+String(clip)
            let missing = alt == 1 ? "1 image without alt text" : "\(alt) images without alt text"
            self.ruler.issues = [clip>0 ? overflow : "",alt>0 ? missing : ""].filter{ !$0.isEmpty }.joined(separator:"   ·   ")
            if outlines, self.ruler.outlining, request == self.outlineRequest {
                self.ruler.boxes = rects.compactMap { r in
                    guard r.count == 4,r.allSatisfy({ $0.isFinite && abs($0)<1e7 }) else { return nil }
                    return CGRect(x:r[0],y:r[1],width:r[2],height:r[3])
                }
            }
            self.needsDisplay = true
            self.updateHUD()
        }
    }
}
