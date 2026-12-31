import CoreGraphics
import Foundation
import LightCraftBridge
import Observation

nonisolated enum EditTool: String, CaseIterable, Identifiable, Sendable {
    case adjust, presets, crop, remove, mask, history, info
    var id: String { rawValue }
}

/// One finger or the Pencil on the photo, for the tool in use. Two fingers always zoom and pan.
nonisolated struct LoupeTouch: Sendable {
    enum Phase: Sendable { case began, moved, ended, cancelled }

    struct Sample: Sendable {
        /// On the picture, 0 to 1 from its top left; outside the picture below 0 or above 1.
        var position: Position
        /// 0 to 1; `nil` for a finger.
        var pressure: Double?
        /// Radians: `.pi / 2` is upright.
        var altitude: Double
        var azimuth: Double
        /// Radians clockwise on screen, 0 without a Pencil that knows it.
        var roll: Double
        /// Seconds, only for the time between two samples.
        var time = 0.0
        /// The pressure is an estimate, and the real one follows under this number.
        var update: Int?
    }

    var phase: Phase
    /// In the loupe's coordinates, those of the overlays.
    var location: CGPoint
    /// Everything the hardware saw since the last call; the last one is at `location`.
    var samples: [Sample]
    /// Where the Pencil will probably be next: to draw, never to keep.
    var predicted: [Sample]
    var isPencil: Bool

    var position: Position { samples.last?.position ?? Position(x: 0, y: 0) }
}

/// One window's editor: which photo, which tool, and the picture on screen.
@Observable
final class EditorModel {
    let library: LibraryModel
    private(set) var photo: UInt64?
    var tool = EditTool.adjust {
        didSet {
            guard tool != oldValue else { return }
            previousTool = oldValue
            onTouch = nil
            adjust.aim = nil
            trial = nil
            overlay = adjust.restingOverlay
            grabs = nil
            isDrawing = false
            pencil.onAction = nil
            invalidate()
        }
    }
    /// Drawn by the engine over the picture (mask tint, clipping, …).
    var overlay = Overlay.none { didSet { if overlay != oldValue { invalidate() } } }
    /// The photo without its edits, while a finger rests on it or the button is on. Off again with the next edit or photo.
    var showsBefore = false { didSet { if showsBefore != oldValue { invalidate() } } }
    /// A finger rests on the photo. (With the button on, it changes nothing.)
    @ObservationIgnored var holdsBefore = false {
        didSet {
            guard holdsBefore != oldValue else { return }
            if holdsBefore { wasBefore = showsBefore }
            showsBefore = holdsBefore || wasBefore
        }
    }
    @ObservationIgnored private var wasBefore = false
    /// The unedited photo beside or over the edited one.
    var compare = CompareMode.off { didSet { if compare != oldValue { invalidate() } } }
    /// A look shown on the photo without applying it, while a pointer rests on it or its amount is dragged.
    var trial: Look? { didSet { if trial != oldValue { invalidate() } } }
    /// While the amount of ``trial`` is dragged: the photo's version when that began, at which the small pictures of the looks stay.
    private(set) var steady: Int?
    func beginAmount(of look: Look) {
        guard steady == nil else { return }
        steady = photo.map(library.version(of:)) ?? 0
        trial = look
    }
    func endAmount() { (steady, trial) = (nil, nil) }
    /// The photo as another colour space or a printer would hold it. ``ProofBar`` keeps it while ``isProofing``.
    var proof: SoftProof? { didSet { if proof != oldValue { invalidate() } } }
    var isProofing = false
    let adjust = AdjustState()
    /// Set by the tool's overlay while it is on screen; `nil`: one finger pans.
    var onTouch: ((LoupeTouch) -> Void)?
    /// Whether the tool wants a touch that begins there; one it does not want pans. `nil`: it wants all.
    @ObservationIgnored var grabs: ((CGPoint) -> Bool)?
    /// The tool draws on the photo, so the Pencil can have it for itself (``PencilSettings/onlyPencilDraws``).
    var isDrawing = false
    private(set) var previousTool = EditTool.adjust
    @ObservationIgnored let pencil = PencilControl()
    @ObservationIgnored private(set) lazy var crop = CropTool(editor: self)
    @ObservationIgnored private(set) lazy var masks = MaskTool(editor: self)
    @ObservationIgnored private(set) lazy var remover = RemoveTool(editor: self)

    /// Set by the loupe: zoom as the menu bar asks.
    @ObservationIgnored var onZoom: ((ZoomStep) -> Void)?

    /// The Pencil over the glass without touching, in the loupe's coordinates.
    var hover: CGPoint?

