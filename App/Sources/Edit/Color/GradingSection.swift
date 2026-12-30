import LightCraftBridge
import SwiftUI

/// Colours for the shadows, midtones and highlights, and one over all.
struct GradingSection: View {
    let editor: EditorModel
    let develop: Develop
    @State private var wheel = Wheel.shadows
    private var library: LibraryModel { editor.library }

    /// By the engine's names.
    enum Wheel: String, CaseIterable, Identifiable {
        case shadows, midtones, highlights, global
        var id: String { rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .shadows: "Shadows"
            case .midtones: "Midtones"
            case .highlights: "Highlights"
            case .global: "Global"
            }
        }
    }

    private func control(_ name: String, of wheel: Wheel) -> DevelopControl? { develop.control("grading.\(wheel.rawValue).\(name)") }
    private func value(_ name: String, of wheel: Wheel) -> Double { control(name, of: wheel)?.value ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            chooser
            HStack {
                Spacer(minLength: Design.row)
                ColorWheel(hue: value("hue", of: wheel), saturation: value("sat", of: wheel), title: wheel.title) { hue, saturation in
                    library.set("grading.\(wheel.rawValue).hue", to: hue)
                    library.set("grading.\(wheel.rawValue).sat", to: saturation)
                } onDrag: {
                    if $0 { library.beginDrag() } else { library.endDrag() }
                } onReset: {
                    library.run(.resetWheel(wheel.rawValue))
                }
                .id(wheel)
                .frame(maxWidth: 220)
                menu.frame(maxHeight: .infinity, alignment: .top)
            }
            ForEach(["hue", "sat", "lum"], id: \.self) { name in
                if let control = control(name, of: wheel) { ControlSlider(editor: editor, control: control, title: title(name)) }
            }
            ForEach(["grading.blending", "grading.balance"], id: \.self) { id in
                if let control = develop.control(id) { ControlSlider(editor: editor, control: control) }
            }
        }
    }

    private func title(_ name: String) -> String {
        switch name {
        case "hue": String(localized: "Hue")
        case "sat": String(localized: "Saturation")
        default: String(localized: "Luminance")
        }
    }

    /// Each wheel with the colour it adds now.
    private var chooser: some View {
        HStack(spacing: 0) {
            ForEach(Wheel.allCases) { one in
                Button { wheel = one } label: {
                    VStack(spacing: 4) {
                        Circle().fill(Color(hue: value("hue", of: one) / 360, saturation: value("sat", of: one) / 100, brightness: 0.8))
                            .frame(width: 18, height: 18)
                            .overlay { Circle().stroke(.white, lineWidth: one == wheel ? 2 : 0).padding(-3) }
                        Text(one.title).font(.caption).foregroundStyle(one == wheel ? .primary : .secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: Design.row)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(one == wheel ? .isSelected : [])
                .accessibilityIdentifier("wheel-\(one.rawValue)")
            }
        }
    }

    private var menu: some View {
        Menu {
            Button("Copy Wheel", systemImage: "doc.on.doc") { library.run(.copyWheel(wheel.rawValue)) }
            Button("Paste Wheel", systemImage: "doc.on.clipboard") { library.run(.pasteWheel(wheel.rawValue)) }
            Button("Reset Wheel", systemImage: "arrow.counterclockwise") { library.run(.resetWheel(wheel.rawValue)) }
        } label: {
            Image(systemName: "ellipsis").frame(width: Design.row, height: Design.row).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Wheel Options")
    }
}

/// Hue around, saturation outwards. The handle moves with the finger wherever it is put down, so it never hides under it.
/// A drag that starts on the rim changes only the hue.
struct ColorWheel: View {
    let hue: Double
    let saturation: Double
    let title: LocalizedStringKey
    let onChange: (_ hue: Double, _ saturation: Double) -> Void
    let onDrag: (Bool) -> Void
    let onReset: () -> Void

    /// Ahead of the engine's answer.
    @State private var dragged: (hue: Double, saturation: Double)?
    @State private var start: (point: CGPoint, onRim: Bool)?
    @State private var nudging = KeyRun()
    @State private var hasKeys = false

    private var shown: (hue: Double, saturation: Double) { dragged ?? (hue, saturation) }

    var body: some View {
        GeometryReader { box in
            let radius = min(box.size.width, box.size.height) / 2
            let handle = point(shown.hue, shown.saturation, radius)
            ZStack {
                // (hue runs against the clock)
                Circle().fill(AngularGradient(colors: (0...12).map { Color(hue: 1 - Double($0) / 12, saturation: 0.75, brightness: 0.75) }, center: .center))
                Circle().fill(RadialGradient(colors: [Color(white: 0.55), .clear], center: .center, startRadius: 0, endRadius: radius))
                Circle().stroke(.black.opacity(0.3))
                Path { line in
                    line.move(to: CGPoint(x: radius, y: radius))
                    line.addLine(to: CGPoint(x: radius + handle.x, y: radius + handle.y))
                }
                .stroke(.white.opacity(0.5))
                Circle().fill(Color(hue: shown.hue / 360, saturation: shown.saturation / 100, brightness: 0.8))
                    .stroke(.white, lineWidth: 2.5)
                    .frame(width: 24, height: 24)
                    .shadow(radius: 2)
                    .offset(x: handle.x, y: handle.y)
            }
            .frame(width: radius * 2, height: radius * 2)
            .contentShape(.circle)
            .gesture(drag(radius))
            .simultaneousGesture(TapGesture(count: 2).onEnded(onReset))
        }
        .aspectRatio(1, contentMode: .fit)
        .holdsPanel(start != nil)
        .onChange(of: [hue, saturation]) { arrived() }
        .onDisappear { nudging.end() }
        .overlay { Circle().stroke(Color.accentColor, lineWidth: hasKeys ? 2 : 0).padding(-4) }
        .background { ArrowKeys(isOn: $hasKeys) { press($0, large: $1) } }
        .focusable(interactions: .edit)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat]) {
            press($0.key, large: $0.modifiers.contains(.shift))
            return .handled
        }
        .accessibilityElement()
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text("Hue \(Int(shown.hue)) degrees, saturation \(Int(shown.saturation)) percent"))
        .accessibilityAdjustableAction { change(shown.hue, shown.saturation + ($0 == .increment ? 5 : -5)) }
        .accessibilityIdentifier("color-wheel")
    }

    /// The angle of a place seen from the middle. (On its own: Xcode 26.3 cannot choose between `CGFloat` and `Double` in the closure.)
    private func degrees(_ y: CGFloat, _ x: CGFloat) -> Double { atan2(Double(y), Double(x)) * 180 / Double.pi }

    private func point(_ hue: Double, _ saturation: Double, _ radius: Double) -> CGPoint {
        let angle = hue * .pi / 180
        return CGPoint(x: cos(angle) * saturation / 100 * radius, y: -sin(angle) * saturation / 100 * radius)
    }

    private func drag(_ radius: Double) -> PanelDrag {
        PanelDrag { down in
            nudging.end()
            let from = hypot(down.x - radius, down.y - radius)
            let now = shown
            start = (point: point(now.hue, now.saturation, radius), onRim: from > radius * 0.88 && now.saturation > 0 && now.saturation < 80)
            onDrag(true)
        } onMoved: { touch, way in
            guard let start else { return }
            if start.onRim { return set(degrees(radius - touch.y, touch.x - radius), shown.saturation) }
            let at = CGPoint(x: start.point.x + way.width, y: start.point.y + way.height)
            let distance = hypot(at.x, at.y)
            set(distance < 1 ? shown.hue : degrees(-at.y, at.x), distance / radius * 100)
        } onEnded: {
            guard start != nil else { return }
            start = nil
            onDrag(false)
            settle()
            hasKeys = true
        }
    }

    private func set(_ hue: Double, _ saturation: Double) {
        let new = (hue: (hue + 360).truncatingRemainder(dividingBy: 360).rounded(), saturation: saturation.rounded().clamped(to: 0...100))
        if let dragged, dragged == new { return }
        dragged = new
        onChange(new.hue, new.saturation)
    }

    /// A run of key presses is one drag, so it is one undo step.
    private func change(_ hue: Double, _ saturation: Double) {
        guard start == nil else { return }
        nudging.press {
            onDrag(true)
        } ended: {
            onDrag(false)
            settle()
        }
        set(hue, saturation)
    }

    /// Keeps the handle still until the engine's values arrive; for a second, in case the engine made them others.
    private func settle() {
        guard !arrived() else { return }
        Task {
            try? await Task.sleep(for: .seconds(1))
            if start == nil, !nudging.isOn { dragged = nil }
        }
    }

    @discardableResult
    private func arrived() -> Bool {
        guard start == nil, !nudging.isOn, let dragged, abs(dragged.hue - hue) < 0.5, abs(dragged.saturation - saturation) < 0.5 else { return false }
        self.dragged = nil
        return true
    }

    private func press(_ key: KeyEquivalent, large: Bool) {
        let step = large ? 10.0 : 1
        switch key {
        case .leftArrow: change(shown.hue + step, shown.saturation)
        case .rightArrow: change(shown.hue - step, shown.saturation)
        case .upArrow: change(shown.hue, shown.saturation + step)
        default: change(shown.hue, shown.saturation - step)
        }
    }
}
