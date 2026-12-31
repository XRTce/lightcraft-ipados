import SwiftUI

/// The app's slider. Drag anywhere on the row: it moves by how far the finger goes, never jumps to it, and moves finer the
/// further the finger is above or below. Double-tap resets; a tap on the number types one; arrow keys and VoiceOver step.
struct ValueSlider: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    var neutral = 0.0
    /// The track is filled from its start, not from ``neutral``: for amounts that have no middle.
    var fillsFromStart = false
    var step = 1.0
    var decimals = 0
    var track = AnyShapeStyle(Color.white.opacity(0.18))
    /// Between a value and its place on the track, 0 to 1, where that is not linear.
    var position: ((Double) -> Double)?
    var valueAt: ((Double) -> Double)?
    let onChange: (Double) -> Void
    /// `true` when a drag or a run of key presses begins, `false` when it ends.
    var onDrag: (Bool) -> Void = { _ in }
    var onReset: (() -> Void)?

    /// While the drag goes on, ahead of the engine's answer.
    @State private var dragged: Double?
    @State private var place = 0.0
    @State private var last: CGFloat?
    @State private var nudging = KeyRun()
    @State private var width = 1.0
    @State private var typing = false
    @Environment(\.isEnabled) private var isEnabled
    @State private var typed = ""
    @FocusState private var focused: Bool

    private var shown: Double { dragged ?? value }
    private func place(of v: Double) -> Double {
        position?(v) ?? (v - range.lowerBound) / max(range.upperBound - range.lowerBound, .ulpOfOne)
    }
    private func value(at p: Double) -> Double { onStep(valueAt?(p) ?? range.lowerBound + p * (range.upperBound - range.lowerBound)) }
    private func onStep(_ v: Double) -> Double { ((v / step).rounded() * step).clamped(to: range) }
    private var number: String { shown.formatted(.number.precision(.fractionLength(decimals))) }

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text(title).foregroundStyle(shown == neutral ? Design.quiet : .primary)
                Spacer()
                Button(number) {
                    typed = shown.formatted(.number.precision(.fractionLength(decimals)).grouping(.never))
                    typing = true
                }
                .buttonStyle(.plain).monospacedDigit()
                // (the text is lower than a finger needs)
                .contentShape(Rectangle().inset(by: -10))
                .popover(isPresented: $typing) {
                    TextField(title, text: $typed).keyboardType(.numbersAndPunctuation).textFieldStyle(.roundedBorder).frame(width: 140).padding()
                        .onSubmit {
                            if let number = Self.parse(typed) { onChange(number.clamped(to: range)) }
                            typing = false
                        }
                }
            }
            .font(.subheadline)
            ZStack(alignment: .leading) {
                Capsule().fill(track).frame(height: 4).padding(.horizontal, 10)
                let from = fillsFromStart ? 0 : place(of: neutral.clamped(to: range)) * width, to = place(of: shown) * width
                Capsule().fill(.white.opacity(0.75)).frame(width: abs(to - from), height: 4).offset(x: min(from, to) + 10)
                Circle().fill(.white).frame(width: 20, height: 20).shadow(radius: 1).scaleEffect(last == nil ? 1 : 1.25).offset(x: to)
            }
            .frame(height: 24)
            .onGeometryChange(for: Double.self) { max($0.size.width - 20, 1) } action: { width = $0 }
        }
        .frame(minHeight: Design.row)
        .contentShape(.rect)
        .gesture(PanelDrag(onlySideways: true, onBegan: { _ in begin() }, onMoved: move, onEnded: end))
        .simultaneousGesture(TapGesture(count: 2).onEnded { onReset?() ?? onChange(neutral) })
        .holdsPanel(last != nil)
        .onChange(of: value) { arrived() }
        .focusable()
        .focused($focused)
        .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { key in
            nudge((key.key == .rightArrow ? 1 : -1) * (key.modifiers.contains(.shift) ? 10 : 1))
            return .handled
        }
        .onDisappear {
            if last != nil { end() }
            nudging.end()
        }
        .sensoryFeedback(.alignment, trigger: dragged == neutral) { $1 }
        .accessibilityRepresentation {
            Slider(value: Binding { shown } set: { onChange($0) }, in: range, step: step) { Text(title) }.accessibilityValue(Text(number))
        }
        .accessibilityIdentifier("slider-\(title)")
        .opacity(isEnabled ? 1 : 0.4)
        .allowsHitTesting(isEnabled)
    }

    /// As people type numbers in their language, with or without a plus.
    nonisolated static func parse(_ text: String, locale: Locale = .current) -> Double? {
        let text = text.trimmingCharacters(in: .whitespaces)
        return try? Double(text.hasPrefix("+") ? String(text.dropFirst()) : text, format: .number.locale(locale))
    }

    // MARK: Keys

    /// A run of presses is one drag, so it is one undo step.
    private func nudge(_ steps: Double) {
        guard last == nil else { return }
        nudging.press {
            onDrag(true)
        } ended: {
            onDrag(false)
            settle()
        }
        let new = onStep(shown + steps * step)
        if new != shown {
            dragged = new
            onChange(new)
        }
    }

    // MARK: Dragging

    private func begin() {
        nudging.end()
        place = place(of: shown)
        last = 0
        onDrag(true)
    }

    private func move(_ at: CGPoint, _ way: CGSize) {
        guard let last else { return }
        let fine = 1 / (1 + max(0, abs(way.height) - 40) / 40)
        place = (place + (way.width - last) / width * fine).clamped(to: 0...1)
        self.last = way.width
        let new = value(at: place)
        if new != dragged {
            dragged = new
            onChange(new)
        }
    }

    private func end() {
        guard last != nil else { return }
        last = nil
        onDrag(false)
        settle()
    }

    /// Keeps the thumb still until the engine's value arrives; for a second, in case the engine made it another one.
    private func settle() {
        guard !arrived() else { return }
        Task {
            try? await Task.sleep(for: .seconds(1))
            if last == nil, !nudging.isOn { dragged = nil }
        }
    }

    @discardableResult
    private func arrived() -> Bool {
        guard last == nil, !nudging.isOn, let dragged, abs(dragged - value) < step / 2 else { return false }
        self.dragged = nil
        return true
    }
}

