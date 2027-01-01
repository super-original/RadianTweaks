import SwiftUI

struct GrainDial {
    static let radius = 27.0
    static let sweep = 1.5 * Double.pi
    private var previous: CGPoint?

    mutating func turn(to point: CGPoint, value: Double) -> Double {
        let v = CGPoint(x: point.x - Self.radius, y: point.y - Self.radius)
        guard hypot(v.x, v.y) >= 8 else {
            previous = nil
            return value
        }
        defer { previous = v }
        guard let p = previous else { return value }
        // SwiftUI's y axis points down. The signed angle between samples is
        // clockwise-positive and stays continuous across the atan2 seam.
        let delta = atan2(p.x * v.y - p.y * v.x, p.x * v.x + p.y * v.y)
        guard abs(delta) <= .pi / 2 else { return value } // skipped across the hub
        return min(1, max(0, value + delta / Self.sweep))
    }
}

struct ThemeEditor: View {
    @State var palette: BrowserPalette
    let space: Int
    @State private var lastDetent: CGPoint?
    @State private var selected = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var touchingGrid = false
    @State private var dragOrigin: CGPoint?
    @State private var dragIndex: Int?
    @State private var grainDial = GrainDial()
    @GestureState private var turningDial = false
    @State private var hoveringDial = false
    @State private var systemDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    @State private var lastTick = 0.0
    private let side = 336.0
    private let verticalInset = 68.0
    private let inset = 22.0

    // Glass can supply a vibrant appearance different from the window's.
    private var dark: Bool { palette.mode == .dark || (palette.mode == .system && systemDark) }
    private var ink: Color { dark ? Color(white: 0.94) : Color(white: 0.19) }