    /// The whole picture. The crop tool shows the photo uncropped and not turned.
    private(set) var picture: LoupePicture?
    /// ``picture`` is the one for the crop tool.
    private(set) var isWholePhoto = false
    /// The screen can go above white, so HDR edits are shown as such. Set by the loupe.
    @ObservationIgnored var showsHDR = false { didSet { if showsHDR != oldValue { invalidate() } } }
    /// The visible part, sharp, when zoomed in.
    private(set) var detail: (image: LoupePicture, part: Part)?
    /// The unedited photo for ``compare``, in the same place and as sharp.
    private(set) var before: CGImage?
    private(set) var beforeDetail: (image: CGImage, part: Part)?
    /// 3 × 128 heights 0 to 1: red, green, blue.
    private(set) var histogram: [Float] = []
    /// Between the picture and the photo; for the crop tool's picture while that tool is in use.
    private(set) var map: PhotoMap?
    private(set) var failure: String?

    /// The size of the photo, turned as it is shown but uncropped.
    var photoSize: CGSize? {
        guard let row = library.photos.first(where: { $0.id == photo }), row.width > 0, row.height > 0 else { return nil }
        let isTurned = ["Transpose", "Rotate90", "Transverse", "Rotate270"].contains(library.edits?.orientation)
        return isTurned ? CGSize(width: Int(row.height), height: Int(row.width)) : CGSize(width: Int(row.width), height: Int(row.height))
    }

    /// Where the picture is in the loupe, with zoom and pan. The loupe keeps it current.
    var frame = CGRect.zero
    /// 1: fits the loupe.
    var zoom = 1.0
    /// Pixels of the screen the loupe covers, and the part of the picture in it. Set by the loupe.
    private var pixels = CGSize.zero
    private var visible: Part?
    /// `nil`: all of it is on screen.
    var visiblePart: Part? { visible }
    /// The part to show once the picture is there.
    @ObservationIgnored var wantedPart: Part?

    init(library: LibraryModel) {
        self.library = library
        pencil.otherwise = { [weak self] in self?.act($0) }
    }

    /// A double-tap or squeeze of the Pencil the tool in use has no use for. Without a brush there is nothing to erase with and no
    /// palette, and doing nothing would look like a fault: those show the photo without its edits, and again with them.
    private func act(_ action: PencilAction) {
        switch action {
        case .nothing: break
        case .previousTool: if tool != previousTool { tool = previousTool }
        case .undo: library.run(.undo)
        case .toggleEraser, .showPalette, .showOriginal: showsBefore.toggle()
        }
    }

    var isCropping: Bool { tool == .crop }
    /// The crop tool's picture has no counterpart to compare with.
    var isComparing: Bool { compare != .off && !isCropping }

    func showClipping(_ on: Bool) {
        adjust.showsClipping = on
        overlay = adjust.restingOverlay
    }

    /// Show a photo; the engine makes it the active one, so the panels are its.
    func show(_ photo: UInt64) {
        guard photo != self.photo else { return }
        self.photo = photo
        endAmount()
        (holdsBefore, showsBefore, unedited) = (false, false, nil)
        asked = .now
        if let kept = plainKey.flatMap({ library.rendered.picture($0, version: library.version(of: photo)) }) {
            (picture, histogram, isWholePhoto) = (kept.picture, kept.histogram, false)
            map = kept.map
            shown = (kept.key, nil, nil, nil)
            arrived()
        } else {
            // (the photo before stays a moment: most pictures are there before an empty screen would be noticed)
            map = nil
            shown = (nil, nil, nil, nil)
            blank = Task {
                try? await Task.sleep(for: .milliseconds(250))
                if !Task.isCancelled, map == nil, photo == self.photo { picture = nil }
            }
        }
        detail = nil
        before = nil
        beforeDetail = nil
        failure = nil
        let selection = library.state.selection
        if !selection.ids.contains(photo) {
            library.run(.select([photo]))
        } else if selection.active != photo {
            // (stepping through photos chosen in the grid keeps them chosen, for Auto Sync)
            library.run(.select(selection.ids, active: photo))
        }
        invalidate()
    }

    /// The photo before (-1) or after (1) in the grid.
    @discardableResult
    func step(_ by: Int) -> Bool {
        guard let photo, let index = library.photos.firstIndex(where: { $0.id == photo }),
            library.photos.indices.contains(index + by)
        else { return false }
        isGoingBack = by < 0
        show(library.photos[index + by].id)
        return true
    }

    func loupeChanged(pixels: CGSize, visible: Part?) {
        guard pixels != self.pixels || visible != self.visible else { return }
        self.pixels = pixels
        self.visible = visible
        detail = visible == nil ? nil : detail
        invalidate()
    }