/// A one-finger drag on a control in a scrolling panel. It ends also when the system takes the touch away, which SwiftUI's
/// own drag does not tell, and it settles with the panel's scrolling which of the two a touch is for.
struct PanelDrag: UIGestureRecognizerRepresentable {
    /// A drag that starts up or down scrolls the panel instead.
    var onlySideways = false
    /// Where the finger went down.
    let onBegan: (CGPoint) -> Void
    /// `way` is from where the finger went down, so a dragged point stays under it. With `onlySideways` it is from where
    /// the drag was recognised, so a slider starts without a jump.
    let onMoved: (_ at: CGPoint, _ way: CGSize) -> Void
    let onEnded: () -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onlySideways = false
        /// In the window. A pan begins only after some way, which its own location and translation leave out.
        var down: CGPoint?

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            down = touch.location(in: nil)
            return true
        }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard onlySideways, let pan = gesture as? UIPanGestureRecognizer else { return true }
            let way = pan.translation(in: pan.view)
            return abs(way.x) > abs(way.y)
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && other.view is UIScrollView
        }

        nonisolated deinit {}
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        context.coordinator.onlySideways = onlySideways
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) { context.coordinator.onlySideways = onlySideways }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let at = context.converter.localLocation
        let moved = context.converter.localTranslation ?? .zero
        let now = pan.location(in: nil), down = context.coordinator.down ?? now
        let whole = CGSize(width: now.x - down.x, height: now.y - down.y)
        let way = onlySideways ? CGSize(width: moved.x, height: moved.y) : whole
        switch pan.state {
        case .began:
            onBegan(CGPoint(x: at.x - whole.width, y: at.y - whole.height))
            onMoved(at, way)
        case .changed: onMoved(at, way)
        case .ended, .cancelled, .failed: onEnded()
        default: break
        }
    }
}