    private var transition: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.18) }

    private func tick(_ pattern: NSHapticFeedbackManager.FeedbackPattern = .alignment) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastTick >= 0.095 else { return }
        lastTick = now
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                grid
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        mode(.system, "sparkles", "Follow macOS")
                        mode(.light, "sun.max.fill", "Light")
                        mode(.dark, "moon.stars.fill", "Dark")
                    }
                    Spacer()
                    HStack(spacing: 4) {
                        button("minus", "Remove selected color") {
                            palette.points.remove(at: selected)
                            selected = min(selected, palette.points.count-1)
                        }.disabled(palette.points.count == 1)
                        button("plus", "Add color") {
                            let choices = BrowserPalette.presets.flatMap { $0 }
                            func distance(_ p: CGPoint) -> Double {
                                palette.points.map { hypot(p.x-$0.x, p.y-$0.y) }.min()!
                            }
                            let next = choices.max { distance($0) < distance($1) }!
                            palette.points.append(next)
                            selected = palette.points.count-1
                        }.disabled(palette.points.count == 5)
                    }
                    .buttonStyle(.plain).font(.system(size: 15, weight: .medium))
                }.padding(.top, 10).padding(.bottom, 15)
            }.frame(width: side, height: side)
            HStack(spacing: 4) {
                button("chevron.left", "Previous preset") { cycle(-1) }
                ForEach(BrowserPalette.presets.indices, id: \.self) { index in
                    let points = BrowserPalette.presets[index]
                    Button {
                        guard points != palette.points else { return }
                        withAnimation(transition) { choose(points) }
                        tick()
                    } label: {
                        Circle().fill(LinearGradient(colors: points.map(swatch),
                                                    startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 23, height: 23)
                            .overlay(Circle().stroke(ink.opacity(0.14)))
                            .padding(2).overlay(Circle().stroke(palette.points == points ? Color.accentColor : .clear, lineWidth: 2))
                    }.buttonStyle(.plain).accessibilityLabel("Preset \(index+1)")
                        .accessibilityAddTraits(palette.points == points ? .isSelected : [])
                }
                button("chevron.right", "Next preset") { cycle(1) }
            }.buttonStyle(.plain)
            HStack(spacing: 20) {
                intensitySlider
                dial
            }.padding(.horizontal, 10)
        }
        .padding(12).padding(.bottom, 5).frame(width: 360)
        .foregroundStyle(ink)
        .environment(\.colorScheme, dark ? .dark : .light)
        .onReceive(NSApp.publisher(for: \.effectiveAppearance)) { appearance in
            systemDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
        .ignoresSafeArea()
        .onChange(of: palette) { old, new in
            RTBrowserTheme.save(new, in: space)
            if (old.intensity * 10).rounded() != (new.intensity * 10).rounded() ||
                (old.grain * 10).rounded() != (new.grain * 10).rounded() { tick() }
        }
    }

    private var intensitySlider: some View {
        let strength = palette.intensity
        return Slider(value: $palette.intensity)
            .controlSize(.large)
            .tint(ink.opacity(0.22))
            .background {
                Canvas { context, size in
                    let width = max(1, size.width - 24)
                    let amplitude = strength * 15
                    var wave = Path()
                    wave.move(to: CGPoint(x: 12, y: size.height / 2))
                    for x in 1...Int(width) {
                        let phase = Double(x) / width * 10 * .pi
                        wave.addLine(to: CGPoint(x: Double(x) + 12, y: size.height / 2 - amplitude * sin(phase)))
                    }
                    context.stroke(wave, with: .color(ink.opacity(0.36 + 0.24 * strength)),
                                   style: .init(lineWidth: 4, lineCap: .round))
                }.frame(height: 40).allowsHitTesting(false)
            }
            .help("Intensity")
            .accessibilityLabel("Intensity")
            .accessibilityValue(Text(strength, format: .percent))
    }

    private func button(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(transition) { action() }
            tick(.generic)
        } label: {
            Image(systemName: symbol).foregroundStyle(ink)
                .frame(width: symbol.hasPrefix("chevron") ? 20 : 36, height: 30).contentShape(Rectangle())
        }.help(title).accessibilityLabel(title)
    }

    private func mode(_ mode: BrowserPalette.Mode, _ symbol: String, _ title: String) -> some View {
        Button {
            guard palette.mode != mode else { return }
            withAnimation(transition) { palette.mode = mode }
            tick()
        } label: {
            Image(systemName: symbol).symbolRenderingMode(.monochrome).foregroundStyle(ink).font(.system(size: 16)).frame(width: 36, height: 32)
                .background(ink.opacity(palette.mode == mode ? 0.11 : 0), in: RoundedRectangle(cornerRadius: 9))
                .frame(width: 42, height: 42).contentShape(Rectangle())
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
            .accessibilityAddTraits(palette.mode == mode ? .isSelected : [])
    }

    private func swatch(_ point: CGPoint) -> Color {
        let color = BrowserPalette.color(point)
        // The central stop is neutral. Preview it against the light or dark material.
        if color.saturationComponent == 0 { return Color(white: dark ? 0.25 : 0.94) }
        return Color(nsColor: color.blended(withFraction: 0.23, of: .white) ?? color)
    }

    private func choose(_ points: [CGPoint]) {
        selected = 0
        palette.points = points
    }

    private func cycle(_ delta: Int) {
        let list = BrowserPalette.presets
        let current = list.firstIndex(of: palette.points) ?? (delta > 0 ? -1 : 0)
        choose(list[(current + delta + list.count) % list.count])
    }

    private var grid: some View {
        ZStack {
            Canvas { context, _ in
                var dots = Path()
                for y in stride(from: 3.0, to: side, by: 5) {
                    for x in stride(from: 3.0, to: side, by: 5) {
                        dots.addEllipse(in: CGRect(x: x, y: y, width: 1, height: 1))
                    }
                }
                context.fill(dots, with: .color(ink.opacity(0.2)))
            }.background(ink.opacity(0.018), in: RoundedRectangle(cornerRadius: 14)).clipShape(RoundedRectangle(cornerRadius: 14))
            ForEach(palette.points.indices, id: \.self) { i in
                let p = palette.points[i]
                let size = selected == i ? 42.0 : 30.0
                Circle().fill(Color(nsColor: BrowserPalette.color(p)))
                    .overlay(Circle().strokeBorder(.white, lineWidth: selected == i ? 5 : 3))
                    .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
                    .frame(width: size, height: size)
                    .animation(transition, value: selected)
                    .position(location(p))
                    .transition(.scale(scale: 0.75).combined(with: .opacity))
                    .zIndex(selected == i ? 1 : 0)
                    .accessibilityLabel("Color \(i+1)")
                    .accessibilityAddTraits(selected == i ? .isSelected : [])
                    .accessibilityAction { selected = i }
            }
        }.frame(width: side, height: side).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($touchingGrid) { _, active, _ in active = true }
                .onChanged(movePoint))
            .onChange(of: touchingGrid) { _, active in
                if !active { dragIndex = nil; dragOrigin = nil }
            }
    }

    private func location(_ p: CGPoint) -> CGPoint {
        CGPoint(x: inset + p.x * (side - 2*inset), y: verticalInset + p.y * (side - 2*verticalInset))
    }

    private func movePoint(_ event: DragGesture.Value) {
        let start = event.startLocation
        guard (48...(side-48)).contains(start.y) else { return }
        if dragIndex == nil {
            func distance(_ index: Int) -> CGFloat {
                let center = location(palette.points[index])
                return hypot(start.x-center.x, start.y-center.y)
            }
            let hits = palette.points.indices.filter { distance($0) <= ($0 == selected ? 21 : 15) }
            let closest = hits.min { distance($0) < distance($1) }
            if let closest {
                // Repeated clicks can reach colors stacked at the same position.
                let stack = hits.filter { abs(distance($0)-distance(closest)) < 0.5 }
                if let current = stack.firstIndex(of: selected) {
                    selected = stack[(current+1) % stack.count]
                } else { selected = closest }
                dragOrigin = location(palette.points[selected])
            } else { dragOrigin = start }
            lastDetent = dragOrigin
            dragIndex = selected
            tick()
            if closest != nil && event.translation == .zero { return }
        }
        guard let index = dragIndex, palette.points.indices.contains(index), let origin = dragOrigin else { return }
        // Keep the initial grab offset so picking up the edge never jumps the dot.
        let x = (origin.x + event.translation.width - inset) / (side - 2*inset)
        let y = (origin.y + event.translation.height - verticalInset) / (side - 2*verticalInset)
        let point = CGPoint(x: min(1, max(0, x)), y: min(1, max(0, y)))
        palette.points[index] = point
        let center = location(point)
        if let lastDetent, hypot(center.x - lastDetent.x, center.y - lastDetent.y) >= 22 {
            self.lastDetent = center
            tick()
        }
    }

    private var dial: some View {
        ZStack {
            ForEach(0..<24, id: \.self) { i in
                Circle().fill(ink.opacity(i <= 18 && Double(i) <= palette.grain * 18 ? 0.62 : 0.2))
                    .frame(width: 3.5, height: 3.5).offset(y: -24).rotationEffect(.degrees(Double(i)*15-135))
            }
            Circle().fill(ink.opacity(0.14)).frame(width: 32, height: 32).glassEffect(.regular.interactive(), in: Circle())
            if hoveringDial || turningDial {
                Text(palette.grain, format: .percent.precision(.fractionLength(0)))
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
            }
            Capsule().fill(.white).frame(width: 5, height: 12)
                .shadow(color: .black.opacity(0.24), radius: 1.5, y: 0.5)
                .offset(y: -23).rotationEffect(.radians((palette.grain - 0.5) * GrainDial.sweep))
        }.frame(width: GrainDial.radius * 2, height: GrainDial.radius * 2).contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($turningDial) { _, active, _ in active = true }
                .onChanged { event in
                    palette.grain = grainDial.turn(to: event.location, value: palette.grain)
                })
            .onChange(of: turningDial) { _, active in
                if !active { grainDial = GrainDial() }
            }
            .onHover { hoveringDial = $0 }
            .help("Grain — turn clockwise to increase, counterclockwise to decrease")
            .accessibilityElement(children: .ignore).accessibilityLabel("Grain")
            .accessibilityValue(Text(palette.grain, format: .percent))
            .accessibilityAdjustableAction { direction in
                palette.grain = min(1, max(0, palette.grain + (direction == .increment ? 0.1 : -0.1)))
            }
    }
}
