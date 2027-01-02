import SwiftUI

enum DevInk: String, CaseIterable {
    case select = "cursorarrow", photo = "photo", text = "textformat", oval = "circle",
         box = "square", arrow = "arrow.up.right", pen = "scribble"
    var name: String {
        switch self {
        case .select: return "Select and move"
        case .photo: return "Add image"
        case .text: return "Add text"
        case .oval: return "Ellipse"
        case .box: return "Rectangle"
        case .arrow: return "Arrow"
        case .pen: return "Draw"
        }
    }
}

enum DevHead: String, CaseIterable { case end = "Single", both = "Double", none = "Line" }
struct DevBrush: Equatable {
    var color = Color.red
    var weight = 3.0
    var head = DevHead.end
    var dashed = false
    var filled = false
    var highlight = false
    var textSize = 18.0
    var bold = true
}

// Coordinates are relative to the captured image, independent of panel size and padding.
struct DevMark: Identifiable {
    let id = UUID()
    let tool: DevInk
    var brush: DevBrush
    var points: [CGPoint]
    var text = ""
    var image: NSImage?
    var offset = CGSize.zero

    var rect: CGRect {
        var r = CGRect.null
        for p in points { r = r.union(CGRect(origin: p, size: .zero)) }
        return r.offsetBy(dx:offset.width,dy:offset.height)
    }
    func contains(_ p:CGPoint, tolerance:CGFloat, unit:CGFloat) -> Bool {
        let margin = tolerance + brush.weight * unit * (brush.highlight && tool == .pen ? 2 : 0.5)
        guard rect.insetBy(dx:-margin,dy:-margin).contains(p) else { return false }
        guard tool == .arrow || tool == .pen else { return true }
        // A diagonal stroke shouldn't claim everything inside its bounding box.
        let x = p.x - offset.width, y = p.y - offset.height
        for (a,b) in zip(points,points.dropFirst()) {
            let dx = b.x-a.x, dy = b.y-a.y
            let projection = ((x-a.x)*dx + (y-a.y)*dy) / max(0.0001, dx*dx+dy*dy)
            let t = min(1,max(0,projection))
            if hypot(x-a.x-t*dx,y-a.y-t*dy) <= margin { return true }
        }
        return false
    }
    mutating func fitText(in size:CGSize, unit:CGFloat) {
        let font = NSFont.systemFont(ofSize:unit*brush.textSize, weight:brush.bold ? .semibold : .regular)
        let metrics = (text as NSString).size(withAttributes:[.font:font])
        let x = max(0,min(rect.minX,size.width-metrics.width))
        let y = max(0,min(rect.minY,size.height-metrics.height))
        points = [CGPoint(x:x,y:y),CGPoint(x:x+metrics.width,y:y+metrics.height)]
        offset = .zero
    }
    func draw(in ctx: inout GraphicsContext, unit: CGFloat) {
        let w:CGFloat = unit * brush.weight
        let color = brush.color
        let r = rect
        var path = Path()
        switch tool {
        case .text:
            let font = Font.system(size: max(1,unit*brush.textSize),weight:brush.bold ? .semibold : .regular)
            let origin = CGPoint(x:r.minX,y:r.minY)
            ctx.draw(Text(text).font(font).foregroundColor(.black.opacity(0.35)),
                     at:CGPoint(x:origin.x,y:origin.y+unit),anchor:.topLeading)
            ctx.draw(Text(text).font(font).foregroundColor(color),at:origin,anchor:.topLeading)
            return
        case .photo:
            if let image { ctx.draw(Image(nsImage:image),in:r) }
            return
        case .box: path.addRoundedRect(in:r,cornerSize:CGSize(width:w,height:w))
        case .oval: path.addEllipse(in:r)
        case .pen,.arrow:
            path.addLines(points.map { CGPoint(x:$0.x+offset.width,y:$0.y+offset.height) })
            if tool == .pen && brush.highlight {
                ctx.stroke(path,with:.color(color.opacity(0.36)),style:StrokeStyle(lineWidth:w*4,lineCap:.square,lineJoin:.round))
                return
            }
            if tool == .arrow, brush.head != .none, let a = points.first, let b = points.last {
                ctx.stroke(path,with:.color(color),style:StrokeStyle(lineWidth:w,lineCap:.round,dash:brush.dashed ? [w*2,w*2] : []))
                path = Path()
                let angle = atan2(a.y-b.y,a.x-b.x)
                let length = min(hypot(a.x-b.x,a.y-b.y)*0.5,w*4.5)
                for p in (brush.head == .both ? [a,b] : [b]) {
                    let theta = p == b ? angle : angle + .pi
                    let tip = CGPoint(x:p.x+offset.width,y:p.y+offset.height)
                    for d in [-0.58,0.58] {
                        path.move(to:tip)
                        path.addLine(to:CGPoint(x:tip.x+length*cos(theta+d),y:tip.y+length*sin(theta+d)))
                    }
                }
                ctx.stroke(path,with:.color(color),style:StrokeStyle(lineWidth:w,lineCap:.round))
                return
            }
        case .select: return
        }
        if brush.filled && (tool == .oval || tool == .box) { ctx.fill(path,with:.color(color.opacity(0.26))) }
        let dash = brush.dashed && tool != .pen ? [2*w,2*w] : []
        ctx.stroke(path,with:.color(color),style:StrokeStyle(lineWidth:w,lineCap:.round,lineJoin:.round,dash:dash))
    }
}

