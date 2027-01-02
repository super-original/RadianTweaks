import SwiftUI
import UniformTypeIdentifiers

struct DevBackdrop {
    enum Kind: String, CaseIterable { case gradient = "Gradient", solid = "Solid", image = "Photo" }
    var kind = Kind.gradient
    var hue = 0.61
    var solid = DevTone(hue:0.61, saturation:0.32, brightness:0.98)
    var customStart: DevTone?
    var customEnd: DevTone?
    var start: DevTone {
        get { customStart ?? DevTone(hue:hue,saturation:0.30,brightness:1) }
        set { if newValue != start { customStart = newValue } }
    }
    var end: DevTone {
        get { customEnd ?? DevTone(hue:(hue+0.115).truncatingRemainder(dividingBy:1),saturation:0.76,brightness:0.61) }
        set { if newValue != end { customEnd = newValue } }
    }
    var isPreset: Bool { customStart == nil && customEnd == nil }
    var gradientColors: [Color] {
        // Preserve the original three-stop presets until an endpoint is edited.
        isPreset ? [start.color,Color(hue:hue,saturation:0.72,brightness:0.94),end.color] : [start.color,end.color]
    }
    var photo: NSImage?
    var inset = 0.075
    var radius = 16.0
    var shadow = 0.32
    var watermark = false

