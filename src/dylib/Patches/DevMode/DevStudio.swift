import SwiftUI
import UniformTypeIdentifiers

private let studioHeaderHeight: CGFloat = 50

@MainActor final class DevStudio: NSObject, NSWindowDelegate {
    private static var open: [ObjectIdentifier:DevStudio] = [:]
    private let panel = NSPanel(contentRect:.zero,styleMask:[.titled,.closable,.resizable,.fullSizeContentView],backing:.buffered,defer:false)
    private var sharing: NSSharingServicePicker?

    static func present(png:Data, style:DevBackdrop?, window:NSWindow?, scaled:Bool, canvas:Bool = false, retake:@escaping () -> Void) {
        guard let drawing = DevDrawing(data:png,style:style) else { NSSound.beep();return }
        if canvas { drawing.style.inset = 0.18 }
        let owner = DevStudio()
        open[ObjectIdentifier(owner)] = owner
        let panel = owner.panel
        panel.isReleasedWhenClosed = false
        panel.delegate = owner
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.title = "Capture"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = DevMotion.enabled ? .documentWindow : .none
        panel.contentView = NSHostingView(rootView: DevReview(drawing:drawing,scaled:scaled,owner:owner,retake:retake,canvas:canvas))
        let screen = window?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? CGRect(x:0,y:0,width:960,height:720)
        let aspect = drawing.output.width / max(1,drawing.output.height)
        let ideal = min(1080,max(760,drawing.output.width*0.61+124))
        let w = min(screen.width-24, ideal)
        let h = min(screen.height-32,max(aspect > 3.9 ? 242 : 478,
                    min((w-110)/aspect + 132, screen.height*0.83)))
        panel.contentMinSize = NSSize(width: min(w,612),height: min(h,270))
        let base = window?.frame ?? screen
        let rect = CGRect(x:base.midX-w/2,y:base.midY-h/2,width:w,height:h)
        panel.setFrame(panel.constrainFrameRect(rect,to:window?.screen),display:true)
        panel.makeKeyAndOrderFront(nil)
        owner.alignWindowControls()
    }

    // Full-size content keeps the native buttons in a shorter, transparent
    // title bar. AppKit lays them out again on resize and appearance changes.
    func windowDidBecomeKey(_ notification: Notification) { alignWindowControls() }
    func windowDidResize(_ notification: Notification) {
        // AppKit finishes its title bar layout after the resize notification.
        guard !alignmentPending else { return }
        alignmentPending = true
        DispatchQueue.main.async { [weak self] in
            self?.alignmentPending = false
            self?.alignWindowControls()
        }
    }
    private var alignmentPending = false
    private func alignWindowControls() {
        guard panel.isVisible, !panel.styleMask.contains(.fullScreen) else { return }
        let center = panel.frame.height - studioHeaderHeight / 2
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = panel.standardWindowButton(kind), let bar = button.superview else { continue }
            let y = bar.convert(NSPoint(x: 0, y: center), from: nil).y - button.frame.height / 2
            guard y >= bar.bounds.minY, y + button.frame.height <= bar.bounds.maxY,
                  abs(y - button.frame.minY) > 0.25 else { continue }
            button.setFrameOrigin(NSPoint(x: button.frame.minX, y: y))
        }
    }
    func accommodateInspector() {
        guard let screen = panel.screen, panel.frame.height < 462 else { return }
        let height = min(480,screen.visibleFrame.height-24)
        guard height > panel.frame.height else { return }
        let rect = panel.frame.insetBy(dx:0,dy:(panel.frame.height-height)/2)
        panel.setFrame(panel.constrainFrameRect(rect,to:screen),display:true,animate:DevMotion.enabled)
    }
    func close() { panel.close() }
    func windowWillClose(_ notification:Notification) {
        panel.contentView = nil
        Self.open.removeValue(forKey:ObjectIdentifier(self))
    }
    func share(_ data:Data) {
        guard let view = panel.contentView, let image = NSImage(data:data) else { return }
        sharing = NSSharingServicePicker(items:[image])
        sharing?.show(relativeTo:CGRect(x:view.bounds.width-182,y:view.isFlipped ? 44 : view.bounds.height-44,width:22,height:22),of:view,preferredEdge:.maxY)
    }
    func save(_ data:Data) {
        let chooser = NSSavePanel()
        chooser.allowedContentTypes = [.png]
        chooser.nameFieldStringValue = "Capture.png"
        chooser.beginSheetModal(for:panel) { [weak self] result in
            guard result == .OK, let url = chooser.url else { return }
            do { try data.write(to:url,options:.atomic);self?.close() }
            catch { NSApp.presentError(error) }
        }
    }
}