    // MARK: Coordinates

    func onScreen(_ p: Position) -> CGPoint { CGPoint(x: frame.minX + p.x * frame.width, y: frame.minY + p.y * frame.height) }
    func onPicture(_ p: CGPoint) -> Position {
        guard frame.width > 0, frame.height > 0 else { return Position(x: 0, y: 0) }
        return Position(x: (p.x - frame.minX) / frame.width, y: (p.y - frame.minY) / frame.height)
    }

    /// The part of the picture on screen, in the loupe's coordinates.
    var visibleFrame: CGRect {
        guard let v = visible else { return frame }
        return CGRect(x: frame.minX + v.x * frame.width, y: frame.minY + v.y * frame.height, width: v.width * frame.width, height: v.height * frame.height)
    }

    /// Points of the photo (as commands take them) to points on screen, and back.
    func onScreen(photo points: [Position], _ space: PhotoSpace) -> [CGPoint?] {
        map?.fromPhoto(space: space, points: points).map { $0.map(onScreen) } ?? points.map { _ in nil }
    }
    func onPhoto(_ picture: [Position], _ space: PhotoSpace) -> [Position] { map?.toPhoto(space: space, points: picture) ?? [] }
    /// What the photo's long edge measures on screen: brush and spot sizes are parts of it.
    var longEdgeOnScreen: Double { map.map { frame.width / $0.widthInLongEdges() } ?? 0 }

    // MARK: Rendering

    /// What the picture is of when it is one that can be kept: whole, with all edits and nothing drawn on it.
    private var plainKey: RenderedPictures.Key? {
        guard let photo, pixels.width > 0, !isCropping, !showsBefore, trial == nil, proof == nil, overlay == .none else { return nil }
        return .init(photo: photo, pixels: pixels, hdr: showsHDR)
    }
    /// When the photo was asked for, until its picture is there.
    @ObservationIgnored private var asked: ContinuousClock.Instant?
    @ObservationIgnored private var blank: Task<Void, Never>?
    /// How long the last change to another photo took, until its settled picture was handed to the screen.
    @ObservationIgnored private(set) var switching: Duration?

    private func arrived() {
        blank?.cancel()
        if let asked { switching = .now - asked }
        asked = nil
    }

    @ObservationIgnored private var stale = false
    @ObservationIgnored private var isGoingBack = false
    @ObservationIgnored private var rendering: Task<Void, Never>?

    /// What the pictures on screen were made from. Many changes leave the picture as it was: a rating, the end of a pan, a value
    /// that arrives in two parts.
    @ObservationIgnored private var unedited: (picture: LoupePicture, histogram: [Float], key: UInt64)?
    @ObservationIgnored private var shown: (whole: UInt64?, detail: UInt64?, before: UInt64?, beforeDetail: UInt64?)
    /// Pictures the engine made for this editor, and their pixels, for measuring.
    @ObservationIgnored private(set) var work = (renders: 0, pixels: 0)

    /// Something the picture shows has changed. The newest state is rendered next; what lies between is skipped.
    func invalidate() {
        stale = true
        guard rendering == nil else { return }
        rendering = Task {
            while stale {
                stale = false
                let start = ContinuousClock.now, isDraft = library.isDragging || steady != nil
                await render()
                // (the engine can be faster than the eye, which only costs battery)
                if isDraft, stale { try? await Task.sleep(until: start + .seconds(1 / Self.drafts.perSecond), clock: .continuous) }
            }
            rendering = nil
            if let key = plainKey, !library.isDragging, picture != nil, map != nil { library.ahead.prepare(around: key, backward: isGoingBack, library) }
        }
    }

    private static var drafts: (scale: Double, perSecond: Double) {
        let device = ProcessInfo.processInfo
        return DeviceLimit.drafts(heat: device.thermalState, isSaving: device.isLowPowerModeEnabled)
    }