    @ViewBuilder var paint: some View {
        switch kind {
        case .image:
            if let photo { Image(nsImage: photo).resizable().scaledToFill() }
        case .solid: solid.color
        case .gradient:
            LinearGradient(colors:gradientColors,
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    @MainActor static func chooseImage() -> NSImage? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let image = NSImage(contentsOf: url),
              image.isValid, image.size.width > 0, image.size.height > 0 else { return nil }
        return image
    }
}

/// Share AppKit's pointer tracking between the floating tools and inspectors.
/// SwiftUI owns the actual value, including cancellation of the photo picker.
struct DevOptions<Value: RawRepresentable & Equatable>: View where Value.RawValue == String {
    let title: String
    let values: [Value]
    let symbols: [String]
    @Binding var selection: Value

    init(_ title:String, values:[Value], symbols:[String] = [], selection:Binding<Value>) {
        self.title = title
        self.values = values
        self.symbols = symbols
        _selection = selection
    }

    var body: some View {
        Strip(options:self)
            .frame(maxWidth:.infinity).frame(height:26).padding(3)
            .background(Color(nsColor:.labelColor).opacity(0.055),in:RoundedRectangle(cornerRadius:11))
    }

    private struct Strip: NSViewRepresentable {
        let options: DevOptions
        func makeNSView(context:Context) -> DevChoice {
            let view = DevChoice(options.values.map(\.rawValue),symbols:options.symbols,equalWidths:true) { _ in }
            view.setAccessibilityLabel(options.title)
            return view
        }
        func updateNSView(_ view:DevChoice, context:Context) {
            view.changed = { [weak view, options] index in
                let value = options.values[index]
                options.selection = value
                if options.selection != value { view?.restoreSelection() }
            }
            if let index = options.values.firstIndex(of:options.selection) { view.select(index) }
        }
        func sizeThatFits(_ proposal:ProposedViewSize, nsView:DevChoice, context:Context) -> CGSize? {
            CGSize(width:proposal.width ?? nsView.intrinsicContentSize.width,height:DevStrip.side)
        }
    }
}

/// Keep the hue when a color is temporarily grey or black.
struct DevTone: Equatable {
    var hue: Double
    var saturation: Double
    var brightness: Double
    var color: Color { Color(hue:hue, saturation:saturation, brightness:brightness) }

    var hex: String {
        let rgb = NSColor(color).usingColorSpace(.sRGB) ?? .black
        return String(format:"#%02X%02X%02X", Int((rgb.redComponent*255).rounded()),
                      Int((rgb.greenComponent*255).rounded()), Int((rgb.blueComponent*255).rounded()))
    }
    func replacingHex(_ text: String) -> Self? {
        var input = text.trimmingCharacters(in:.whitespacesAndNewlines)
        if input.first == "#" { input.removeFirst() }
        if input.count == 3 { input = input.map { String(repeating:String($0),count:2) }.joined() }
        guard input.count == 6, input.allSatisfy(\.isHexDigit), let value = Int(input,radix:16) else { return nil }
        let rgb = NSColor(srgbRed:Double(value>>16)/255, green:Double((value>>8)&255)/255, blue:Double(value&255)/255, alpha:1)
        return Self(hue:rgb.saturationComponent > 0 ? rgb.hueComponent : hue,
                    saturation:rgb.saturationComponent,brightness:rgb.brightnessComponent)
    }
}

/// Keep one hit target and one center while the material changes. The
/// glass samples the rail itself, never an opaque copy of the resting knob.
private struct DevSliderThumb: View {
    let color: Color
    let active: Bool
    let hue: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityReduceTransparency) private var opaque
    var body: some View {
        let lifted = active && !reduced
        let clear = active && !opaque
        let shape = RoundedRectangle(cornerRadius:(hue ? 8 : 6) + (lifted ? 2 : 0),style:.continuous)
        ZStack {
            shape.fill(color)
                .overlay(shape.strokeBorder(.white,lineWidth:hue ? 2.5 : 0))
                .overlay(shape.strokeBorder(.black.opacity(0.12),lineWidth:0.5))
                .opacity(clear ? 0 : 1)
            Color.clear.glassEffect(.clear.interactive(),in:shape)
                .opacity(clear ? 1 : 0)
            if hue {
                Capsule().fill(.white)
                    .frame(width:2,height:12)
                    .shadow(color:.black.opacity(0.38),radius:1)
                    .opacity(clear ? 1 : 0)
            }
        }
        .frame(width:(hue ? 26 : 16) + (lifted ? 6 : 0),
               height:(hue ? 21 : 13) + (lifted ? 5 : 0))
        .shadow(color:.black.opacity(0.2),radius:lifted ? 3 : 1.5,y:1)
        .animation(reduced ? nil : .spring(duration:active ? 0.24 : 0.34,bounce:0.10),value:active)
        .frame(width:hue ? 26 : 16,height:hue ? 21 : 13)
        .allowsHitTesting(false)
    }
}

private struct DevHueRail: View {
    @Binding var tone: DevTone
    @FocusState private var focused: Bool
    private func step(_ amount: Double) {
        tone.hue = min(1,max(0,tone.hue + amount/360))
    }
    @GestureState private var dragging = false
    @GestureState private var grabOffset: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        GeometryReader { geometry in
            let span = max(1,geometry.size.width - 26)
            let hue = tone.hue
            let lifted = dragging && !reduced
            ZStack(alignment:.leading) {
                Capsule().fill(LinearGradient(colors:(0...24).map {
                    Color(hue:Double($0)/24,saturation:0.68,brightness:0.98)
                },startPoint:.leading,endPoint:.trailing))
                .frame(height:lifted ? 19 : 15)
                .overlay(Capsule().strokeBorder(.black.opacity(0.08),lineWidth:0.5))
                .padding(.horizontal,3)
                .animation(reduced ? nil : .easeOut(duration:0.14),value:dragging)
                DevSliderThumb(color:tone.color,active:dragging,hue:true)
                    .offset(x:hue*span)
                    .animation(dragging || reduced ? nil : .easeOut(duration:0.14),value:hue)
            }
            .frame(height:26).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0)
                .updating($dragging) { _, state, _ in state = true }
                .updating($grabOffset) { drag, offset, _ in
                    guard offset == nil else { return }
                    let distance = drag.startLocation.x - (13 + hue * span)
                    offset = abs(distance) <= 13 ? distance : 0
                }
                .onChanged { drag in
                    let distance = drag.startLocation.x - (13 + hue * span)
                    let offset = grabOffset ?? (abs(distance) <= 13 ? distance : 0)
                    let next = min(1,max(0,(drag.location.x-13-offset)/span))
                    if abs(next-hue) > 0.000001 { tone.hue = next }
                })
        }.frame(height:26)
        .focusable().focused($focused).focusEffectDisabled()
        .overlay {
            if focused && NSApp.isFullKeyboardAccessEnabled {
                RoundedRectangle(cornerRadius:10).strokeBorder(Color.accentColor,lineWidth:1.5)
                    .allowsHitTesting(false)
            }
        }
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .accessibilityElement().accessibilityLabel("Hue")
        .accessibilityValue(String(Int((tone.hue*360).rounded()))+"°")
        .accessibilityAdjustableAction { direction in
            step(direction == .increment ? 1 : -1)
        }
    }
}

