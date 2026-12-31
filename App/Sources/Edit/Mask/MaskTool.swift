import CoreGraphics
import Foundation
import LightCraftBridge
import Observation

/// How the selection is shown on the photo. Kept across launches.
nonisolated struct SelectionDisplay: Codable, Equatable, Sendable {
    enum Style: String, Codable, CaseIterable, Identifiable, Sendable {
        case color, colorOnGray, photoOnBlack, photoOnWhite, whiteOnBlack
        var id: String { rawValue }
        var hasColor: Bool { self == .color || self == .colorOnGray }
    }
    static let colors: [UInt32] = [0xFF2828, 0x28E060, 0x2878FF, 0xFFD028, 0xFF40FF]

    var style = Style.color
    /// `0xRRGGBB`
    var color = colors[0]
    var opacity = 50.0
    /// Every visible mask, not only the selected one.
    var all = false
    var pins = true

    private static let key = "mask.display"
    static var kept: Self { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self() }
    func keep() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key) }

    /// `mask`: the selected one. `strength`: less than 1 while it fades.
    func overlay(of mask: Int?, strength: Double = 1) -> Overlay {
        let view: MaskView =
            switch style {
            case .color: .color
            case .colorOnGray: .colorOnGray
            case .photoOnBlack: .photoOnBlack
            case .photoOnWhite: .photoOnWhite
            case .whiteOnBlack: .whiteOnBlack
            }
        let opacity = UInt8((opacity * strength).clamped(to: 0...100))
        if all { return .mask(id: nil, view: view, tint: color, opacity: opacity) }
        return mask.flatMap(UInt16.init(exactly:)).map { .mask(id: $0, view: view, tint: color, opacity: opacity) } ?? .none
    }
}

/// The mask tool of one editor: what touches do, and what its overlay and panel share.
@Observable
final class MaskTool {
    /// What the next touch on the photo does.
    enum Hand: Equatable {
        case brush
        /// Draws a new gradient.
        case gradient(radial: Bool, MaskOp?)
        case object(MaskOp?)
        /// More of the selected object, or less.
        case correctObject(adds: Bool)
        case colors
        case pointColor
    }

    @ObservationIgnored private unowned let editor: EditorModel
    @ObservationIgnored let live: LiveEdit
    @ObservationIgnored let painter = StrokePainter()
    private var library: LibraryModel { editor.library }

