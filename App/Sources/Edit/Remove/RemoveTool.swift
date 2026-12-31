import CoreGraphics
import Foundation
import LightCraftBridge
import Observation

/// The Remove tool of one editor: what touches do, and what its overlay and panel share.
@Observable
final class RemoveTool {
    /// What a finger can take hold of.
    nonisolated enum Grip: Equatable, Sendable { case source(Int), spot(Int), eye(Int) }

    @ObservationIgnored private unowned let editor: EditorModel
    @ObservationIgnored let live: LiveEdit
    @ObservationIgnored let painter = StrokePainter()
    private var library: LibraryModel { editor.library }

    var mode = RemoveMode.remove
    /// Size and feather of the next spot.
    var brush = Brush(size: 0.015, feather: 50) {
        // (a selected spot shows its own size)
        didSet { if brush != oldValue, selected == nil || palette != nil { preview.changed() } }
    }
    let preview = BrushPreview()
    var opacity = 100.0
    /// Small marks stand out: 0 to 100, `nil` shows the photo as it is.
    var threshold: Double?
    var sensitivity = 50.0
    var note: String?
    var palette: CGPoint?
    var eye: Int?
    private(set) var isSearching = false
    /// Where the finger has moved the spot or its source, on the photo, ahead of the engine.
    private(set) var moved: (grip: Grip, by: Position)?

    private enum Action {
        case paint
        case grip(Grip, from: Position, hasMoved: Bool)
        case eye(from: Position, at: CGPoint)
    }
    @ObservationIgnored private var action: Action?

    init(editor: EditorModel) {
        self.editor = editor
        live = LiveEdit(library: editor.library)
    }

    // MARK: State

    private var edits: Edits? { library.develop?.photo == editor.photo ? library.edits : nil }
    var spots: [Edits.Spot] { edits?.spots ?? [] }
    var eyes: [JSON] { edits?.red_eye ?? [] }
    var selected: Int? { library.state.activeSpot.flatMap { spots.indices.contains($0) ? $0 : nil } }
    var spot: Edits.Spot? { selected.map { spots[$0] } }
    var overlay: Overlay { threshold.map { .spots(threshold: UInt8($0.clamped(to: 0...100))) } ?? .none }

    /// A spot's points on screen, and those its repair is taken from.
    func places(of index: Int) -> (target: [CGPoint], source: [CGPoint]?, radius: Double) {
        guard spots.indices.contains(index) else { return ([], nil, 0) }
        let spot = spots[index]
        var target = spot.points.map { Position(x: $0.x, y: $0.y) }
        var offset = spot.source_offset.map { Position(x: $0.x, y: $0.y) }
        if let moved {
            if moved.grip == .spot(index) { target = target.map { Position(x: $0.x + moved.by.x, y: $0.y + moved.by.y) } }
            if moved.grip == .source(index) { offset = offset.map { Position(x: $0.x + moved.by.x, y: $0.y + moved.by.y) } }
        }
        let source = offset.map { o in target.map { Position(x: $0.x + o.x, y: $0.y + o.y) } }
        return (
            editor.onScreen(photo: target, .image).compactMap { $0 }, source.map { editor.onScreen(photo: $0, .image).compactMap { $0 } },
            spot.size * editor.longEdgeOnScreen
        )
    }

    func place(ofEye index: Int) -> (at: CGPoint, radius: Double)? {
        guard eyes.indices.contains(index), let x = eyes[index]["center"]["x"].double, let y = eyes[index]["center"]["y"].double,
            let at = editor.onScreen(photo: [Position(x: x, y: y)], .image).first ?? nil
        else { return nil }
        return (at, (eyes[index]["rx"].double ?? 0) * editor.longEdgeOnScreen)
    }

    /// What is under a finger: the selected spot's own handles before the others, however small they are on screen.
    func grip(at p: CGPoint) -> Grip? {
        if mode.isEye { return nearest(p, eyes.indices.compactMap { i in place(ofEye: i).map { (Grip.eye(i), $0.at) } }) }
        if let selected {
            let places = places(of: selected)
            var ends = places.target.map { (Grip.spot(selected), $0) }
            if spot?.mode != "fill" { ends += (places.source ?? []).map { (Grip.source(selected), $0) } }
            if let grip = nearest(p, ends, within: max(24, places.radius)) { return grip }
        }
        return nearest(p, spots.indices.flatMap { i in places(of: i).target.map { (Grip.spot(i), $0) } }, within: 20)
    }

    // MARK: Touches

    func touch(_ touch: LoupeTouch) {
        switch touch.phase {
        case .began: begin(touch)
        case .moved: move(touch)
        case .ended, .cancelled: end(touch)
        }
    }

    private func onPhoto(_ touch: LoupeTouch) -> Position? { editor.onPhoto([touch.position], .image).first }

    private func begin(_ touch: LoupeTouch) {
        (palette, note) = (nil, nil)
        guard let p = onPhoto(touch) else { return }
        if let grip = grip(at: touch.location) {
            action = .grip(grip, from: p, hasMoved: false)
            switch grip {
            case .spot(let index): if index != selected { library.run(.selectSpot(index)) }
            case .eye(let index): eye = index
            case .source: break
            }
        } else if mode.isEye {
            action = .eye(from: p, at: touch.location)
        } else {
            action = .paint
            painter.begin(withoutPressure(touch), brush: brush, erases: false, in: editor)
        }
    }

