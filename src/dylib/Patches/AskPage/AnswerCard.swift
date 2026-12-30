// The answer, in a card that comes out from under the find bar.
import SwiftUI

/// The type behind @State, which is a macro that only comes with Xcode. Apple's Command Line Tools are enough this way.
private typealias Stored = State

/// Glass changes the colors of labels, and see-through ones flash when they appear. This one stays what it is.
private struct Ink: ShapeStyle {
    let opacity: Double
    func resolve(in environment: EnvironmentValues) -> Color { (environment.colorScheme == .dark ? Color.white : .black).opacity(opacity) }
}

@Observable final class AnswerState {
    enum Content: Equatable {
        case working
        case answer(String, source: String?)
        case problem(String)
    }
    var content = Content.working
    var isShown = false
    var isMissing = false  // the passage isn't on the page any more
    var width: CGFloat = 0
    var tallest: CGFloat = 0
    var height: CGFloat = 0
    var shadow = Shadow()

    struct Shadow: Equatable {
        var opacity = 0.0, radius: CGFloat = 0, y: CGFloat = 0
    }
}

/// Where the card can be. Only the card itself takes clicks.
final class AnswerCard: NSView {
    static let corner: CGFloat = 18, gap: CGFloat = 6
    let state = AnswerState()
    let showSource: () -> Void
    private let host: NSHostingView<AnswerView>
    private var removal: DispatchWorkItem?

    init(showSource: @escaping () -> Void) {
        self.showSource = showSource
        host = FirstClickHost(rootView: AnswerView(state: state, showSource: showSource))
        super.init(frame: .zero)
        wantsLayer = true
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        addSubview(host)
        autoresizingMask = [.minXMargin, .height]
        setAccessibilityIdentifier("find-answer")
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let here = superview.map { convert(point, from: $0) } ?? point
        guard state.isShown, NSRect(x: 0, y: 0, width: bounds.width, height: state.height).contains(here) else { return nil }
        return super.hitTest(point)
    }

    /// Right under the bar, and below it, so that it comes out from there.
    func place(under bar: NSView) {
        guard let parent = bar.superview else { return }
        if superview !== parent { parent.addSubview(self, positioned: .below, relativeTo: bar) }
        let room = (parent.isFlipped ? parent.bounds.maxY - bar.frame.maxY : bar.frame.minY - parent.bounds.minY) - Self.gap - 8
        let height = max(44, room)
        let y = parent.isFlipped ? bar.frame.maxY + Self.gap : bar.frame.minY - Self.gap - height
        let place = NSRect(x: bar.frame.minX, y: y, width: bar.frame.width, height: height)
        if frame != place { frame = place }
        if state.width != place.width { state.width = place.width }
        let tallest = min(height, parent.bounds.height * 0.65)
        if state.tallest != tallest { state.tallest = tallest }
        // The same one as the bar's.
        if let layer = child(bar, "shadowLayer") as? CALayer {
            let shadow = AnswerState.Shadow(opacity: Double(layer.shadowOpacity), radius: layer.shadowRadius, y: abs(layer.shadowOffset.height))
            if state.shadow != shadow { state.shadow = shadow }
        }
    }

    func show(_ content: AnswerState.Content) {
        removal?.cancel()
        removal = nil
        if state.isShown {
            withAnimation(Motion.animation) {
                state.content = content
                state.isMissing = false
            }
        } else {
            state.content = content
            state.isMissing = false
            host.layoutSubtreeIfNeeded()  // it starts at its own size, not the last one
            withAnimation(Motion.animation) { state.isShown = true }
        }
    }

    func hide() {
        guard state.isShown else { return }
        guard window?.isVisible == true else {
            state.isShown = false
            return removeFromSuperview()
        }
        withAnimation(Motion.isReduced ? .easeOut(duration: 0.12) : .spring(response: 0.24, dampingFraction: 1)) { state.isShown = false }
        let removal = DispatchWorkItem { [weak self] in self?.removeFromSuperview() }
        self.removal = removal
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: removal)
    }
}