    /// `nil`: touches only take hold of handles and pins, and pan elsewhere.
    var hand: Hand? { didSet { editor.isDrawing = hand == .brush } }
    var erases = false
    var brush: Brush {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(brush), forKey: "mask.brush")
            if hand == .brush, brush != oldValue { preview.changed() }
        }
    }
    let preview = BrushPreview()
    /// Show where the mask works.
    var showsTint = true
    /// It is shown just now because a slider changes where it works: how strongly, from 1 down to nothing.
    private(set) var glimpse: Double?
    @ObservationIgnored private var fading: Task<Void, Never>?
    @ObservationIgnored private var isShaping = false
    var display = SelectionDisplay.kept { didSet { display.keep() } }
    /// The photo is shown as it would be without any mask.
    var hidesMasks = false
    /// The component whose handles are shown; `nil`: the last one.
    var component: Int?
    var note: String?
    private(set) var isSearching = false
    /// The system loads its model for tapped objects, once.
    private(set) var isLoadingModel = false
    /// The Pencil's palette is open at this place of the loupe.
    var palette: CGPoint?
    /// The gradient under the finger, ahead of the engine.
    private(set) var dragged: Gradient?
    /// The area colours are taken from, on the picture.
    private(set) var area: (from: Position, to: Position)?

    private enum Action {
        case drawGradient(from: Position, at: CGPoint, radial: Bool, op: MaskOp?, component: Int, isMade: Bool)
        case handle(Gradient.Handle, Gradient, mask: Int, component: Int, from: Position, roll: PencilRoll?, hasMoved: Bool)
        case strokes(JSON, mask: Int, component: Int, from: Position)
        case takeColors
        case pin(Int, from: Position, at: CGPoint)
    }
    @ObservationIgnored private var action: Action?
    @ObservationIgnored private var wasSnapped = false

    init(editor: EditorModel) {
        self.editor = editor
        live = LiveEdit(library: editor.library)
        brush = UserDefaults.standard.data(forKey: "mask.brush").flatMap { try? JSONDecoder().decode(Brush.self, from: $0) } ?? Brush()
    }

    // MARK: State

    var masks: [Edits.Mask] { library.develop?.photo == editor.photo ? library.edits?.masks ?? [] : [] }
    var mask: Edits.Mask? { masks.first { $0.id == library.state.activeMask } }
    var componentIndex: Int? {
        guard let mask, !mask.components.isEmpty else { return nil }
        return component.flatMap { mask.components.indices.contains($0) ? $0 : nil } ?? mask.components.count - 1
    }
    var scale: PhotoScale? { editor.photoSize.map(PhotoScale.init) }

    /// The gradient with handles, as it is now under the finger.
    var gradient: Gradient? {
        if let dragged { return dragged }
        guard let mask, mask.visible, let componentIndex else { return nil }
        return Gradient(mask.components[componentIndex].shape)
    }

    var overlay: Overlay {
        if hidesMasks, glimpse == nil { return .withoutMasks }
        guard !masks.isEmpty, let strength = showsTint ? 1 : glimpse else { return .none }
        return display.overlay(of: mask?.id, strength: strength)
    }

    // MARK: Making masks

    func add(_ kind: MaskKind, op: MaskOp?) {
        (component, note, showsTint, hidesMasks) = (nil, nil, true, false)
        switch kind {
        case .brush:
            library.run(.addMask(.brush, op: op))
            erases = false
            hand = .brush
        case .linear, .radial: hand = .gradient(radial: kind == .radial, op)
        case .object:
            hand = .object(op)
            // (so it is there when the person has found the object)
            if TapObject.isSupported { Task { try? await TapObject.prepare() } }
        case .colorRange:
            library.run(.addMask(.colorRange, op: op))
            hand = .colors
        case .luminanceRange:
            library.run(.addMask(.luminanceRange, op: op))
            hand = nil
        case .sky:
            hand = nil
            Task { await addSky(op) }
        case .subject, .background, .people:
            hand = nil
            Task { await find(kind, op, at: nil) }
        }
    }

    private nonisolated struct Found: Decodable, Sendable { let legacySky: Bool? }

    private func addSky(_ op: MaskOp?) async {
        isSearching = true
        defer { isSearching = false }
        if await library.ask(.addMask(.sky, op: op), as: Found.self)?.legacySky == true {
            note = String(localized: "The sky was found by its light and place. Check its edge, and correct it with the brush.")
        }
    }

    /// Select what stands out in the photo, or what is at `point` (of the masks' coordinates).
    private func find(_ kind: MaskKind, _ op: MaskOp?, at point: Position?) async {
        guard let engine = library.engine, let photo = editor.photo, !isSearching else { return }
        isSearching = true
        defer { isSearching = false }
        let (looked, name): (FoundKind, String) =
            switch kind {
            case .people: (.people, String(localized: "People"))
            case .background: (.background, String(localized: "Background"))
            case .object: (.object, String(localized: "Object"))
            default: (.subject, String(localized: "Subject"))
            }
        let found: Coverage
        do {
            let source = try await engine.maskSource(photo, longEdge: 1536)
            if let point, let object = try? await tapped(source, [point]) {
                found = object
            } else {
                found = try await FindSubject.coverage(of: source, looked, at: point)
            }
        } catch let nothing as FindSubject.NothingFound {
            if photo == editor.photo { note = lacksModel ? Self.noModel : nothing.localizedDescription }
            return
        } catch {
            // (the system's recognition does not run everywhere, for one not in every simulator)
            guard photo == editor.photo else { return }
            if kind == .subject || kind == .background {
                library.run(.addMask(kind, op: op))
                note = String(localized: "This device can't recognize subjects, so it was estimated. Check its edge, and correct it with the brush.")
            } else {
                note = String(localized: "This device can't recognize that: \(error.localizedDescription)")
            }
            return
        }
        guard photo == editor.photo else { return }
        await library.report { try await engine.addMask(photo, looked, op: op, at: point, name: name, found: found) }
        if kind == .object { hand = nil }
    }

    private static var noModel: String {
        String(localized: "The system could not load its model for tapped objects, so only what stands out is found. Check the internet connection and try again.")
    }
    /// The last tap had to do without the model.
    @ObservationIgnored private var lacksModel = false

    /// The object the points lie on. `nil`: this iPad has no model for it now, or it found nothing.
    private func tapped(_ source: CGImage, _ points: [Position], excluding: [Position] = []) async throws -> Coverage? {
        lacksModel = false
        guard TapObject.isSupported else { return nil }
        do {
            // (it is there at once, but for the first time)
            let slow = Task {
                try await Task.sleep(for: .seconds(1))
                isLoadingModel = true
            }
            defer {
                slow.cancel()
                isLoadingModel = false
            }
            try await TapObject.prepare()
        } catch is TapObject.NoModel {
            lacksModel = true
            return nil
        }
        return try await TapObject.coverage(of: source, at: points, excluding: excluding)
    }

    /// The selected component is an object that more taps can correct.
    var canCorrectObject: Bool {
        guard TapObject.isSupported, let mask, let componentIndex else { return false }
        let shape = mask.components[componentIndex].shape
        return shape["kind"] == "object" && !shape["hint"].array.isEmpty
    }

    /// Select the object anew, with `point` on it or not.
    private func correctObject(adds: Bool, at point: Position) async {
        guard canCorrectObject, let mask, let index = componentIndex, let engine = library.engine, let photo = editor.photo else { hand = nil; return }
        guard !isSearching else { return }
        isSearching = true
        defer { isSearching = false }
        note = nil
        let shape = mask.components[index].shape
        func points(_ key: String) -> [Position] {
            shape[key].array.compactMap { p in p["x"].double.flatMap { x in p["y"].double.map { Position(x: x, y: $0) } } }
        }
        let (on, off) = corrected(on: points("hint"), off: points("exclude"), adds: adds, at: point)
        await library.report {
            let source = try await engine.maskSource(photo, longEdge: 1536)
            let found = try await tapped(source, on, excluding: off)
            guard photo == editor.photo else { return }
            guard let found else {
                note = lacksModel ? Self.noModel : String(localized: "Nothing would be left of the object, so it stays as it was.")
                return
            }
            try await engine.correctObject(photo, mask: mask.id, component: index, points: on, excluding: off, found: found)
        }
    }

    func copyToSelected(_ mask: Edits.Mask) async {
        guard let engine = library.engine, let photo = editor.photo else { return }
        let others = library.state.selection.ids.filter { $0 != photo }
        await library.report {
            let count = try await engine.copyMask(mask.id, of: photo, to: others)
            note = String(localized: "Photos that got “\(translated(mask.name))”: \(count)")
        }
    }

    // MARK: Sliders

    /// Around a slider drag. `tintStays`: the slider changes where the mask works, not what it does.
    func drag(_ on: Bool, tintStays: Bool = false) {
        if on {
            fading?.cancel()
            glimpse = tintStays ? 1 : nil
            if !tintStays { showsTint = false }
        } else if glimpse != nil {
            fade()
        }
        isShaping = on && tintStays
        on ? live.begin() : live.end()
    }

    /// The selection goes away a moment after it was changed, if the person does not have it shown anyway.
    private func fade() {
        fading?.cancel()
        // (only a colour can be there by half)
        let steps = display.style.hasColor && !showsTint ? [0.6, 0.3, 0.1] : []
        fading = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            for step in steps where !Task.isCancelled {
                self?.glimpse = step
                try? await Task.sleep(for: .milliseconds(70))
            }
            if !Task.isCancelled { self?.glimpse = nil }
        }
    }

    /// For a value that was typed: there is no drag around it.
    private func showChange() {
        guard !isShaping else { return }
        glimpse = 1
        fade()
    }

    func refine(_ value: Double) {
        guard let mask else { return }
        live.step { .refineMask(mask.id, value) }
        showChange()
    }
    func adjust(_ key: String, _ value: Double) {
        guard let mask else { return }
        live.step { .adjustMask(mask.id, [key: JSON(value)]) }
    }
    func set(_ field: String, _ value: Double) {
        guard let mask, let componentIndex, case .object(var shape) = mask.components[componentIndex].shape else { return }
        shape[field] = JSON(value)
        live.step { .updateMask(mask.id, component: componentIndex, shape: .object(shape)) }
        showChange()
    }

    // MARK: Touches

    /// Pins of the masks that are drawn by hand: where, of which mask and component.
    var pins: [(at: CGPoint, mask: Edits.Mask, component: Int)] {
        guard display.pins else { return [] }
        return masks.flatMap { mask in
            mask.components.enumerated().compactMap { index, component in
                let p = Gradient(component.shape)?.middle ?? Self.firstPoint(component.shape)
                guard let p, let at = editor.onScreen(photo: [p], .mask).first ?? nil else { return nil }
                return (at, mask, index)
            }
        }
    }
    private static func firstPoint(_ shape: JSON) -> Position? {
        let p = shape["kind"] == "brush" ? shape["strokes"].array.first?["points"].array.first : shape["hint"].array.first
        guard let x = p?["x"].double, let y = p?["y"].double else { return nil }
        return Position(x: x, y: y)
    }

    func handles(of gradient: Gradient) -> [(handle: Gradient.Handle, at: CGPoint)] {
        guard let scale, editor.longEdgeOnScreen > 0 else { return [] }
        return Gradient.Handle.allCases.compactMap { handle in
            guard let p = gradient.position(handle, on: scale, gap: 32 / editor.longEdgeOnScreen),
                let at = editor.onScreen(photo: [p], .mask).first ?? nil
            else { return nil }
            return (handle, at)
        }
    }

    private func handle(at p: CGPoint) -> Gradient.Handle? { gradient.flatMap { nearest(p, handles(of: $0).map { ($0.handle, $0.at) }) } }
    private func pin(at p: CGPoint) -> Int? { nearest(p, pins.enumerated().map { ($0.offset, $0.element.at) }) }

    func grabs(_ p: CGPoint) -> Bool { hand != nil || handle(at: p) != nil || pin(at: p) != nil }

    func touch(_ touch: LoupeTouch) {
        if hand == .brush { return paint(touch) }
        switch touch.phase {
        case .began: begin(touch)
        case .moved: move(touch)
        case .ended, .cancelled: end(touch)
        }
    }

    private func paint(_ touch: LoupeTouch) {
        switch touch.phase {
        case .began:
            palette = nil
            painter.begin(touch, brush: brush, erases: erases, in: editor)
        case .moved: painter.move(touch)
        case .ended, .cancelled:
            guard let dabs = painter.end(touch) else { return }
            var brush = brush
            brush.size = painter.size
            let points = editor.onPhoto(dabs.map(\.position), .mask)
            library.run(.brushStroke(mask: mask?.id, dabs, at: points, brush: brush, erase: erases))
        }
    }

    /// -1 where the picture shows the photo mirrored: what turns clockwise on screen turns the other way on the photo.
    private var turningSense: Double {
        let p = editor.onPhoto([Position(x: 0.5, y: 0.5), Position(x: 0.51, y: 0.5), Position(x: 0.5, y: 0.51)], .mask)
        guard p.count == 3 else { return 1 }
        return (p[1].x - p[0].x) * (p[2].y - p[0].y) < (p[1].y - p[0].y) * (p[2].x - p[0].x) ? -1 : 1
    }

    private func onMask(_ touch: LoupeTouch) -> Position? { editor.onPhoto([touch.position], .mask).first }

    private func begin(_ touch: LoupeTouch) {
        palette = nil
        guard let p = onMask(touch) else { return }
        switch hand {
        case .gradient(let radial, let op):
            let index = op == nil ? 0 : mask?.components.count ?? 0
            action = .drawGradient(from: p, at: touch.location, radial: radial, op: op, component: index, isMade: false)
        case .colors, .pointColor, .object, .correctObject:
            action = .takeColors
            area = (touch.position, touch.position)
        case .brush, nil:
            if let gradient, let mask, let componentIndex, let handle = handle(at: touch.location) {
                let roll = touch.isPencil && handle == .body && PencilSettings.rollTurns ? touch.samples.last.map { PencilRoll($0.roll) } : nil
                action = .handle(handle, gradient, mask: mask.id, component: componentIndex, from: p, roll: roll, hasMoved: false)
            } else if let pin = pin(at: touch.location) {
                action = .pin(pin, from: p, at: touch.location)
            }
        }
    }

    private func move(_ touch: LoupeTouch) {
        guard let p = onMask(touch), let scale else { return }
        switch action {
        case .drawGradient(let from, let at, let radial, let op, let component, let isMade):
            guard isMade || hypot(touch.location.x - at.x, touch.location.y - at.y) > 8 else { return }
            let shape = Gradient.drawn(radial: radial, from: from, to: p, on: scale)
            dragged = shape
            if isMade {
                live.step { .updateMask(nil, component: component, shape: shape.json) }
            } else {
                live.begin()
                live.run(.addMask(shape, op: op))
                action = .drawGradient(from: from, at: at, radial: radial, op: op, component: component, isMade: true)
            }
        case .handle(let handle, let start, let mask, let component, let from, var roll, let hasMoved):
            var (shape, snapped) = start.dragged(handle, from: from, to: p, on: scale)
            if let radians = touch.samples.last?.roll { roll?.moved(to: radians) }
            // (nobody holds the barrel quite still)
            if let roll, abs(roll.degrees) > 4 { shape = shape.turned(by: (roll.degrees - (roll.degrees > 0 ? 4 : -4)) * turningSense, on: scale) }
            if snapped, !wasSnapped { editor.pencil.snapped(touch.location) }
            wasSnapped = snapped
            dragged = shape
            if !hasMoved { live.begin() }
            action = .handle(handle, start, mask: mask, component: component, from: from, roll: roll, hasMoved: true)
            live.step { .updateMask(mask, component: component, shape: shape.json) }
        case .takeColors: area?.to = touch.position
        case .pin(let index, let from, let at):
            // Pulled, a pin moves its gradient or strokes, selected or not.
            guard hypot(touch.location.x - at.x, touch.location.y - at.y) > 8, pins.indices.contains(index) else { return }
            let pin = pins[index]
            let kept = pin.mask.components[pin.component].shape
            if let shape = Gradient(kept) {
                action = .handle(.body, shape, mask: pin.mask.id, component: pin.component, from: from, roll: nil, hasMoved: false)
            } else if kept["kind"] == "brush" {
                live.begin()
                action = .strokes(kept, mask: pin.mask.id, component: pin.component, from: from)
            } else {
                return
            }
            library.run(.selectMask(pin.mask.id))
            component = pin.component
            move(touch)
        case .strokes(let shape, let mask, let component, let from):
            live.step { .updateMask(mask, component: component, shape: movedStrokes(shape, by: (p.x - from.x, p.y - from.y))) }
        case nil: break
        }
    }

    private func end(_ touch: LoupeTouch) {
        let done = touch.phase == .ended
        if done { move(touch) }
        defer { (action, area, wasSnapped) = (nil, nil, false) }
        switch action {
        case .drawGradient(let from, _, let radial, let op, _, let isMade):
            if isMade {
                finishDrag(keep: done)
            } else if done, let scale {
                // A tap makes one of a usual size.
                let shape: Gradient =
                    radial
                    ? .radial(.init(center: from, rx: 0.12, ry: 0.12))
                    : .linear(start: scale.moved(from, by: (0, -0.1)), end: scale.moved(from, by: (0, 0.1)))
                library.run(.addMask(shape, op: op))
            }
            if done { hand = nil }
        case .handle(_, _, _, _, _, _, let hasMoved): if hasMoved { finishDrag(keep: done) }
        case .strokes: finishDrag(keep: done)
        case .pin(let index, _, _) where done:
            let pins = pins
            guard pins.indices.contains(index) else { return }
            library.run(.selectMask(pins[index].mask.id))
            component = pins[index].component
            showsTint = true
        case .takeColors where done: take(area, touch)
        default: break
        }
    }

    private func finishDrag(keep: Bool) {
        if !keep { live.run(.cancelInteraction) }
        live.end()
        live.then { [weak self] in
            // (until the handles are drawn from the engine's answer)
            Task {
                try? await Task.sleep(for: .milliseconds(150))
                if self?.action == nil { self?.dragged = nil }
            }
        }
    }

    private func take(_ area: (from: Position, to: Position)?, _ touch: LoupeTouch) {
        guard let area else { return }
        let ends = editor.onPhoto([area.from, area.to], .image)
        guard ends.count == 2 else { return }
        switch hand {
        case .object(let op): if let p = onMask(touch) { Task { await find(.object, op, at: p) } }
        case .correctObject(let adds): if let p = onMask(touch) { Task { await correctObject(adds: adds, at: p) } }
        case .pointColor:
            if let mask { library.run(.pickMaskPointColor(mask.id, at: ends[1])) }
            hand = nil
        case .colors:
            guard let mask, let index = componentIndex, mask.components[index].shape["kind"] == "colorRange" else { return }
            let size = hypot((area.to.x - area.from.x) * editor.frame.width, (area.to.y - area.from.y) * editor.frame.height)
            library.run(.sampleMaskColor(mask.id, component: index, at: ends[0], to: size > 12 ? ends[1] : nil, add: true))
        default: break
        }
    }

    /// `false`: nothing to do for it now.
    func act(_ action: PencilAction, at tip: CGPoint?) -> Bool {
        switch action {
        case .toggleEraser where hand == .brush:
            erases.toggle()
            library.notice = erases ? String(localized: "Erase") : String(localized: "Paint")
        case .previousTool:
            hand = hand == .brush ? nil : .brush
            library.notice = hand == .brush ? String(localized: "Brush") : String(localized: "Move and Zoom")
        case .showPalette: palette = palette == nil ? tip ?? CGPoint(x: editor.frame.midX, y: editor.frame.midY) : nil
        default: return false
        }
        return true
    }

    nonisolated deinit {}
}

