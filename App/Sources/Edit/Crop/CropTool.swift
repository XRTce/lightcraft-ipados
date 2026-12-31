import CoreGraphics
import Foundation
import LightCraftBridge
import Observation

/// The crop tool of one editor: what its stage, its dial and its panel share.
@Observable
final class CropTool {
    @ObservationIgnored private unowned let editor: EditorModel
    @ObservationIgnored let live: LiveEdit
    private var library: LibraryModel { editor.library }

    var guide = CropGuide.thirds
    /// Lines for the perspective are drawn on the photo instead of cropping it.
    var drawsGuides = false
    /// For the next time the tool is taken up.
    @ObservationIgnored var startsWithGuides = false
    /// All of the photo is shown, and the next drag draws a new crop on it.
    var drawsBox = false
    /// Why the engine did less than asked, in its words.
    var note: String?
    /// Hidden ones, too.
    private(set) var allAspects: [CropAspects.Aspect] = []
    var aspects: [CropAspects.Aspect] { allAspects.filter { !$0.hidden } }
    private(set) var isSearching = false

    /// While fingers are on the photo: how the stage stood when they came down.
    private(set) var held: CropFrame?
    /// Which kind of touch goes on.
    private(set) var isMoving = false
    private(set) var isTurning = false
    var isTouched: Bool { held != nil || isTurning }
    @ObservationIgnored private var start: Edits.Crop.Geometry?
    @ObservationIgnored private var turn: CropTurn?
    /// History step and settings to go back to.
    @ObservationIgnored private var entry: (photo: UInt64, step: Int, edits: Edits)?

    init(editor: EditorModel) {
        self.editor = editor
        live = LiveEdit(library: editor.library)
    }

    var crop: Edits.Crop? { library.edits?.crop }
    var isLocked: Bool { crop?.aspect != nil }
    var canCancel: Bool { entry != nil && entry?.photo == editor.photo && entry?.edits != library.edits }

    private nonisolated struct History: Decodable, Sendable { let cursor: Int? }

    /// The tool is taken up, or another photo came into it.
    func enter() async {
        (note, drawsGuides, startsWithGuides, drawsBox, entry) = (nil, startsWithGuides, false, false, nil)
        await loadAspects()
        guard let photo = editor.photo, let edits = library.edits, library.develop?.photo == photo,
            let history = await library.ask(.history, as: History.self), photo == editor.photo
        else { return }
        // (the first edit of a photo puts what was there before it into the history as step 0)
        entry = (photo, history.cursor ?? 0, edits)
    }

    func cancel() {
        if canCancel, let entry { library.run(.goToStep(entry.step)) }
        editor.tool = .adjust
    }

    func finish() { editor.tool = .adjust }

    func loadAspects() async { if let list = await library.ask(.cropAspects, as: CropAspects.self) { allAspects = list.aspects } }

    /// Change the list of ratios.
    func change(_ call: Call) {
        Task {
            await library.run(call).value
            await loadAspects()
        }
    }

    // MARK: One finger: a handle, or the photo under the crop

    func beginDrag(_ frame: CropFrame, _ handle: CropHandle) {
        guard let geometry = crop?.geometry else { return }
        (held, start, isMoving) = (frame, geometry, handle == .move)
        live.begin()
    }

    func drag(_ handle: CropHandle, from: CGPoint, to: CGPoint) {
        guard let held, let start else { return }
        let a = held.crop(from), b = held.crop(to)
        // Moving the photo one way moves the crop on it the other way.
        let target = handle == .move ? (x: 2 * a.x - b.x, y: 2 * a.y - b.y) : b
        live.step { .cropDrag(held.engine(handle), from: a, to: target, start: start.rect) }
    }

    /// From where a finger came down to where it is.
    func beginBox(_ frame: CropFrame) {
        held = frame
        live.begin()
    }

    func drawBox(from: CGPoint, to: CGPoint) {
        guard let held else { return }
        let a = held.crop(from), b = held.crop(to)
        live.step { .cropBox(from: a, to: b) }
    }

    func endDrag() {
        guard held != nil else { return }
        live.end()
        live.then { [weak self] in
            self?.drawsBox = false
            self?.held = nil
            self?.isMoving = false
            self?.start = nil
        }
    }

    // MARK: Two fingers: turn and zoom

    func beginTurn() {
        guard turn == nil, let geometry = crop?.geometry else { return }
        turn = CropTurn(start: geometry)
        isTurning = true
        live.begin()
    }

    /// `degrees`: clockwise on screen.
    func turn(degrees: Double? = nil, zoom: Double? = nil) {
        guard var turn, let crop else { return }
        if let degrees { turn.degrees = crop.flip_h != crop.flip_v ? -degrees : degrees }
        if let zoom { turn.zoom = zoom }
        self.turn = turn
        // (only turned, the engine keeps the crop as it was as far as it fits)
        live.step { abs(turn.zoom - 1) < 0.02 ? .straighten(turn.angle, from: turn.start) : .crop(turn.rect, angle: turn.angle) }
    }

    func endTurn() {
        guard turn != nil else { return }
        turn = nil
        isTurning = false
        live.end()
    }

    // MARK: The dial

    /// Degrees as they are seen on screen.
    var seenAngle: Double { crop.map { $0.flip_h != $0.flip_v ? -$0.geometry.angle : $0.geometry.angle } ?? 0 }

    func setAngle(_ seen: Double) {
        guard let crop else { return }
        let from = turn?.start ?? crop.geometry
        let angle = crop.flip_h != crop.flip_v ? -seen : seen
        live.step { .straighten(angle, from: from) }
    }

    // MARK: Buttons

    private nonisolated struct Perspective: Decodable, Sendable { let note: String? }

    func correctPerspective(_ mode: String) async {
        note = await library.ask(.perspective(mode), as: Perspective.self)?.note
    }

    private nonisolated struct Frame: Decodable, Sendable { let note: String?; let notMeasured: String? }

    func cropToFilmFrame() async {
        guard !isSearching else { return }
        (isSearching, note) = (true, nil)
        defer { isSearching = false }
        if let found = await library.ask(.cropToFilmFrame, as: Frame.self) { note = found.note ?? found.notMeasured }
    }

    func suggest() async -> [CropSuggestions.Suggestion] {
        guard let answer = await library.ask(.suggestCrops, as: CropSuggestions.self) else { return [] }
        note = answer.suggestions.isEmpty ? answer.reason ?? String(localized: "No better crop was found.") : nil
        return answer.suggestions
    }

    nonisolated deinit {}
}