@MainActor final class DevDrawing: ObservableObject {
    let original: Data, image: NSImage, size: CGSize
    let unit: CGFloat
    @Published var marks: [DevMark] = []
    @Published var tool: DevInk = .select
    @Published var selected: UUID?
    @Published var brush = DevBrush()
    @Published var style: DevBackdrop
    @Published var framed: Bool
    struct Snapshot {
        let marks: [DevMark]
        let selected: UUID?
    }
    @Published private(set) var undo: [Snapshot] = []
    @Published private(set) var redo: [Snapshot] = []
    private var snapshot:Snapshot { Snapshot(marks:marks,selected:selected) }
    private var startingOffset: CGSize?
    private var moved = false
    private var adjustment: String?
    var selection: DevMark? { selected.flatMap { id in marks.first { $0.id == id } } }
    var activeBrush: DevBrush {
        get { selection?.brush ?? brush }
        set {
            guard let i = marks.firstIndex(where:{ $0.id == selected }) else { brush = newValue; return }
            guard marks[i].brush != newValue else { return }
            checkpoint(group: "brush")
            marks[i].brush = newValue
            if marks[i].tool == .text { marks[i].fitText(in:size,unit:unit) }
        }
    }
    func editText(_ value:String) {
        guard let i = marks.firstIndex(where:{ $0.id == selected && $0.tool == .text }), marks[i].text != value else { return }
        checkpoint(group:"text")
        marks[i].text = value
        marks[i].fitText(in:size,unit:unit)
    }
    func finishAdjustment() { adjustment = nil }
    func duplicate() {
        guard let mark = selection else { return }
        checkpoint()
        var copy = DevMark(tool:mark.tool,brush:mark.brush,points:mark.points,text:mark.text,image:mark.image,offset:mark.offset)
        let step = 12*unit
        copy.offset.width += mark.rect.maxX+step <= size.width ? step : -min(step,mark.rect.minX)
        copy.offset.height += mark.rect.maxY+step <= size.height ? step : -min(step,mark.rect.minY)
        marks.append(copy)
        selected = copy.id
    }
    init?(data: Data, style: DevBackdrop?) {
        guard let rep = NSBitmapImageRep(data:data), let cg = rep.cgImage else { return nil }
        original = data
        size = CGSize(width:cg.width,height:cg.height)
        image = NSImage(cgImage:cg,size:size)
        unit = min(4,max(0.25,min(size.width,size.height)/420))
        self.style = style ?? DevBackdrop()
        framed = style != nil
    }
    var padding: CGFloat { framed ? (min(size.width,size.height)*style.inset).rounded() : 0 }
    var output: CGSize { CGSize(width:size.width+padding*2,height:size.height+padding*2) }
    var exportScale: CGFloat { min(1,16000/max(output.width,output.height),sqrt(32_000_000/(output.width*output.height))) }
    func png() -> Data? {
        if !framed && marks.isEmpty { return original }
        let renderer = ImageRenderer(content: DevArtwork(drawing:self,editing:false).frame(width:output.width,height:output.height))
        renderer.scale = exportScale
        guard let cg = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage:cg).representation(using:.png,properties:[:])
    }
    private func checkpoint(group:String? = nil) {
        // Keep a slider drag or one text edit together in history.
        let continuous = group == "text" || NSApp.currentEvent?.type == .leftMouseDragged
        if let group, adjustment == group, continuous { return }
        adjustment = group

        if undo.count >= 60 { undo.removeFirst() }
        undo.append(snapshot)
        redo.removeAll()
    }
    private func restore(_ state:Snapshot) {
        finishAdjustment()
        marks = state.marks
        selected = state.selected
        if selected != nil { tool = .select }
    }
    func back() {
        guard let old = undo.popLast() else { return }
        redo.append(snapshot)
        restore(old)
    }
    func forward() {
        guard let next = redo.popLast() else { return }
        undo.append(snapshot)
        restore(next)
    }
    func remove() {
        guard let selected else { return }
        checkpoint()
        marks.removeAll { $0.id == selected }
        self.selected = nil
    }
    func insert(_ photo:NSImage) {
        let k = min(size.width/photo.size.width,size.height/photo.size.height)*0.48
        let dx = photo.size.width*k/2, dy = photo.size.height*k/2
        let mark = DevMark(tool:.photo,brush:brush,points:[
            CGPoint(x:size.width/2-dx,y:size.height/2-dy),CGPoint(x:size.width/2+dx,y:size.height/2+dy)],image:photo)
        checkpoint()
        marks.append(mark)
        tool = .select
        selected = mark.id
    }
    func addText(_ text:String, at p:CGPoint) {
        guard !text.isEmpty else { return }
        var mark = DevMark(tool:.text,brush:brush,points:[p],text:text)
        mark.fitText(in:size,unit:unit)
        checkpoint()
        marks.append(mark)
        tool = .select
        selected = mark.id
    }
    func drag(start:CGPoint, current:CGPoint, first:Bool, scale:CGFloat) {
        if first {
            finishAdjustment()
            startingOffset = nil
            moved = false
            if tool == .select {
                let hit = marks.last { $0.contains(start,tolerance:6/scale,unit:unit) }
                selected = hit?.id
                startingOffset = hit?.offset
            } else {
                checkpoint()
                selected = nil
                marks.append(DevMark(tool:tool,brush:brush,points:[start,current]))
            }
        }
        if tool == .select {
            if let delta = startingOffset, let i = marks.firstIndex(where: { $0.id == selected }) {
                let r = marks[i].rect.offsetBy(dx:-marks[i].offset.width,dy:-marks[i].offset.height)
                let next = CGSize(width:max(-r.minX,min(size.width-r.maxX,delta.width+current.x-start.x)),
                                  height:max(-r.minY,min(size.height-r.maxY,delta.height+current.y-start.y)))
                guard marks[i].offset != next else { return }
                if !moved { checkpoint(); moved = true }
                marks[i].offset = next
            }
        } else if !marks.isEmpty {
            let i = marks.count-1
            if tool == .pen { marks[i].points.append(current) }
            else { marks[i].points = [start,current] }
        }
    }
}