private struct DevToneEditor: View {
    @Binding var tone: DevTone
    let name: String
    @Environment(\.dismiss) private var dismiss
    @DevState private var hex: String
    @DevState private var rejected: String?

    init(tone: Binding<DevTone>, name: String) {
        _tone = tone
        self.name = name
        _hex = DevState(initialValue:tone.wrappedValue.hex)
    }

    // Allow partial input while typing. Keep an error attached to the exact
    // rejected string even if AppKit sends one more edit after Return.
    private var invalid: Bool {
        var digits = hex.trimmingCharacters(in:.whitespacesAndNewlines)
        if digits.first == "#" { digits.removeFirst() }
        return rejected == hex || digits.count > 6 || !digits.allSatisfy(\.isHexDigit)
    }

    private func commitHex() {
        guard hex != tone.hex else { return }
        guard let value = tone.replacingHex(hex) else { rejected = hex; return }
        tone = value
        hex = value.hex
        rejected = nil
    }

    private var hexField: some View {
        let shape = RoundedRectangle(cornerRadius:7)
        let border = invalid ? Color.red.opacity(0.8) : Color.clear
        return TextField("Hex",text:$hex)
            .font(.system(size:12,design:.monospaced))
            .textFieldStyle(.plain)
            .frame(width:72)
            .padding(.vertical,4).padding(.horizontal,6)
            .background(Color.primary.opacity(0.07),in:shape)
            .overlay(shape.strokeBorder(border,lineWidth:1))
            .accessibilityLabel("Hex color")
            .onSubmit { commitHex() }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                if invalid {
                    Text("Use 3 or 6 hex digits").font(.caption).foregroundStyle(.red)
                } else {
                    Text(name).fontWeight(.medium)
                }
                Spacer()
                hexField
            }
            DevHueRail(tone:$tone)
            Grid(horizontalSpacing:10,verticalSpacing:9) {
                GridRow {
                    Text("Saturation").gridColumnAlignment(.leading)
                    Slider(value:$tone.saturation).accessibilityLabel("Saturation")
                }
                GridRow {
                    Text("Brightness")
                    Slider(value:$tone.brightness).accessibilityLabel("Brightness")
                }
            }.controlSize(.small)
        }
        .onChange(of:tone) { hex = tone.hex; rejected = nil }
        .onExitCommand { hex = tone.hex; dismiss() }
        .onDisappear { if !invalid { commitHex() } }
        .padding(14).frame(width:230)
        .background(Color(nsColor:.windowBackgroundColor).opacity(0.75))
    }
}

private struct DevStop: View {
    @Binding var tone: DevTone
    let name: String
    let active: Bool
    let select: () -> Void
    @DevState private var editing = false
    @DevState private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var swatch: some View {
        let ring = active ? Color.blue : Color.primary.opacity(hovering ? 0.23 : 0)
        return RoundedRectangle(cornerRadius:6).fill(tone.color)
            .overlay(RoundedRectangle(cornerRadius:6).strokeBorder(Color.primary.opacity(0.15),lineWidth:0.5))
            .frame(width:18,height:18)
            .padding(3)
            .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(ring,lineWidth:1.5))
            .frame(width:25,height:26).contentShape(Rectangle())
    }

    var body: some View {
        Button {
            if active { editing = true }
            else { select() }
        } label: { swatch }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .animation(reduced ? nil : .easeOut(duration:0.12),value:active)
        .animation(reduced ? nil : .easeOut(duration:0.12),value:hovering)
        .accessibilityLabel(name).accessibilityValue(tone.hex)
        .accessibilityHint(active ? "Edit saturation, brightness and hex" : "Select for the hue slider")
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(active ? "Edit "+name.lowercased()+" brightness, saturation or hex" : "Select "+name.lowercased()+" for the hue slider")
        .popover(isPresented:$editing) {
            DevToneEditor(tone:$tone,name:name)
        }
    }
}