    private func render() async {
        guard let engine = library.engine, let photo, pixels.width > 0 else { return }
        let draft = library.isDragging, cropped = !isCropping, hdr = showsHDR && cropped
        // (what lies over the picture is made by the processor, from pixels the GPU has to hand back: three times the work)
        let quality = !draft ? 1 : overlay == .none ? Self.drafts.scale : min(Self.drafts.scale, 0.6)
        func request(scale: Double = 1, _ part: Part? = nil, before: Bool = false) -> ViewRequest {
            let scale = before ? scale : scale * quality
            return ViewRequest(
                photo: photo, maxWidth: UInt32(pixels.width * scale), maxHeight: UInt32(pixels.height * scale), draft: draft && !before,
                cropped: cropped, before: showsBefore || before, overlay: before ? .none : overlay, part: part,
                proof: cropped && !showsBefore && !before ? proof : nil)
        }
        func count(_ size: CGSize) { work = (work.renders + 1, work.pixels + Int(size.width * size.height)) }
        do {
            // The map belongs to the picture it comes with.
            let map = try await engine.photoMap(photo, cropped: cropped)
            if let trial, !showsBefore {
                let isDraft = steady != nil, scale = isDraft ? Self.drafts.scale : 1
                let made = try await engine.lookFrame(
                    trial, on: photo, width: Int(pixels.width * scale), height: Int(pixels.height * scale), draft: isDraft)
                count(made.picture.size)
                // (a drag is always a little ahead of its pictures: each is shown)
                guard photo == self.photo, trial == self.trial || (isDraft && steady != nil) else { return }
                (self.map, picture, histogram, detail, failure, shown) = (map, made.picture, made.histogram, nil, nil, (nil, nil, nil, nil))
                return
            }
            // While a slider moves and the sharp part covers the loupe, the whole picture under it can wait; the histogram,
            // which only the whole has, is made from a small one.
            let isCovered = draft && visible != nil && detail != nil && picture != nil
            let whole = request(scale: isCovered ? min(1, 640 / max(pixels.width, pixels.height)) : 1)
            let plain = draft ? nil : plainKey, version = library.version(of: photo)
            let key = try await engine.viewKey(whole, hdr: hdr)
            if key != shown.whole || picture == nil || self.map == nil {
                let made: (picture: LoupePicture, histogram: [Float], key: UInt64)
                if let plain, let kept = library.rendered.picture(plain, version: version), kept.key == key {
                    made = (kept.picture, kept.histogram, key)
                } else if let unedited, unedited.key == key {
                    made = unedited
                } else {
                    let new = try await engine.frame(whole, hdr: hdr, asImage: !cropped)
                    count(new.picture.size)
                    made = (new.picture, new.histogram, new.key)
                    if showsBefore, whole.before { unedited = made }
                    if let plain { library.rendered.keep(.init(picture: new.picture, histogram: new.histogram, map: map, key: new.key), as: plain, version: version) }
                }
                guard photo == self.photo, cropped == !isCropping else { return }
                (histogram, failure, shown.whole) = (made.histogram, nil, made.key)
                self.map = map
                if !isCovered { (isWholePhoto, picture) = (!cropped, made.picture) }
                arrived()
            } else {
                if failure != nil { failure = nil }
                // (a rating makes the kept one look old)
                if let plain, let picture, library.rendered.picture(plain, version: version) == nil {
                    library.rendered.keep(.init(picture: picture, histogram: histogram, map: map, key: key), as: plain, version: version)
                }
            }
            // (a drag changes only the edited side)
            if isComparing, !draft || before == nil {
                let request = request(before: true), key = try await engine.viewKey(request, hdr: false)
                if key != shown.before || before == nil {
                    let made = try await engine.view(request), image = made.image
                    count(CGSize(width: image.width, height: image.height))
                    guard photo == self.photo else { return }
                    (before, beforeDetail, shown.before) = (image, nil, made.key)
                }
            }
            guard let part = visible, !stale || draft else { return }
            // (the original for a sharp part takes the room the photos around it would)
            library.ahead.stop()
            // Never more pixels than the photo has.
            let scale = LoupeGeometry(bounds: pixels, aspect: map.aspect()).sharpness(zoom: zoom, native: map.nativeLongEdge(), displayScale: 1)
            let sharp = request(scale: scale, part), sharpKey = try await engine.viewKey(sharp, hdr: hdr)
            if sharpKey != shown.detail || detail == nil {
                let made = try await engine.frame(sharp, hdr: hdr)
                count(made.picture.size)
                guard photo == self.photo, part == visible else { return }
                (detail, shown.detail) = ((made.picture, made.part ?? part), made.key)
            }
            if isComparing, !draft, let real = detail?.part {
                let request = request(scale: scale, part, before: true), key = try await engine.viewKey(request, hdr: false)
                guard key != shown.beforeDetail || beforeDetail == nil else { return }
                let made = try await engine.view(request), image = made.image
                count(CGSize(width: image.width, height: image.height))
                // (in whole pixels, the same for both sides: they are the same request)
                if photo == self.photo, part == visible { (beforeDetail, shown.beforeDetail) = ((image, real), made.key) }
            }
        } catch {
            if photo == self.photo { blank?.cancel(); picture = map == nil ? nil : picture; failure = text(of: error) }
        }
    }

    nonisolated deinit {}
}