private struct DevReview: View {
    @ObservedObject var drawing: DevDrawing
    let scaled: Bool
    let owner: DevStudio
    let retake: () -> Void
    @Environment(\.accessibilityReduceMotion) var reduced
    @DevState private var zoom:CGFloat = 1
    @Environment(\.colorScheme) private var scheme
    @FocusState private var editingText:Bool
    private enum Inspector { case brush, backdrop }
    @DevState private var inspector: Inspector?
    private func toggle(_ panel: Inspector) {
        drawing.finishAdjustment()
        if inspector == nil { owner.accommodateInspector() }
        withAnimation(animation) { inspector = inspector == panel ? nil : panel }
    }
    @DevState private var failed = false
    @DevState private var copied = false
    @DevState private var copyCount = 0
    @DevState var canvas = false
    private var tool: DevInk { drawing.selection?.tool ?? drawing.tool }
    private var inspectorTitle: String {
        if drawing.selection != nil {
            switch tool {
            case .text: return "Text"
            case .photo: return "Image"
            case .pen: return "Stroke"
            default: return tool.name
            }
        }
        return tool == .select ? "Ink" : tool.name
    }
    private var animation: Animation? { reduced ? nil : .easeOut(duration:0.18) }
    private func export(_ action:(Data)->Void) {
        guard let png = drawing.png() else { failed = true; return }
        action(png)
    }
    private func copy() {
        export { data in
            NSPasteboard.general.clearContents()
            guard NSPasteboard.general.setData(data,forType:.png) else { failed = true;return }
            copyCount &+= 1
            withAnimation(animation) { copied = true }
        }
    }
    var body: some View {
        GeometryReader { space in
            let compact = space.size.height < 426
            let inspectorWidth = min(264,max(228,space.size.width * 0.32))
            VStack(spacing:0) {
                header
                Divider()
                HStack(spacing:0) {
                    if !compact {
                        toolShelf(vertical:true)
                        Divider()
                    }
                    VStack(spacing:0) {
                        stage
                        if !compact {
                            Divider()
                            status
                        }
                    }
                    if let inspector {
                        Divider()
                        settings(inspector)
                            .frame(width:inspectorWidth)
                            .transition(.opacity.combined(with:.move(edge:.trailing)))
                    }
                }.clipped()
                if compact {
                    Divider()
                    toolShelf(vertical:false)
                }
            }
            .frame(width:space.size.width,height:space.size.height)
            .background(Color(nsColor:.windowBackgroundColor))
        }
        .ignoresSafeArea()
        .onChange(of:drawing.selected) {
            if drawing.selection?.tool == .text && inspector != .brush { toggle(.brush) }
        }
        .onExitCommand {
            if editingText { editingText = false }
            else if let inspector { toggle(inspector) }
            else if drawing.selected != nil { drawing.selected = nil }
            else if drawing.tool != .select { withAnimation(animation) { drawing.tool = .select } }
            else { owner.close() }
        }
        .onChange(of:drawing.marks.map(\.brush)) { copied = false }
        .onChange(of:drawing.marks.map(\.text)) { copied = false }
        .onChange(of:drawing.marks.map(\.id)) { copied = false }
        .onChange(of:drawing.marks.map(\.offset)) { copied = false }
        .onChange(of:drawing.style.solid) { copied = false }
        .onChange(of:drawing.style.customStart) { copied = false }
        .onChange(of:drawing.style.customEnd) { copied = false }
        .onChange(of:drawing.style.hue) { copied = false }
        .onChange(of:drawing.style.kind) { copied = false }
        .onChange(of:drawing.style.photo) { copied = false }
        .onChange(of:drawing.style.inset) { copied = false }
        .onChange(of:drawing.style.radius) { copied = false }
        .onChange(of:drawing.style.watermark) { copied = false }
        .onChange(of:drawing.style.shadow) { copied = false }
        .onChange(of:drawing.framed) { copied = false }
        .task(id:copyCount) {
            guard copied else { return }
            do { try await Task.sleep(for:.seconds(1.5)) } catch { return }
            withAnimation(animation) { copied = false }
        }
        .alert("Couldn’t export the capture",isPresented:$failed) { Button("OK") {} }
    }
    private var stage: some View {
        GeometryReader { area in
            let size = drawing.output
            let fit = max(0.001,min((area.size.width-48)/size.width,(area.size.height-44)/size.height))
            let k = fit * zoom
            ZStack {
                Color(nsColor:scheme == .dark ? NSColor(white:0.105,alpha:1) : NSColor(white:0.922,alpha:1))
                // Quiet registration dots make transparent edges and the extent
                // of a white capture legible. They are never part of DevArtwork.
                Canvas { context, size in
                    var dots = Path()
                    for x in stride(from:9.0,to:size.width,by:18) {
                        for y in stride(from:9.0,to:size.height,by:18) {
                            dots.addEllipse(in:CGRect(x:x,y:y,width:1.3,height:1.3))
                        }
                    }
                    context.fill(dots,with:.color(.primary.opacity(0.115)))
                }.allowsHitTesting(false)
                ScrollView([.horizontal,.vertical]) {
                    DevArtwork(drawing:drawing,editing:true)
                        .frame(width:size.width*k,height:size.height*k)
                        .shadow(color:.black.opacity(scheme == .dark ? 0.36 : 0.14),radius:10,y:5)
                        .shadow(color:.black.opacity(0.12),radius:1,y:0.5)
                        .padding(.horizontal,24).padding(.vertical,22)
                        .frame(minWidth:area.size.width,minHeight:area.size.height)
                }
                .scrollDisabled(zoom == 1)
                .defaultScrollAnchor(.center,for:.alignment)
                .defaultScrollAnchor(.center,for:.sizeChanges)
                .animation(animation,value:zoom)
                .animation(animation,value:drawing.framed)
            }
        }.clipped()
    }
    private var guidance:String {
        if drawing.selected != nil { return "Drag to move   ·   Delete to remove" }
        switch drawing.tool {
        case .select: return drawing.marks.isEmpty ? "Choose a tool to annotate" : "Select a mark to edit it"
        case .text: return "Click where the text should start"
        case .pen: return drawing.activeBrush.highlight ? "Drag to highlight" : "Drag to draw"
        case .arrow: return "Drag from tail to tip"
        case .oval, .box: return "Drag to draw a shape"
        case .photo: return "Choose an image"
        }
    }
    private var status: some View {
        HStack(spacing:8) {
            Text(guidance).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength:4)
            zoomTools
        }.font(.system(size:11.5,weight:.medium)).padding(.horizontal,12).frame(height:36)
    }
    private var zoomTools: some View {
        HStack(spacing:0) {
            Button { zoom = max(1,zoom/1.5) } label: { glyph("minus",size:11) }
                .disabled(zoom<=1).keyboardShortcut("-").help("Zoom out")
            Button { zoom = 1 } label: {
                Text(zoom == 1 ? "Fit" : String(format:"%.2g×",Double(zoom)))
                    .font(.system(size:12,weight:.medium)).monospacedDigit().frame(width:42,height:26)
            }.keyboardShortcut("0").help("Fit image")
            Button { zoom = min(12,zoom*1.5) } label: { glyph("plus",size:11) }
                .disabled(zoom>=12).keyboardShortcut("=").help("Zoom in")
        }.buttonStyle(DevInkButton())
    }
    private func settings(_ section:Inspector) -> some View {
        VStack(spacing:0) {
            HStack {
                Text(section == .backdrop ? "Background" : inspectorTitle)
                    .font(.system(size:14,weight:.semibold))
                Spacer()
                Button { toggle(section) } label: {
                    Image(systemName:"xmark").font(.system(size:11,weight:.semibold))
                        .frame(width:24,height:24).background(.primary.opacity(0.07),in:Circle())
                }.buttonStyle(.plain).help("Close inspector")
            }.padding(.horizontal,16).padding(.vertical,12)
            Divider().padding(.horizontal,16)
            ViewThatFits(in:.vertical) {
                inspectorBody(section).fixedSize(horizontal:false,vertical:true)
                ScrollView { inspectorBody(section) }.scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(maxHeight:.infinity,alignment:.top)
        .background(.primary.opacity(0.018))
        .animation(animation,value:tool)
        .animation(animation,value:drawing.framed)
    }
    private func inspectorBody(_ section:Inspector) -> some View {
        VStack(alignment:.leading,spacing:16) {
            if section == .backdrop {
                HStack {
                    Text("Portrait frame")
                    Spacer()
                    Toggle("Portrait frame",isOn:$drawing.framed).toggleStyle(.switch).labelsHidden()
                }
                HStack(spacing:8) {
                    ForEach([0.61,0.78,0.96,0.07,0.41],id:\.self) { hue in
                        let preset = DevBackdrop(hue:hue)
                        Button {
                            drawing.style.kind = .gradient
                            drawing.style.hue = hue
                            drawing.style.customStart = nil
                            drawing.style.customEnd = nil
                            drawing.framed = true
                        } label: {
                            RoundedRectangle(cornerRadius:9)
                                .fill(.clear).frame(height:34)
                                .background(preset.paint).clipShape(RoundedRectangle(cornerRadius:9))
                                .overlay {
                                    if drawing.framed && drawing.style.kind == .gradient && drawing.style.isPreset && drawing.style.hue == hue {
                                        Image(systemName:"checkmark").fontWeight(.semibold).foregroundStyle(.white)
                                    }
                                }
                        }.buttonStyle(.plain).help("Apply gradient")
                    }
                }
                if drawing.framed {
                    Divider()
                    DevBackdropControls(style:$drawing.style)
                    Toggle("Radian watermark",isOn:$drawing.style.watermark).toggleStyle(.switch).controlSize(.small)
                }
            } else {
                if drawing.selection?.tool == .text {
                    TextField("Annotation", text:Binding(
                        get:{ drawing.selection?.text ?? "" }, set:{ drawing.editText($0) }))
                        .textFieldStyle(.roundedBorder).focused($editingText).onSubmit { drawing.finishAdjustment(); editingText = false }
                }
                if tool != .photo {
                    DevBrushPicker(brush:$drawing.activeBrush,tool:tool)
                }
                if drawing.selected != nil {
                    Divider()
                    Button { drawing.duplicate() } label: {
                        Label("Duplicate",systemImage:"plus.square.on.square").frame(maxWidth:.infinity)
                    }.buttonStyle(.plain).keyboardShortcut("d")
                    Button(role:.destructive) { drawing.remove() } label: {
                        Label("Delete",systemImage:"trash").frame(maxWidth:.infinity)
                    }.buttonStyle(.plain)
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading).padding(16)
    }
    private func glyph(_ name:String,size:CGFloat = 14) -> some View {
        Image(systemName:name).font(.system(size:size,weight:.medium)).frame(width:30,height:30)
    }
    private var header: some View {
        let size = drawing.output
        let k = drawing.exportScale
        return HStack(spacing:5) {
            VStack(alignment:.leading,spacing:1) {
                Text(canvas ? "Canvas" : "Capture").font(.system(size:13,weight:.semibold))
                Text("\(Int((size.width*k).rounded())) × \(Int((size.height*k).rounded())) px" + (scaled || k < 1 ? " · Scaled" : ""))
                    .font(.system(size:11,weight:.regular)).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(1).help("PNG dimensions")
            }.layoutPriority(1)
            Spacer(minLength:4)
            Button { drawing.back() } label: { glyph("arrow.uturn.backward") }
                .disabled(drawing.undo.isEmpty).keyboardShortcut("z").help("Undo").accessibilityLabel("Undo")
            Button { drawing.forward() } label: { glyph("arrow.uturn.forward") }
                .disabled(drawing.redo.isEmpty).keyboardShortcut("z",modifiers:[.command,.shift]).help("Redo").accessibilityLabel("Redo")
            Button { drawing.remove() } label: { glyph("trash") }
                .disabled(drawing.selected == nil || editingText).keyboardShortcut(.delete,modifiers:[]).help("Delete selection").accessibilityLabel("Delete selection")
            Divider().frame(height:17).padding(.horizontal,4)
            Button { owner.close(); DispatchQueue.main.async { retake() } } label: { glyph("arrow.counterclockwise") }
                .keyboardShortcut("r").help("Retake").accessibilityLabel("Retake")
            Button {
                export { DevStudio.present(png:$0,style:DevBackdrop(),window:NSApp.keyWindow,scaled:false,canvas:true,retake:retake) }
            } label: { glyph("plus.rectangle.on.rectangle") }.help("New canvas from this image").accessibilityLabel("New canvas")
            Button { export(owner.share) } label: { glyph("square.and.arrow.up") }.help("Share").accessibilityLabel("Share")
            Button { export(owner.save) } label: { glyph("arrow.down.to.line") }
                .keyboardShortcut("s").help("Save PNG…").accessibilityLabel("Save PNG")
            Button { copy() } label: {
                HStack(spacing:6) {
                    Image(systemName:copied ? "checkmark" : "doc.on.doc")
                    Text(copied ? "Copied" : "Copy")
                }
                .font(.system(size:13,weight:.medium))
                .fixedSize().frame(width:72,height:18)
                .contentTransition(.opacity)
            }.controlSize(.large).buttonStyle(.glassProminent)
                .keyboardShortcut("c").disabled(editingText).padding(.leading,4).help("Copy PNG")
        }.buttonStyle(DevInkButton()).padding(.leading,82).padding(.trailing,10).frame(height:studioHeaderHeight)
    }

    private func choose(_ item:DevInk) {
        drawing.finishAdjustment()
        if item == .photo {
            if let image = DevBackdrop.chooseImage() { drawing.insert(image) }
            return
        }
        if drawing.tool == item && item != .select { toggle(.brush);return }
        withAnimation(animation) {
            drawing.selected = nil
            drawing.tool = item
            if inspector == .brush && item == .select { inspector = nil }
            if inspector == .backdrop { inspector = nil }
        }
    }
    private var inkTools: some View {
        ForEach([DevInk.select,.arrow,.box,.oval,.pen,.text,.photo],id:\.self) { item in
            Button { choose(item) } label: {
                glyph(item == .photo ? "photo.badge.plus" : item.rawValue,size:15)
                    .frame(width:34,height:34)
                    .foregroundStyle(drawing.tool == item ? Color.primary : .secondary)
                    .background(.primary.opacity(drawing.tool == item ? 0.115 : 0),in:RoundedRectangle(cornerRadius:9))
            }.help(item.name).accessibilityLabel(item.name)
                .accessibilityAddTraits(drawing.tool == item ? .isSelected : [])
        }
    }
    private func toolShelf(vertical:Bool) -> some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing:4)) : AnyLayout(HStackLayout(spacing:4))
        return layout {
            inkTools
            Rectangle().fill(.primary.opacity(0.14)).frame(width:vertical ? 23 : 1,height:vertical ? 1 : 23).padding(4)
            Button { toggle(.brush) } label: {
                Circle().fill(drawing.activeBrush.color).frame(width:15,height:15)
                    .overlay(Circle().strokeBorder(.primary.opacity(0.18)))
                    .overlay(Circle().strokeBorder(.primary.opacity(inspector == .brush ? 0.68 : 0.2),lineWidth:1.25).padding(-3))
                    .frame(width:34,height:34)
            }.help("Color and style").accessibilityLabel("Color and style")
            Button { toggle(.backdrop) } label: {
                glyph("photo.on.rectangle",size:15).frame(width:34,height:34)
                    .background(.primary.opacity(inspector == .backdrop ? 0.11 : 0),in:RoundedRectangle(cornerRadius:9))
            }.help("Background").accessibilityLabel("Background")
            if !vertical { Spacer(minLength:2);zoomTools }
            else { Spacer(minLength:0) }
        }
        .buttonStyle(DevInkButton())
        .padding(vertical ? 9 : 7)
        .frame(width:vertical ? 52 : nil,height:vertical ? nil : 48)
        .animation(animation,value:drawing.tool)
    }
}

