import CoreGraphics
import Foundation
import LightCraftBridge
import os

/// The app's only way to the Rust engine. `Core` calls block, so they run on queues of their own, never on the
/// main actor or Swift's cooperative pool.
nonisolated final class Engine: Sendable {
    private let core: Core
    /// Serial: commands apply in the order the UI issued them.
    private let commands = DispatchQueue(label: "engine.commands", qos: .userInitiated)
    private let loupes = DispatchQueue(label: "engine.loupe", qos: .userInteractive)
    private let thumbnails = OperationQueue()
    private let ahead = DispatchQueue(label: "engine.ahead", qos: .utility)
    /// Reading and importing a card takes minutes; everything else goes on meanwhile.
    private let exports = DispatchQueue(label: "engine.export", qos: .userInitiated)
    private let merges = DispatchQueue(label: "engine.merge", qos: .userInitiated)
    private let backups = DispatchQueue(label: "engine.backup", qos: .utility)
    private let imports = DispatchQueue(label: "engine.import", qos: .userInitiated)
    /// Previews of exports and pages, and slides.
    private let output = DispatchQueue(label: "engine.output", qos: .userInitiated)
    /// What commands and background work change, merged while the main actor is busy. One reader: ``LibraryModel``.
    let events: AsyncStream<EngineEvent>

    private init(core: Core) {
        self.core = core
        let (events, continuation) = AsyncStream.makeStream(of: EngineEvent.self)
        self.events = events
        core.listen(listener: Listener(events: continuation))
        core.setMemoryLimit(bytes: Memory.limit)
        core.measureMemory(meter: Meter())
        thumbnails.maxConcurrentOperationCount = 3
        thumbnails.qualityOfService = .utility
    }

    /// The person's library, visible in Files. `nil` with `-demo` (UI tests, previews): a generated library in memory,
    /// which photos cannot be copied into. With `-empty` (UI tests of the first launch): a new library.
    static let libraryFolder: URL? = {
        #if DEBUG
        // (UI tests that import and export: a library of their own, on disk)
        if let folder = UserDefaults.standard.string(forKey: "testLibrary") { return URL(filePath: folder, directoryHint: .isDirectory) }
        #endif
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-demo") { return nil }
        if arguments.contains("-empty") { return URL.temporaryDirectory.appending(path: "Library \(UUID().uuidString)") }
        return URL.documentsDirectory.appending(path: "LightCraft Library")
    }()

    /// Where the engine keeps settings and downloaded models: its default is beside Documents, where iPadOS lets no app write.
    private static let settingsFolders: Void = {
        setenv("LIGHTCRAFT_CONFIG_DIR", URL.applicationSupportDirectory.appending(path: "LightCraft").path(percentEncoded: false), 1)
        setenv("XDG_CACHE_HOME", URL.cachesDirectory.path(percentEncoded: false), 1)
    }()

    static func open(_ folder: URL? = libraryFolder) async throws -> Engine {
        _ = settingsFolders
        return try await openCore(folder)
    }

    private static func openCore(_ folder: URL?) async throws -> Engine {
        try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(with: Result {
                    let core = try folder.map { try Core.open(dir: $0.path(percentEncoded: false)) } ?? Core.demo()
                    core.limitMemory(physical: ProcessInfo.processInfo.physicalMemory, available: availableMemory())
                    return Engine(core: core)
                })
            }
        }
    }

    /// Run an engine command and return its JSON result.
    @discardableResult
    func run(_ call: Call) async throws -> Data {
        let json = String(decoding: try JSONEncoder().encode(call.parameters), as: UTF8.self)
        return try await on(commands) { [core] in Data(try core.execute(command: call.id, params: json).utf8) }
    }

    /// Run an engine command and decode its result.
    func ask<T: Decodable & Sendable>(_ call: Call, as type: T.Type = T.self) async throws -> T {
        try JSONDecoder().decode(type, from: try await run(call))
    }

    func setControl(_ id: String, to value: Double) async throws {
        try await on(commands) { [core] in try core.setControl(id: id, value: value) }
    }

    func resetControl(_ id: String) async throws {
        try await on(commands) { [core] in try core.resetControl(id: id) }
    }

    /// The active photo's develop panel.
    func develop() async throws -> Develop? {
        try await on(commands) { [core] in core.develop() }
    }

    func history() async throws -> EditHistory {
        try await on(commands) { [core] in core.history() }
    }

    func tasks() async throws -> [BackgroundTask] {
        try await on(commands) { [core] in core.tasks() }
    }

    func cancelTask(_ id: UInt64) async throws {
        try await on(commands) { [core] in _ = core.cancelTask(id: id) }
    }

    /// Returns once every change is on disk.
    func saveAll() async throws {
        try await on(commands) { [core] in try core.saveAll() }
    }

    /// Empty the caches.
    func freeMemory() async throws {
        try await on(commands) { [core] in core.freeMemory() }
    }

    /// What opening the library had to repair, each told once.
    func notices() async throws -> [String] {
        try await on(commands) { [core] in core.notices() }
    }

    func pauseThumbnails(_ paused: Bool) { thumbnails.isSuspended = paused }

    /// Keep background work going. `true`: something is running, call again soon.
    func tick(_ pace: Pace) async throws -> Bool {
        try await on(commands) { [core] in try core.tick(pace: pace) }
    }

    /// Forget what makes the editor's next slider step fast.
    func freeStages() async throws {
        try await on(loupes) { [core] in core.freeStages() }
    }

    func grid() async throws -> [GridPhoto] {
        try await on(commands) { [core] in core.grid() }
    }

    /// These photos as ``grid()`` has them.
    func gridPhotos(_ ids: [UInt64]) async throws -> [GridPhoto] {
        try await on(commands) { [core] in core.gridPhotos(ids: ids) }
    }

    /// The metadata of all these photos together.
    func photoInfo(_ ids: [UInt64]) async throws -> PhotoInfo {
        try await on(commands) { [core] in core.photoInfo(ids: ids) }
    }

    func thumbnail(_ id: UInt64, longEdge: Int) async throws -> CGImage {
        do {
            return try await photoThumbnail(id, longEdge: longEdge)
        } catch {
            // (the engine lists videos; the system reads them)
            guard let video = try await videoFile(id) else { throw error }
            return try await VideoFrames.image(of: video, longEdge: longEdge)
        }
    }

    /// Where a video is; `nil` for photos.
    func videoFile(_ id: UInt64) async throws -> URL? {
        try await on(commands) { [core] in core.videoFile(photo: id).map { URL(filePath: $0) } }
    }

    private func photoThumbnail(_ id: UInt64, longEdge: Int) async throws -> CGImage {
        try await whileWanted { [core] in try core.thumbnail(id: id, longEdge: UInt32(longEdge)).cgImage() }
    }

    /// Run `work` in the thumbnails' queue, unless its task is cancelled before its turn: the cell scrolled away.
    private func whileWanted<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        let isWanted = OSAllocatedUnfairLock(initialState: true)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                thumbnails.addOperation {
                    done.resume(with: Result {
                        guard isWanted.withLock({ $0 }) else { throw CancellationError() }
                        return try work()
                    })
                }
            }
        } onCancel: {
            isWanted.withLock { $0 = false }
        }
    }

    /// What importing `paths` would add. Cancel it through its task.
    func reviewImport(_ paths: [String]) async throws -> ImportReview {
        try await on(imports) { [core] in try core.reviewImport(paths: paths) }
    }

    /// Files a camera lists, as an import offers them.
    func lookUp(_ files: [ListedFile]) async throws -> [Candidate] {
        try await on(imports) { [core] in core.lookUp(files: files) }
    }

    func candidateThumbnail(_ review: ImportReview, _ index: Int, longEdge: Int) async throws -> CGImage {
        try await whileWanted { [core] in try core.candidateThumbnail(review: review, index: UInt32(index), longEdge: UInt32(longEdge)).cgImage() }
    }

    /// Returns when the last file is done; photos join the grid as they arrive. Cancel it through its task.
    /// `options` are `library.import`'s; videos may be among its `paths`. `source` brings files that are not here yet.
    func importPhotos(_ options: JSON, from source: (any ImportSupply)? = nil) async throws -> ImportSummary {
        let options = await VideoFrames.apart(options)
        let json = String(decoding: try JSONEncoder().encode(options), as: UTF8.self)
        return try await on(imports) { [core] in try core.importPhotos(params: json, source: source) }
    }

    /// The editor's picture of a photo, in Display P3.
    func view(_ request: ViewRequest) async throws -> (image: CGImage, histogram: [Float], key: UInt64) {
        try await on(loupes) { [core] in
            let view = try core.view(request: request)
            return (try view.pixels.cgImage(space: CGColorSpace.displayP3), view.histogram, view.key)
        }
    }

    /// Decode the photos the person probably opens next, `most` of them. Returns those that are ready.
    func prepareAhead(_ photo: UInt64, backward: Bool, most: Int, pixels: CGSize) async -> [UInt64] {
        let ready = try? await on(ahead) { [core] in
            core.prepareAhead(
                photo: photo, backward: backward, most: UInt32(most), maxWidth: UInt32(pixels.width), maxHeight: UInt32(pixels.height),
                availableMemory: UInt64(os_proc_available_memory()))
        }
        return ready ?? []
    }

    /// The editor's picture of a photo that is not on screen yet, behind everything the person waits for.
    func frameAhead(_ request: ViewRequest, hdr: Bool) async throws -> (picture: LoupePicture, histogram: [Float], key: UInt64) {
        try await on(ahead) { [core] in
            let view = try core.frame(request: request, hdr: hdr)
            return (try LoupePicture(view.frame), view.histogram, view.key)
        }
    }

    /// Stands for the picture ``frame(_:hdr:asImage:)`` would give now: while it is the same, the one on screen is still right.
    func viewKey(_ request: ViewRequest, hdr: Bool) async throws -> UInt64 {
        try await on(loupes) { [core] in try core.viewKey(request: request, hdr: hdr) }
    }

    /// The same for the loupe, without a copy where the engine renders on the GPU. `part`: the one asked for, in whole pixels.
    func frame(_ request: ViewRequest, hdr: Bool, asImage: Bool = false) async throws -> (picture: LoupePicture, histogram: [Float], part: Part?, key: UInt64) {
        let timing = LoupeTiming(request.draft ? "draft" : "final")
        return try await on(loupes) { [core] in
            let view = try core.frame(request: request, hdr: hdr)
            let picture = try LoupePicture(view.frame, timing: timing)
            if asImage { _ = picture.image }
            return (picture, view.histogram, view.part, view.key)
        }
    }

    /// ``tryLook(_:on:width:height:small:)`` for the loupe. `draft`: faster, while its amount is dragged.
    func lookFrame(_ look: Look, on photo: UInt64, width: Int, height: Int, draft: Bool) async throws -> (picture: LoupePicture, histogram: [Float]) {
        let timing = LoupeTiming(draft ? "draft" : "final")
        return try await on(loupes) { [core] in
            let view = try core.lookFrame(photo: photo, look: look, maxWidth: UInt32(width), maxHeight: UInt32(height), draft: draft)
            return (try LoupePicture(view.frame, timing: timing), view.histogram)
        }
    }

    /// A photo with a preset, profile or version it does not have, in Display P3. `small`: a thumbnail, which waits its turn.
    func tryLook(_ look: Look, on photo: UInt64, width: Int, height: Int, small: Bool) async throws -> CGImage {
        try await withCheckedThrowingContinuation { done in
            let work: @Sendable () -> Void = { [core] in
                done.resume(with: Result {
                    try core.tryLook(photo: photo, look: look, maxWidth: UInt32(width), maxHeight: UInt32(height)).cgImage(space: CGColorSpace.displayP3)
                })
            }
            if small { thumbnails.addOperation(work) } else { loupes.async(execute: work) }
        }
    }

    /// A photo's colours and tones as it is edited now. `skin`: how much of its colour is in the range of skin.
    func scope(of photo: UInt64, _ kind: ScopeKind, draft: Bool, proof: SoftProof?) async throws -> (picture: CGImage, skin: Float?) {
        try await on(loupes) { [core] in
            let scope = try core.scope(photo: photo, kind: kind, draft: draft, proof: proof)
            return (try scope.pixels.cgImage(space: CGColorSpace.displayP3, hasAlpha: true), scope.skinShare)
        }
    }

    /// Heights of the curve the region sliders make, at `count` places from 0 to 1.
    func parametricCurve(_ count: Int) async throws -> [Double] {
        try await on(commands) { [core] in core.parametricCurve(count: UInt32(count)) }
    }

    /// Where points of a photo's picture are on the photo, as its crop and geometry are now.
    func photoMap(_ photo: UInt64, cropped: Bool) async throws -> PhotoMap {
        try await on(commands) { [core] in try core.photoMap(photo: photo, cropped: cropped) }
    }

    /// Where the camera focused, on the cropped picture.
    func focusArea(_ photo: UInt64) async throws -> Part? {
        try await on(commands) { [core] in core.focusArea(photo: photo) }
    }

    /// Read a printer's ICC profile for ``ViewRequest/proof``.
    func loadProofProfile(_ file: URL, relative: Bool, paper: Bool) async throws -> ProofProfile {
        let path = file.path(percentEncoded: false)
        return try await on(output) { [core] in try core.loadProofProfile(path: path, relative: relative, paper: paper) }
    }

    func presetGroups() async throws -> PresetGroups {
        try await on(commands) { [core] in core.presetGroups() }
    }

    /// Returns when the last file is written. `options` are `app.export`'s (docs/control-protocol.md) without a target.
    /// Cancel it through its task.
    func export(_ photos: [UInt64], options: JSON, to folder: URL) async throws -> ExportSummary {
        let json = String(decoding: try JSONEncoder().encode(options), as: UTF8.self)
        let path = folder.path(percentEncoded: false)
        return try await on(exports) { [core] in try core.exportPhotos(ids: photos, params: json, folder: path) }
    }

    /// Merge photos into a new one and select it. Cancel it through its task.
    func merge(_ call: Call, photos: [UInt64], availableMemory: UInt64) async throws -> UInt64 {
        let json = String(decoding: try JSONEncoder().encode(call.parameters), as: UTF8.self)
        return try await on(merges) { [core] in
            try core.mergePhotos(command: call.id, ids: photos, params: json, availableMemory: availableMemory)
        }
    }

    func mergePreview(_ call: Call, photos: [UInt64]) async throws -> CGImage {
        let json = String(decoding: try JSONEncoder().encode(call.parameters), as: UTF8.self)
        return try await on(merges) { [core] in try core.mergePreview(command: call.id, ids: photos, params: json).cgImage() }
    }

    /// Returns when the backup in `folder` is up to date. Cancel it through its task; the next one goes on from there.
    func backUp(to folder: URL) async throws -> BackupSummary {
        try await on(backups) { [core] in try core.backUp(folder: folder.path(percentEncoded: false)) }
    }

    /// Replaces the open library; a ``Changes`` event follows.
    func restoreBackup(from folder: URL) async throws -> RestoreSummary {
        try await on(backups) { [core] in try core.restoreBackup(folder: folder.path(percentEncoded: false)) }
    }

    /// Returns when the last photo is in the library. Cancel it through its task.
    func importPhotos(_ photos: [ServerPhoto], from server: PhotoServer, album: String?) async throws -> ImportSummary {
        try await on(imports) { [core] in try core.importFromServer(server: server, photos: photos, album: album) }
    }

    /// The photo to look for a subject in, without crop and masks.
    func maskSource(_ photo: UInt64, longEdge: Int) async throws -> CGImage {
        try await on(loupes) { [core] in try core.maskSource(photo: photo, longEdge: UInt32(longEdge)).cgImage() }
    }

    /// Returns how many photos got the copy.
    func copyMask(_ mask: Int, of photo: UInt64, to others: [UInt64]) async throws -> Int {
        try await on(commands) { [core] in Int(try core.copyMask(from: photo, mask: UInt32(mask), to: others)) }
    }

    /// `found` and `at` lie on ``maskSource(_:longEdge:)``.
    func addMask(_ photo: UInt64, _ kind: FoundKind, op: MaskOp?, at: Position?, name: String, found: Coverage) async throws {
        try await on(commands) { [core] in try core.addFoundMask(photo: photo, kind: kind, op: op?.rawValue, at: at, name: name, found: found) }
    }

    /// The points of an object's mask and `found` lie on ``maskSource(_:longEdge:)``.
    func correctObject(_ photo: UInt64, mask: Int, component: Int, points: [Position], excluding: [Position], found: Coverage) async throws {
        try await on(commands) { [core] in
            try core.correctFoundObject(
                photo: photo, mask: UInt32(mask), component: UInt32(component), points: points, exclude: excluding, found: found)
        }
    }

    /// The cameras, lenses, people… of the library, most frequent first. `field` is one of `library.filter`'s.
    func facetValues(_ field: String) async throws -> [FacetValue] {
        try await on(commands) { [core] in try core.facetValues(field: field) }
    }

    /// Everyone who has a name.
    func people() async throws -> [Person] {
        try await on(commands) { [core] in core.people() }
    }

    func facePicture(_ photo: UInt64, _ face: Part, edge: Int) async throws -> CGImage {
        try await withCheckedThrowingContinuation { done in
            thumbnails.addOperation { [core] in
                done.resume(with: Result { try core.facePicture(photo: photo, face: face, edge: UInt32(edge)).cgImage() })
            }
        }
    }

    /// The faces and pets marked in a photo, and the picture their boxes lie on.
    func faces(in photo: UInt64) async throws -> [FaceBox] {
        try await on(commands) { [core] in core.faces(photo: photo) }
    }

    func facePhoto(_ photo: UInt64, longEdge: Int) async throws -> CGImage {
        try await on(output) { [core] in try core.facePhoto(photo: photo, longEdge: UInt32(longEdge)).cgImage() }
    }

    func trackLines() async throws -> [TrackLine] {
        try await on(commands) { [core] in core.trackLines() }
    }

    func keywordMarks() async throws -> KeywordMarks {
        try await on(commands) { [core] in core.keywordMarks() }
    }

    /// Returns when the last photo of the other app's catalog is in the library. Cancel it through its task.
    func importCatalog(_ file: URL, replacingEdits: Bool) async throws -> CatalogSummary {
        try await on(imports) { [core] in try core.importCatalog(path: file.path(percentEncoded: false), replaceEdits: replacingEdits) }
    }

    /// Photos whose originals are on drives, or missing.
    func drivePhotos() async throws -> [DrivePhoto] {
        try await on(backups) { [core] in core.drivePhotos() }
    }

    /// Photos that were added from the folder `from` are at `to` now. Returns how many.
    func folderMoved(from: String, to: String) async throws -> UInt64 {
        try await on(backups) { [core] in try core.folderMoved(from: from, to: to) }
    }

    /// The first photo as `options` would export it, small, and how large all files will be.
    func exportSample(_ photos: [UInt64], options: JSON) async throws -> ExportSample {
        let json = String(decoding: try JSONEncoder().encode(options), as: UTF8.self)
        return try await on(output) { [core] in try core.exportSample(ids: photos, params: json) }
    }

    // MARK: Sync

    func syncPhotos() async throws -> [SyncPhoto] { try await on(commands) { [core] in core.syncPhotos() } }
    func syncTargets(_ photos: [UInt64]) async throws -> [UInt64] { try await on(commands) { [core] in core.syncTargets(photos: photos) } }
    func syncDeleted() async throws -> [UInt64] { try await on(commands) { [core] in core.syncDeleted() } }
    func syncAlbums() async throws -> [SyncAlbum] { try await on(commands) { [core] in core.syncAlbums() } }
    func syncStamps(_ photos: [UInt64]) async throws -> [SyncStamps] { try await on(commands) { [core] in core.syncStamps(ids: photos) } }
    func syncDevelop(_ photo: UInt64) async throws -> String? { try await on(commands) { [core] in core.syncDevelop(photo: photo) } }
    func syncInfo(_ photo: UInt64) async throws -> String? { try await on(commands) { [core] in core.syncInfo(photo: photo) } }
    func syncEdited(_ photo: UInt64) async throws -> String? { try await on(commands) { [core] in core.syncEdited(photo: photo) } }
    func shelfStamp() async throws -> UInt64 { try await on(commands) { [core] in core.shelfStamp() } }
    func shelf() async throws -> String { try await on(commands) { [core] in core.shelf() } }
    func takeShelf(_ changes: String, label: String) async throws -> String { try await on(commands) { [core] in try core.takeShelf(changes: changes, label: label) } }
    /// The XMP that would lie beside its file.
    func sidecar(of photo: UInt64) async throws -> String? { try await on(commands) { [core] in core.syncSidecar(photo: photo) } }
    /// `false`: a slider of the photo is being dragged.
    func takeDevelop(_ settings: String, for photo: UInt64, label: String) async throws -> Bool {
        try await on(commands) { [core] in try core.takeDevelop(photo: photo, develop: settings, label: label) }
    }
    func takeInfo(_ info: String, for photo: UInt64, label: String) async throws { try await on(commands) { [core] in try core.takeInfo(photo: photo, info: info, label: label) } }
    /// Those of `photos` that can be edited without their original.
    func withSmartPreview(_ photos: [UInt64]) async throws -> [UInt64] { try await on(commands) { [core] in core.withSmartPreview(photos: photos) } }
    func takeCopy(of photo: UInt64, name: String) async throws -> UInt64 { try await on(commands) { [core] in try core.takeCopy(photo: photo, name: name) } }

    func allBrackets() async throws -> [Bracket] { try await on(commands) { [core] in core.allBrackets() } }

    /// Returns what ``restoreBracketEdits(_:)`` takes to undo it.
    func editBracket(_ photos: [UInt64], into sets: [[UInt64]]) async throws -> String {
        try await on(commands) { [core] in try core.editBrackets(of: photos, sets: sets) }
    }

    /// Empty: all brackets as they are found.
    @discardableResult func restoreBracketEdits(_ edits: String) async throws -> String {
        try await on(commands) { [core] in try core.restoreBracketEdits(edits: edits) }
    }

    func hasBracketEdits() async throws -> Bool { try await on(commands) { [core] in core.hasBracketEdits() } }

    /// All of a photo's settings, exactly; for ``takeOutLook(of:before:after:)``.
    func settingsText(_ photo: UInt64) async throws -> String? { try await on(commands) { [core] in core.settingsText(photo: photo) } }

    func hasLook(_ photo: UInt64, before: String, after: String) async throws -> Bool {
        try await on(commands) { [core] in core.hasLook(photo: photo, before: before, after: after) }
    }

    func takeOutLook(of photo: UInt64, before: String, after: String) async throws {
        try await on(commands) { [core] in try core.takeOutLook(photo: photo, before: before, after: after) }
    }

    func bracketSets(_ photos: [UInt64]) async throws -> [[UInt64]] {
        try await on(commands) { [core] in core.bracketSets(ids: photos) }
    }

    /// A PDF of `photos` as the print settings lay them out. `preview`: the first page only, coarse.
    func printPDF(_ photos: [UInt64], to file: URL, preview: Bool) async throws {
        let path = file.path(percentEncoded: false)
        try await on(output) { [core] in try core.printPdf(ids: photos, path: path, preview: preview) }
    }

    /// `options` are `export.contactSheet`'s, without photos and path.
    func contactSheetPDF(_ photos: [UInt64], options: JSON, to file: URL) async throws {
        let json = String(decoding: try JSONEncoder().encode(options), as: UTF8.self)
        let path = file.path(percentEncoded: false)
        try await on(output) { [core] in try core.contactSheetPdf(ids: photos, params: json, path: path) }
    }

    /// A slide, and the part of it pan and zoom moves. `template`: as it would look with this one.
    func slide(_ photo: UInt64, width: Int, height: Int, template: String? = nil) async throws -> (image: CGImage, moving: Part) {
        try await on(output) { [core] in
            let slide = try core.slide(id: photo, width: UInt32(width), height: UInt32(height), template: template)
            return (try slide.pixels.cgImage(), slide.moving)
        }
    }

    /// The screen before the first slide, or after the last.
    func slideTitle(ending: Bool, width: Int, height: Int) async throws -> CGImage {
        try await on(output) { [core] in try core.slideTitle(ending: ending, width: UInt32(width), height: UInt32(height)).cgImage() }
    }

    private func on<T: Sendable>(_ queue: DispatchQueue, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in
            queue.async { done.resume(with: Result(catching: work)) }
        }
    }
}

nonisolated enum EngineEvent: Sendable {
    case changed(Changes)
    /// A background task began, ended or queued.
    case activity
}

/// Called on the engine's threads, some while it is locked: only pass the event on.
private nonisolated final class Listener: ChangeListener {
    private let events: AsyncStream<EngineEvent>.Continuation

    init(events: AsyncStream<EngineEvent>.Continuation) { self.events = events }
    deinit { events.finish() }

    func changed(changes: Changes) { events.yield(.changed(changes)) }
    func activityChanged() { events.yield(.activity) }
}

nonisolated extension Pixels {
    func cgImage(space name: CFString = CGColorSpace.sRGB, hasAlpha: Bool = false) throws -> CGImage {
        guard
            let space = CGColorSpace(name: name),
            let provider = CGDataProvider(data: rgba as CFData),
            let image = CGImage(
                width: Int(width), height: Int(height), bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: Int(width) * 4,
                space: space, bitmapInfo: CGBitmapInfo(rawValue: (hasAlpha ? CGImageAlphaInfo.last : .noneSkipLast).rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw CoreError.Render(message: "the engine returned an empty image") }
        return image
    }
}