private final class FirstClickHost: NSHostingView<AnswerView> {
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct AnswerView: View {
    let state: AnswerState
    let showSource: () -> Void
    @Stored private var room: CGFloat = 0  // what the content needs

    private static let edge: CGFloat = 6
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: AnswerCard.corner, style: .continuous) }
    private var height: CGFloat { min(room, state.tallest) }
    private var isAway: Bool { !state.isShown && !Motion.isReduced }

    var body: some View {
        ScrollView(.vertical) {
            content
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { change(to: $0) }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDisabled(room <= state.tallest)
        .frame(width: state.width, height: height, alignment: .top)
        .clipShape(shape)
        .glassEffect(.regular, in: shape)
        .background {
            // Only around it, or the glass would be darker.
            shape.fill(.black)
                .shadow(color: .black.opacity(state.shadow.opacity), radius: state.shadow.radius, y: state.shadow.y)
                .overlay { shape.fill(.black).blendMode(.destinationOut) }
                .compositingGroup()
        }
        // It comes from the bar, and goes back there, blurry on the way like the bar itself.
        .blur(radius: isAway ? 5 : 0)
        .scaleEffect(isAway ? 0.94 : 1, anchor: .top)
        .offset(y: isAway ? -14 : 0)
        .opacity(state.isShown ? 1 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Answer")
        .accessibilityHidden(!state.isShown)
    }

    private func change(to height: CGFloat) {
        // The first size is where it starts. After that it grows and shrinks with what's in it.
        if room == 0 || !state.isShown { room = height } else { withAnimation(Motion.animation) { room = height } }
        state.height = min(height, state.tallest)
    }

    @ViewBuilder private var content: some View {
        ZStack(alignment: .topLeading) {
            switch state.content {
            case .working:
                Shimmer(text: "Finding an answer…")
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .transition(swap)
            case .problem(let text):
                Text(text)
                    .foregroundStyle(Ink(opacity: 0.6))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .transition(swap)
            case .answer(let text, let source):
                VStack(alignment: .leading, spacing: 0) {
                    if !text.isEmpty {
                        Text(text)
                            .fontWeight(.medium)
                            .foregroundStyle(Ink(opacity: 0.85))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, source == nil ? 10 : 4)
                            .modifier(Arrives(after: 0))
                    }
                    if let source {
                        Source(text: source, isAnswer: text.isEmpty, isMissing: state.isMissing, action: showSource)
                            .padding(Self.edge)
                            .modifier(Arrives(after: text.isEmpty ? 0 : 0.07))
                    }
                }
                .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(.easeOut(duration: 0.12))))
            }
        }
        .font(.system(size: 13))
        .multilineTextAlignment(.leading)
    }

    private var swap: AnyTransition {
        Motion.isReduced ? .opacity : .asymmetric(insertion: AnyTransition(.blurReplace), removal: .opacity.animation(.easeOut(duration: 0.12)))
    }
}

/// Each line comes up into place, one after the other.
private struct Arrives: ViewModifier {
    let after: Double
    @Stored private var isThere = false
    func body(content: Content) -> some View {
        content
            .opacity(isThere ? 1 : 0)
            .blur(radius: isThere || Motion.isReduced ? 0 : 4)
            .offset(y: isThere || Motion.isReduced ? 0 : 8)
            .onAppear { withAnimation(Motion.animation.delay(0.05 + after)) { isThere = true } }
    }
}

/// What it says while it works, with light going over it.
private struct Shimmer: View {
    let text: String
    @Stored private var isLit = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            line(Ink(opacity: Motion.isReduced ? 0.6 : 0.38))
            if !Motion.isReduced {
                line(Ink(opacity: 0.85))
                    .mask {
                        GeometryReader { area in
                            LinearGradient(colors: [.clear, .black, .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: 90)
                                .offset(x: isLit ? area.size.width + 10 : -100)
                        }
                    }
                    .accessibilityHidden(true)
            }
        }
        .onAppear { withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) { isLit = true } }
    }

    private func line(_ ink: Ink) -> some View {
        Text(text).foregroundStyle(ink)
    }
}

/// The passage it comes from. All of it is a button that shows it on the page.
private struct Source: View {
    let text: String, isAnswer: Bool, isMissing: Bool
    let action: () -> Void
    @Stored private var isPointed = false
    @Stored private var isDrawn = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 9) {
                Capsule().fill(Ink(opacity: isPointed ? 0.4 : 0.2))
                    .frame(width: 2.5)
                    .scaleEffect(y: isDrawn || Motion.isReduced ? 1 : 0, anchor: .top)
                VStack(alignment: .leading, spacing: 4) {
                    Text(text)
                        .foregroundStyle(Ink(opacity: isAnswer ? 0.85 : 0.6))
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 4) {
                        Text(isMissing ? "Not on the page any more" : "Show on Page")
                            .contentTransition(Motion.isReduced ? .opacity : .interpolate)
                        if !isMissing {
                            Image(systemName: "arrow.right")
                                .font(.system(size: 9, weight: .semibold))
                                .offset(x: isPointed && !Motion.isReduced ? 2 : 0)
                                .transition(.opacity)
                        }
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Ink(opacity: isPointed && !isMissing ? 0.85 : 0.45))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 7)
        }
        .buttonStyle(Pressed(isPointed: isPointed && !isMissing))
        .disabled(isMissing)
        .onHover { isPointed = $0 }
        .animation(.easeOut(duration: 0.15), value: isPointed)
        .onAppear { withAnimation(Motion.animation.delay(0.16)) { isDrawn = true } }
        .accessibilityHint(isMissing ? "" : "Shows it on the page")
    }

    private struct Pressed: ButtonStyle {
        let isPointed: Bool
        func makeBody(configuration: Configuration) -> some View {
            // As round as the card around it.
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            configuration.label
                .background(Ink(opacity: configuration.isPressed ? 0.1 : isPointed ? 0.06 : 0), in: shape)
                .contentShape(shape)
                .scaleEffect(configuration.isPressed && !Motion.isReduced ? 0.98 : 1)
                .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
        }
    }
}