    /// (a spot is as wide everywhere as it is anywhere)
    private func withoutPressure(_ touch: LoupeTouch) -> LoupeTouch {
        var touch = touch
        for i in touch.samples.indices { touch.samples[i].pressure = nil }
        for i in touch.predicted.indices { touch.predicted[i].pressure = nil }
        return touch
    }

    private func move(_ touch: LoupeTouch) {
        switch action {
        case .paint: painter.move(withoutPressure(touch))
        case .grip(let grip, let from, let hasMoved):
            guard let p = onPhoto(touch) else { return }
            let by = Position(x: p.x - from.x, y: p.y - from.y)
            if !hasMoved {
                guard hypot(by.x * editor.frame.width, by.y * editor.frame.height) > 4 else { return }
                startMoving(grip)
                action = .grip(grip, from: from, hasMoved: true)
            }
            moved = (grip, by)
            send(grip)
        case .eye, nil: break
        }
    }

    /// What the engine was told already, since it takes a spot's moves one by one.
    @ObservationIgnored private var sent = Position(x: 0, y: 0)
    @ObservationIgnored private var offset = Position(x: 0, y: 0)

    private func startMoving(_ grip: Grip) {
        sent = Position(x: 0, y: 0)
        if case .source(let index) = grip, let o = spots[index].source_offset { offset = Position(x: o.x, y: o.y) }
        live.begin()
    }

    private func send(_ grip: Grip) {
        live.step { [weak self] in
            guard let self, let by = moved?.by else { return nil }
            switch grip {
            case .source(let index): return .spotSource(index, offset.x + by.x, offset.y + by.y)
            case .spot(let index):
                let step = (x: by.x - sent.x, y: by.y - sent.y)
                sent = by
                return .moveSpot(index, by: step.x, step.y)
            case .eye: return nil // (the engine has no command to move one)
            }
        }
    }

    private func end(_ touch: LoupeTouch) {
        let done = touch.phase == .ended
        if done, case .grip = action { move(touch) }
        defer { action = nil }
        switch action {
        case .paint:
            guard let dabs = painter.end(withoutPressure(touch)) else { return }
            let points = editor.onPhoto(dabs.map(\.position), .image)
            library.run(.addSpot(mode, points, size: painter.size, feather: brush.feather, opacity: opacity))
        case .grip(_, _, hasMoved: true):
            if !done { live.run(.cancelInteraction) }
            live.end()
            live.then { [weak self] in
                Task {
                    try? await Task.sleep(for: .milliseconds(150))
                    if self?.action == nil { self?.moved = nil }
                }
            }
        case .eye(let from, let at) where done:
            let radius = hypot(touch.location.x - at.x, touch.location.y - at.y) / max(editor.longEdgeOnScreen, 1)
            library.run(.addEye(from, radius: radius > 0.005 ? radius : 0.02, pet: mode == .petEye))
            eye = eyes.count
        default: break
        }
    }

    // MARK: Buttons

    func change(_ field: String, _ value: Double) {
        guard let selected else { return }
        live.step { .changeSpot(selected, field, JSON(value)) }
    }

    func setMode(_ new: RemoveMode) {
        mode = new
        // The selected spot follows, so methods can be compared on it.
        if let selected, !new.isEye, spots[selected].mode != new.rawValue { library.run(.changeSpot(selected, "mode", JSON(new.rawValue))) }
    }

    func deleteSelected() {
        if mode.isEye {
            if let eye, eyes.indices.contains(eye) { library.run(.deleteEye(eye)) }
            eye = nil
        } else if let selected {
            library.run(.deleteSpot(selected))
        }
    }

    nonisolated enum Search: Sendable { case dust, film, blemishes }
    private nonisolated struct Found: Decodable, Sendable { let added: Int; let faces: Int?; let capped: Bool?; let truncated: Bool? }

    /// Find marks and repair them.
    func find(_ what: Search) async {
        guard !isSearching else { return }
        (isSearching, note) = (true, nil)
        defer { isSearching = false }
        if what == .blemishes {
            guard let models = await library.ask(.faceModels, as: FaceModels.self) else { return }
            guard models.models.contains(where: { $0.isDetector && $0.installed }) else {
                return note = String(localized: "Blemishes are looked for on faces. Set up Find People in the library's sidebar first.")
            }
        }
        let call: Call =
            switch what {
            case .dust: .findDust(sensitivity)
            case .film: .findFilmDefects(sensitivity)
            case .blemishes: .findBlemishes(sensitivity)
            }
        guard let found = await library.ask(call, as: Found.self) else { return }
        if found.faces == 0 { return note = String(localized: "No face was found in this photo.") }
        note = found.added == 0 ? String(localized: "Nothing to repair was found.") : String(localized: "Spots repaired: \(found.added)")
        if found.capped == true || found.truncated == true { note? += " " + String(localized: "There are more. Search again, or crop to a part of the photo first.") }
    }

    /// `false`: nothing to do for it now.
    func act(_ action: PencilAction, at tip: CGPoint?) -> Bool {
        guard action == .showPalette else { return false }
        palette = palette == nil ? tip ?? CGPoint(x: editor.frame.midX, y: editor.frame.midY) : nil
        return true
    }

    nonisolated deinit {}
}