/// The points of an object after one more tap. It takes the place of an earlier one the other way at the same spot, but the object
/// keeps at least one point.
nonisolated func corrected(on: [Position], off: [Position], adds: Bool, at point: Position) -> (on: [Position], off: [Position]) {
    let elsewhere = { (p: Position) in hypot(p.x - point.x, p.y - point.y) > 0.02 }
    if adds { return (on + [point], off.filter(elsewhere)) }
    let left = on.filter(elsewhere)
    return (left.isEmpty ? on : left, off + [point])
}

/// A brush component with all its strokes somewhere else.
nonisolated func movedStrokes(_ shape: JSON, by: (x: Double, y: Double)) -> JSON {
    guard case .object(var fields) = shape else { return shape }
    fields["strokes"] = .array(
        shape["strokes"].array.map { stroke in
            guard case .object(var stroke) = stroke else { return stroke }
            stroke["points"] = .array(
                (stroke["points"]?.array ?? []).map { ["x": JSON(($0["x"].double ?? 0) + by.x), "y": JSON(($0["y"].double ?? 0) + by.y)] })
            return .object(stroke)
        })
    return .object(fields)
}

/// The candidate under a fingertip, the nearest if there are several.
nonisolated func nearest<T>(_ p: CGPoint, _ all: [(T, CGPoint)], within reach: Double = 26) -> T? {
    all.map { ($0.0, hypot($0.1.x - p.x, $0.1.y - p.y)) }.filter { $0.1 <= reach }.min { $0.1 < $1.1 }?.0
}
