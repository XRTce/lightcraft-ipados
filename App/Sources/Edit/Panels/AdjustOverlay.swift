import LightCraftBridge
import SwiftUI

/// What the Edit panel's tools do on the photo: pick a spot, drag a tone or colour, paint sharpness.
struct AdjustOverlay: View {
    let editor: EditorModel
    @State private var live: LiveEdit
    /// The finger while it picks or paints, in the loupe's coordinates.
    @State private var finger: CGPoint?
    /// Of the spot under the finger, in percent.
    @State private var sample: [Double]?
    @State private var drag = TonalDrag()
    /// What the drag moved, to name it.
    @State private var moved: DevelopControl?
    @State private var stroke: [LoupeTouch.Sample] = []

    private var library: LibraryModel { editor.library }

    init(editor: EditorModel) {
        self.editor = editor
        _live = State(initialValue: LiveEdit(library: editor.library))
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear.allowsHitTesting(false)
            if let aim = editor.adjust.aim {
                if case .blurBrush(let sharp) = aim { brush(sharp) }
                if let finger, aim.isPicker { Magnifier(editor: editor, point: finger, sample: sample) }
                hint(aim)
            }
        }
        .onChange(of: editor.adjust.aim, initial: true) { aimed() }
        .onChange(of: editor.photo) { editor.adjust.aim = nil }
        .onChange(of: library.develop?.controls) { if drag.isActive { nameMoved() } }
        .task(id: finger.map { [$0.x, $0.y] }) { await readSample() }
    }

    private func aimed() {
        (finger, sample, moved, stroke) = (nil, nil, nil, [])
        guard let aim = editor.adjust.aim else {
            editor.onTouch = nil
            return
        }
        editor.onTouch = { touch in
            switch aim {
            case .curve, .mixer: adjust(aim, touch)
            case .blurBrush(let sharp): paint(sharp, touch)
            default: pick(aim, touch)
            }
        }
    }

    // MARK: Picking

    private func pick(_ aim: Aim, _ touch: LoupeTouch) {
        switch touch.phase {
        case .began, .moved: finger = touch.location
        case .cancelled: finger = nil
        case .ended:
            finger = nil
            pick(aim, at: touch.position)
        }
    }

    private nonisolated struct Picked: Decodable, Sendable { let index: Int }

    private func pick(_ aim: Aim, at place: Position) {
        guard let p = inside(place) else { return }
        editor.adjust.aim = nil
        switch aim {
        case .whiteBalance: library.run(.pickWhiteBalance(p))
        case .mixerNeutral: library.run(.pickMixerNeutral(p))
        case .filmBase: library.run(.pickFilm("base", p))
        case .filmGray: library.run(.pickFilm("gray", p))
        case .pointColor:
            Task { if let picked = await library.ask(.addPointColor(p), as: Picked.self) { editor.adjust.pointColor = picked.index } }
        case .curve, .mixer, .blurBrush: break
        }
    }

    /// The place in the photo; `nil` beside the picture.
    private func inside(_ place: Position) -> Position? {
        guard (0...1).contains(place.x), (0...1).contains(place.y) else { return nil }
        return editor.onPhoto([place], .image).first
    }

    private nonisolated struct Sampled: Decodable, Sendable { let rgb: [Double] }

    private func readSample() async {
        guard let finger, editor.adjust.aim?.isPicker == true, let p = inside(editor.onPicture(finger)) else { return sample = nil }
        // (off the photo's edge there is nothing to read, which is no failure)
        let read = try? await library.engine?.ask(.sampleWhiteBalance(p), as: Sampled.self)
        if !Task.isCancelled { sample = read?.rgb }
    }

    // MARK: Dragging a tone or colour

    /// Whole steps: half a step per point upwards.
    private struct TonalDrag {
        var place: Position?
        var from = 0.0
        var wanted = 0.0
        var sent = 0.0
        var before: [String: Double] = [:]
        var isActive: Bool { place != nil }

        mutating func next() -> Double? {
            guard wanted != sent else { return nil }
            defer { sent = wanted }
            return wanted - sent
        }
    }

    private func adjust(_ aim: Aim, _ touch: LoupeTouch) {
        switch touch.phase {
        case .began:
            guard let place = inside(touch.position) else { return }
            let values = (library.develop?.controls ?? []).map { ($0.id, $0.value) }
            drag = TonalDrag(place: place, from: touch.location.y, before: Dictionary(values) { $1 })
            moved = nil
            live.begin()
        case .moved:
            guard let place = drag.place else { return }
            drag.wanted = ((drag.from - touch.location.y) * 0.5).rounded()
            live.step {
                guard let delta = drag.next() else { return nil }
                if case .mixer(let property) = aim { return .adjustMixer(at: place, property, by: delta) }
                return .adjustCurve(at: place, editor.adjust.curveChannel, by: delta)
            }
        case .ended, .cancelled:
            guard drag.isActive else { return }
            live.end()
            live.then { drag = TonalDrag() }
        }
    }

    /// The slider that moved most, whose band the mixer then shows.
    private func nameMoved() {
        let changed = (library.develop?.controls ?? []).map { ($0, abs($0.value - (drag.before[$0.id] ?? $0.value))) }
        guard let most = changed.max(by: { $0.1 < $1.1 }), most.1 > 0 else { return }
        moved = most.0
        let parts = most.0.id.split(separator: ".")
        if parts.count == 3, parts[0] == "mixer" { editor.adjust.mixerBand = String(parts[1]) }
    }

    // MARK: Painting

    private func paint(_ sharp: Bool, _ touch: LoupeTouch) {
        switch touch.phase {
        case .began: stroke = touch.samples
        case .moved: stroke += touch.samples
        case .cancelled: stroke = []
        case .ended:
            stroke += touch.samples
            let points = editor.onPhoto(stroke.map(\.position), .image)
            let pressure = stroke.compactMap(\.pressure)
            let drawn = stroke.count
            guard points.count == stroke.count else { return stroke = [] }
            live.run(.blurStroke(
                sharp: sharp, points, pressure: pressure.count == points.count ? pressure : nil, size: editor.adjust.blurBrushSize,
                erase: editor.adjust.erasesBlur))
            live.then { if stroke.count == drawn { stroke = [] } }
        }
    }

    private func brush(_ sharp: Bool) -> some View {
        let width = editor.adjust.blurBrushSize * 2 * editor.longEdgeOnScreen
        let color = editor.adjust.erasesBlur ? Color.white : sharp ? .green : .blue
        let points = stroke.map { editor.onScreen($0.position) }
        let hover = editor.hover
        return Canvas { context, _ in
            var line = Path()
            line.addLines(points.count == 1 ? [points[0], points[0]] : points)
            context.stroke(line, with: .color(color.opacity(0.4)), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            if let at = points.last ?? hover {
                let ring = CGRect(x: at.x - width / 2, y: at.y - width / 2, width: width, height: width)
                context.stroke(Path(ellipseIn: ring), with: .color(.white), lineWidth: 1.5)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: The bar

    private func hint(_ aim: Aim) -> some View {
        HStack {
            if let moved, !aim.isPicker {
                Text(verbatim: "\(name(moved)) \(Int(moved.value).formatted(.number.sign(strategy: .always(includingZero: false))))").monospacedDigit()
            } else {
                Text(aim.hint)
            }
            Button("Done") { editor.adjust.aim = nil }
                .buttonStyle(.borderedProminent).foregroundStyle(Design.onAccent)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("aim-done")
            if aim.isPicker {
                // Without sight of the spot, the middle is the one place that can be aimed at by zooming and panning.
                Button("Pick the Middle") { pick(aim, at: middle) }.buttonStyle(.bordered)
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 12)
        .frame(minHeight: 52)
        .background(.regularMaterial, in: .capsule)
        .padding(.top, 8)
    }

    private var middle: Position {
        let seen = editor.visibleFrame
        return editor.onPicture(CGPoint(x: seen.midX, y: seen.midY))
    }

    private func name(_ control: DevelopControl) -> String {
        let parts = control.id.split(separator: ".")
        guard parts.count == 3, parts[0] == "mixer" else { return translated(control.label) }
        return "\(translated(parts[1].capitalized)): \(translated(control.label))"
    }
}

private extension Aim {
    var hint: LocalizedStringKey {
        switch self {
        case .whiteBalance: "Tap something that should be neutral gray."
        case .mixerNeutral: "Tap something that should have no color."
        case .filmBase: "Tap the unexposed film."
        case .filmGray: "Tap something that should be gray."
        case .pointColor: "Tap the color to change."
        case .curve: "Drag up or down on a tone."
        case .mixer: "Drag up or down on a color."
        case .blurBrush(sharp: true): "Paint what stays sharp."
        case .blurBrush(sharp: false): "Paint what blurs."
        }
    }
}

/// The photo around the finger, enlarged, with the spot in the middle and its colour.
private struct Magnifier: View {
    let editor: EditorModel
    let point: CGPoint
    let sample: [Double]?
    private let side = 130.0
    private let scale = 5.0

    var body: some View {
        // Above the finger; below it where there is no room.
        let y = point.y > side + 70 ? point.y - side * 0.5 - 60 : point.y + side * 0.5 + 60
        VStack(spacing: 4) {
            Canvas { context, box in
                let frame = editor.frame
                let whole = CGRect(
                    x: box.width / 2 - (point.x - frame.minX) * scale, y: box.height / 2 - (point.y - frame.minY) * scale,
                    width: frame.width * scale, height: frame.height * scale)
                PictureDrawing(whole: editor.picture, detail: editor.detail).draw(in: context, whole, smooth: false)
                let middle = CGRect(x: box.width / 2 - 6, y: box.height / 2 - 6, width: 12, height: 12)
                context.stroke(Path(middle), with: .color(.black), lineWidth: 3)
                context.stroke(Path(middle), with: .color(.white), lineWidth: 1.5)
            }
            .frame(width: side, height: side)
            .background(.black)
            .clipShape(.circle)
            .overlay { Circle().stroke(.white, lineWidth: 2) }
            if let sample, sample.count == 3 {
                Text("R \(Int(sample[0])) G \(Int(sample[1])) B \(Int(sample[2]))").font(.caption).monospacedDigit().badge()
            }
        }
        .shadow(radius: 6)
        .position(x: point.x, y: y)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