/// All three tracks use the same bounds. The handle can reach either end
/// without a variable amount of empty track next to the numeric column.
private struct DevAdjustment: View {
    let name: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let label: String
    @GestureState private var grab: CGFloat?
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    private func set(_ number: Double) {
        value = min(range.upperBound,max(range.lowerBound,(number/step).rounded()*step))
    }
    var body: some View {
        GeometryReader { g in
            let span = max(1,g.size.width-16)
            let length = range.upperBound-range.lowerBound
            let x = span*((value-range.lowerBound)/length)
            ZStack(alignment:.leading) {
                Capsule().fill(Color(nsColor:.labelColor).opacity(0.16))
                    .frame(height:4)
                Capsule().fill(Color.accentColor).frame(width:x+8,height:4)
                DevSliderThumb(color:.white,active:grab != nil,hue:false)
                    .offset(x:x)
            }
            .frame(height:20).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0)
                .updating($grab) { drag, offset, _ in
                    guard offset == nil else { return }
                    let delta = drag.startLocation.x-x-8
                    offset = abs(delta) <= 8 ? delta : 0
                }
                .onChanged { drag in
                    let delta = drag.startLocation.x-x-8
                    let bias = grab ?? (abs(delta) <= 8 ? delta : 0)
                    guard drag.translation.width != 0 || abs(delta) > 8 else { return }
                    set(range.lowerBound+length*(drag.location.x-8-bias)/span)
                })
        }
        .frame(height:20)
        .focusable().focused($focused).focusEffectDisabled()
        .overlay {
            if focused && NSApp.isFullKeyboardAccessEnabled {
                RoundedRectangle(cornerRadius:7).strokeBorder(Color.accentColor,lineWidth:1.5)
                    .allowsHitTesting(false)
            }
        }
        .onKeyPress(.leftArrow) { set(value-step); return .handled }
        .onKeyPress(.rightArrow) { set(value+step); return .handled }
        .accessibilityElement().accessibilityLabel(name).accessibilityValue(label)
        .accessibilityAdjustableAction { set(value + ($0 == .increment ? step : -step)) }
    }
}

struct DevBackdropControls: View {
    @DevState private var editingEnd = false
    @Binding var style: DevBackdrop
    private var kind:Binding<DevBackdrop.Kind> {
        Binding(get:{style.kind},set:{ value in
            if value == .image && style.photo == nil {
                guard let photo = DevBackdrop.chooseImage() else { return }
                style.photo = photo
            }
            withAnimation(DevMotion.enabled ? .easeInOut(duration:0.22) : nil) { style.kind = value }
        })
    }
    var body:some View {
        VStack(spacing:8) {
            DevOptions("Background",values:[.solid,.gradient,.image],
                       symbols:["circle.fill","circle.lefthalf.filled","photo"],selection:kind)
            if style.kind == .image {
                Button("Choose another image…") {
                    if let photo = DevBackdrop.chooseImage() { style.photo = photo }
                }.buttonStyle(.link).frame(height:26)
            } else {
                HStack(spacing:6) {
                    if style.kind == .gradient {
                        DevStop(tone:$style.start,name:"Start color",active:!editingEnd) { editingEnd = false }
                        DevStop(tone:$style.end,name:"End color",active:editingEnd) { editingEnd = true }
                        DevHueRail(tone:editingEnd ? $style.end : $style.start)
                    } else {
                        DevStop(tone:$style.solid,name:"Solid color",active:true) {}
                        DevHueRail(tone:$style.solid)
                    }
                }
            }
        }
        Grid(horizontalSpacing:8,verticalSpacing:3) {
            adjust("Padding", $style.inset, 0.03...0.24, String(Int((style.inset*100).rounded()))+"%")
            adjust("Corners", $style.radius, 0...36, String(Int(style.radius.rounded()))+" px", step:1)
            adjust("Shadow", $style.shadow, 0...0.6, String(Int((style.shadow*100).rounded()))+"%")
        }.controlSize(.small)
    }
    private func adjust(_ name:String, _ value:Binding<Double>, _ range:ClosedRange<Double>, _ label:String, step: Double = 0.01) -> some View {
        GridRow {
            Text(name).foregroundStyle(.secondary).gridColumnAlignment(.leading)
            DevAdjustment(name:name,value:value,range:range,step:step,label:label)
            Text(label).monospacedDigit().frame(width:32,alignment:.leading).accessibilityHidden(true)
        }
    }
}

struct DevWatermark: View {
    let inset:CGFloat
    var body:some View {
        GeometryReader { area in
            let height=min(inset*0.60,min(area.size.width*0.15,area.size.height*0.064))
            Text("Radian").font(.system(size:height,weight:.semibold,design:.rounded))
                .foregroundStyle(.white).lineLimit(1)
                .shadow(color:.black.opacity(0.7),radius:height*0.18,y:height*0.06)
                .padding(.trailing,max(inset,height)).padding(.bottom,max(0,(inset-height*1.2)/2))
                .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottomTrailing)
        }.allowsHitTesting(false)
    }
}