private struct DevBrushPicker: View {
    @Binding var brush:DevBrush
    let tool:DevInk
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("Color").fontWeight(.medium)
                Spacer()
                ColorPicker("Custom color",selection:$brush.color,supportsOpacity:false).labelsHidden()
            }
            HStack(spacing:0) {
                ForEach([Color.red,.orange,.yellow,.green,.blue,.purple,.black,.white],id:\.self) { color in
                    Button { brush.color = color } label: {
                        Circle().fill(color).overlay(Circle().strokeBorder(.primary.opacity(0.16)))
                            .frame(width:20,height:20)
                            .overlay(Circle().stroke(Color.primary,lineWidth:brush.color == color ? 1.5 : 0).padding(-2))
                    }.buttonStyle(.plain).frame(maxWidth:.infinity).accessibilityLabel(Text(color.description))
                }
            }
            Divider()
            if tool == .arrow {
                Text("Arrowheads")
                DevOptions("Arrowheads",values:DevHead.allCases,selection:$brush.head)
            }
            if tool == .text {
                adjustment("Text size",$brush.textSize,10...48,step:1)
                option("Bold",$brush.bold)
            } else {
                adjustment("Line width",$brush.weight,1...10,step:0.5)
                if tool == .pen { option("Highlighter",$brush.highlight) }
                if [.box,.oval,.arrow].contains(tool) {
                    option("Dashed line",$brush.dashed)
                    if tool != .arrow { option("Fill shape",$brush.filled) }
                }
            }
        }.toggleStyle(.switch).controlSize(.regular)
    }
    private func option(_ name:String,_ enabled:Binding<Bool>) -> some View {
        HStack {
            Text(name)
            Spacer()
            Toggle(name,isOn:enabled).labelsHidden().toggleStyle(.switch)
        }
    }
    private func adjustment(_ title:String,_ number:Binding<Double>,_ limits:ClosedRange<Double>,step:Double) -> some View {
        VStack(spacing:6) {
            HStack {
                Text(title)
                Spacer()
                Text(number.wrappedValue,format:.number.precision(.fractionLength(0...1)))
                    .foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value:number,in:limits,step:step).accessibilityLabel(title)
        }
    }
}

private struct DevInkButton: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) var reduced
    @Environment(\.isEnabled) var enabled
    @DevState private var hover = false
    func makeBody(configuration:Configuration) -> some View {
        configuration.label
            .contentShape(RoundedRectangle(cornerRadius:9))
            .opacity(!enabled ? 0.32 : (configuration.isPressed ? 0.55 : 1))
            .background(.primary.opacity(configuration.isPressed ? 0.11 : (hover ? 0.065 : 0)),in:RoundedRectangle(cornerRadius:9))
            .onHover { hover = enabled && $0 }
            .animation(reduced ? nil : .easeOut(duration:0.1),value:hover)
            .animation(reduced ? nil : .easeOut(duration:0.12),value:configuration.isPressed)
    }
}