struct DevArtwork: View {
    @ObservedObject var drawing: DevDrawing
    var editing: Bool
    @DevState private var dragging = false
    @DevState private var typing = false
    @FocusState private var focused:Bool
    @DevState private var origin = CGPoint.zero
    @DevState private var text = ""
    private func commitText() {
        guard typing, !text.isEmpty else { return }
        typing = false
        drawing.addText(text,at:origin)
    }
    var body: some View {
        GeometryReader { g in
            let k = max(0.0001,g.size.width/drawing.output.width)
            let inset = k*drawing.padding
            let radius = min(inset*0.9,drawing.style.radius*k*drawing.unit)
            ZStack {
                if drawing.framed { Color.clear.background(drawing.style.paint).clipped() }
                Image(nsImage:drawing.image).resizable().interpolation(.high)
                    .overlay {
                        Canvas { context, _ in
                            context.scaleBy(x:k,y:k)
                            for mark in drawing.marks {
                                mark.draw(in:&context,unit:drawing.unit)
                                if editing && mark.id == drawing.selected {
                                    let outline = Path(roundedRect:mark.rect.insetBy(dx:-4/k,dy:-4/k),cornerRadius:5/k)
                                    context.stroke(outline,with:.color(.white.opacity(0.88)),lineWidth:2.5/k)
                                    context.stroke(outline,with:.color(.accentColor),lineWidth:1.25/k)
                                }
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius:radius,style:.continuous))
                    .overlay {
                        if drawing.framed {
                            RoundedRectangle(cornerRadius:radius,style:.continuous)
                                .strokeBorder(.white.opacity(0.6),lineWidth:k*drawing.unit)
                                .mask(Image(nsImage:drawing.image).resizable())
                        }
                    }
                    .shadow(color:.black.opacity(drawing.framed ? drawing.style.shadow : 0),radius:inset*0.42,y:inset*0.16)
                    .padding(inset)
                if drawing.framed && drawing.style.watermark { DevWatermark(inset:inset) }
            }.clipped().contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:drawing.tool == .select || drawing.tool == .text ? 0 : 1.5).onChanged { event in
                guard editing else { return }
                func point(_ p:CGPoint) -> CGPoint {
                    CGPoint(x:max(0,min(drawing.size.width,(p.x-inset)/k)),y:max(0,min(drawing.size.height,(p.y-inset)/k)))
                }
                if drawing.tool == .text { origin = point(event.startLocation);return }
                drawing.drag(start:point(event.startLocation),current:point(event.location),first:!dragging,scale:k)
                dragging = true
            }.onEnded { _ in
                dragging = false
                if editing && drawing.tool == .text { text = "";typing = true }
            })
            .popover(isPresented:$typing,attachmentAnchor:.point(UnitPoint(
                x:(origin.x*k+inset)/max(1,g.size.width),
                y:(origin.y*k+inset)/max(1,g.size.height)))) {
                HStack(spacing:8) {
                    TextField("Annotation",text:$text).textFieldStyle(.plain)
                        .frame(width:190).focused($focused)
                        .onSubmit { commitText() }
                    Button { commitText() } label: {
                        Image(systemName:"checkmark.circle.fill").font(.system(size:19))
                    }.buttonStyle(.plain).disabled(text.isEmpty).accessibilityLabel("Add text")
                }
                .padding(12).onAppear { focused = true }
                .onExitCommand { typing = false }
            }
        }
    }
}

// The command-line tools SDK provides the property wrapper without the Xcode macro plug-in.
typealias DevState<T> = SwiftUI.State<T>