struct DevPortrait: View {
    let page: RTDevPage
    let viewport: CGSize
    let top: CGFloat
    @DevState var style: DevBackdrop
    let capture: (DevBackdrop) -> Void
    @DevState private var preview: NSImage?
    @DevState private var failed = false
    @Environment(\.accessibilityReduceMotion) var reduced
    @MainActor static func controller(page: RTDevPage, viewport: CGSize, top: CGFloat, initial: DevBackdrop, capture: @escaping (DevBackdrop) -> Void) -> NSViewController {
        NSHostingController(rootView: DevPortrait(page: page, viewport: viewport, top:top, style: initial, capture: capture))
    }
    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                if let preview {
                    GeometryReader { g in
                        let pixels = preview.size
                        let inset = min(pixels.width,pixels.height)*style.inset
                        let size = CGSize(width:pixels.width+2*inset,height:pixels.height+2*inset)
                        let k = min(g.size.width/size.width,g.size.height/size.height)
                        let unit = min(4,max(0.25,min(pixels.width,pixels.height)/420))
                        let r = min(inset*0.9,style.radius*unit)*k
                        Image(nsImage:preview).resizable().interpolation(.high)
                            .frame(width:pixels.width*k,height:pixels.height*k)
                            .clipShape(RoundedRectangle(cornerRadius:r))
                            .overlay(RoundedRectangle(cornerRadius:r).strokeBorder(.white.opacity(0.6),lineWidth:unit*k))
                            .shadow(color:.black.opacity(style.shadow),radius:inset*k*0.42,y:inset*k*0.16)
                            .padding(inset*k)
                            .background(style.paint).clipped()
                            .overlay { if style.watermark { DevWatermark(inset:inset*k) } }
                            .clipShape(RoundedRectangle(cornerRadius:8))
                            .shadow(color:.black.opacity(0.12),radius:5,y:2)
                            .position(x:g.size.width/2,y:g.size.height/2)
                    }.padding(10)
                } else if failed { Text("Preview unavailable") }
                else { ProgressView().controlSize(.small) }
            }.frame(height:162)
                // The native 20 pt popover corner and the inset preview
                // share a center. Draw the well above the backdrop material.
                .background(Color(nsColor:.labelColor).opacity(0.065),in:RoundedRectangle(cornerRadius:6))
                .overlay(RoundedRectangle(cornerRadius:6).strokeBorder(Color(nsColor:.labelColor).opacity(0.075),lineWidth:0.5))
            DevBackdropControls(style: $style)
            HStack(spacing:8) {
                Toggle(isOn:$style.watermark) {
                    Image(systemName:"signature").frame(width:18)
                }.toggleStyle(.button).controlSize(.large)
                    .help("Radian watermark").accessibilityLabel("Radian watermark")
                Button { capture(style) } label: {
                    Label("Select Area or Element",systemImage:"camera").frame(maxWidth:.infinity)
                }.controlSize(.large).buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
            }
        }.padding(14).frame(width: 308).background(Color(nsColor:.windowBackgroundColor).opacity(0.67))
            .animation(reduced ? nil : .easeOut(duration: 0.18), value: style.kind)
            .onAppear {
                page.request("Page.captureScreenshot", params:["format":"png","fromSurface":true]) { data in
                    guard let encoded = data?["data"] as? String, let bytes = Data(base64Encoded: encoded),
                          let cg = NSBitmapImageRep(data: bytes)?.cgImage, viewport.width > 0 else { failed = true; return }
                    let height = min(CGFloat(cg.height),round(viewport.height*CGFloat(cg.width)/viewport.width))
                    guard let crop = cg.cropping(to:CGRect(x:0,y:min(round(top*CGFloat(cg.width)/viewport.width),CGFloat(cg.height)-height),width:CGFloat(cg.width),height:height)) else { failed = true;return }
                    withAnimation(reduced ? nil : .easeOut(duration:0.16)) {
                        preview = NSImage(cgImage:crop,size:CGSize(width:crop.width,height:crop.height))
                    }
                }
            }
    }
}
