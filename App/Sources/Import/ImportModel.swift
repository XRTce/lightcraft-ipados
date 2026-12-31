import CoreGraphics
import Foundation
import LightCraftBridge
import Observation

/// One shot on a card: a RAW and the JPEG taken with it are shown and imported as one.
nonisolated struct Shot: Identifiable, Sendable {
    /// Of the file that gives the picture, in the review.
    let id: Int
    let files: [Candidate]
    /// Of `files`, in the review.
    let indexes: [Int]

    var name: String { files[0].name }
    var bytes: UInt64 { files.reduce(0) { $0 + $1.bytes } }
    /// `YYYY-MM-DD`, or empty when the file does not say.
    var day: String { String((files[0].captured ?? "").prefix(10)) }
    var isVideo: Bool { files[0].video }
    var isRawAndJPEG: Bool { files.count > 1 }
    /// Those an import of this shot takes. A known shot can still be chosen: the import compares the contents.
    var wanted: [Int] { zip(indexes, files).filter { isNew ? $1.state == .new : true }.map(\.0) }
    /// Some of its files are not in the library.
    var isNew: Bool { files.contains { $0.state == .new } }
    var problem: String? {
        for case .unreadable(let reason) in files.map(\.state) { return reason }
        return nil
    }

    static func group(_ candidates: [Candidate]) -> [Shot] {
        var order: [String] = []
        var groups: [String: [(Int, Candidate)]] = [:]
        for (index, candidate) in candidates.enumerated() {
            // (only photos: a video named like a photo is not the same shot)
            let stem = URL(filePath: candidate.path).deletingPathExtension().path(percentEncoded: false)
            let key = candidate.video ? candidate.path : stem
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append((index, candidate))
        }
        return order.compactMap { groups[$0] }.flatMap { files -> [Shot] in
            // Two files of the same kind are two photos, whatever they are called.
            let raws = files.filter { $0.1.raw }
            guard files.count == 2, raws.count == 1 else { return files.map { Shot(id: $0.0, files: [$0.1], indexes: [$0.0]) } }
            let ordered = raws + files.filter { !$0.1.raw }
            return [Shot(id: ordered[0].0, files: ordered.map(\.1), indexes: ordered.map(\.0))]
        }
    }
}

/// Importing, from choosing a source to the result. One at a time; it goes on when its sheet or window closes.
@Observable
final class ImportModel {
    private let library: LibraryModel
    /// The source is still being listed; what is there already can be chosen from.
    private(set) var reading = false
    private(set) var review: ImportReview?
    private(set) var shots: [Shot] = []
    private(set) var incomplete = false
    private(set) var importing = false
    private(set) var sources: [SavedFolder]
    var chosen: Set<Int> = []
    var choices = ImportChoices()
    /// A new album for these photos, instead of the one in `choices`.
    var albumName = ""
    /// Why the import does not start, shown over the sheet.
    var problem: String?
    /// The last import's result in words, until the person has seen it.
    var result: String?
    /// Exposure brackets among the photos of the last import.
    private(set) var brackets: [[UInt64]] = []
    /// Files on their way from another app, Photos or a camera, before they are read.
    private(set) var gathered: (done: Int, total: Int)?
    private var gathering: Task<Void, Never>?
    /// Holds our own copies of the files, removed at the end.
    private var staging: URL?
    var isStaged: Bool { staging != nil }
    private(set) var sourceName = ""

    let cameras: ConnectedCameras
    /// The card or camera chosen from.
    private(set) var camera: (any Camera)?
    private var cameraFiles: [CameraFile] = []
    /// Listed by the camera and not yet compared with the library.
    private var arriving: [CameraFile] = []
    private var listing: Task<Void, Never>?
    /// Why nothing (more) comes from ``camera``.
    private(set) var cameraProblem: String?
    /// New shots of a camera join the library by themselves.
    private(set) var following: Following?
    /// Brings a camera's files to the import that is running.
    @ObservationIgnored private var delivery: CameraDelivery?
    @ObservationIgnored private var pictures = NSCache<NSNumber, CGImage>()
    @ObservationIgnored private var turns = Turns(3)
    /// Whether what is listed from now on is chosen.
    private var choosesNew = true
    /// The list of sources is open.
    var showsSources = false

    struct Following {
        let camera: any Camera
        let choices: ImportChoices
        var albumName: String
        var album: UInt64?
        var waiting: [CameraFile] = []
        var isWorking = false
        var summary = ImportSummary.empty
    }

    /// Folders and files from the picker can be read only between start and stop.
    private var opened: [URL] = []
    private var arrived: [URL] = []
    private var generation = 0
    private static let sourcesKey = "importSources"

    init(library: LibraryModel, cameras: ConnectedCameras = ConnectedCameras(finder: ConnectedCameras.systemFinder)) {
        self.library = library
        self.cameras = cameras
        let saved = UserDefaults.standard.data(forKey: Self.sourcesKey)
        sources = saved.flatMap { try? JSONDecoder().decode([SavedFolder].self, from: $0) } ?? []
        cameras.found = { [weak self] in self?.found($0) }
        cameras.lost = { [weak self] in self?.lost($0) }
    }

    var isChoosing: Bool { gathered != nil || reading || review != nil || camera != nil }
    var isBusy: Bool { isChoosing || importing || following != nil }
    /// The originals are on something the import may delete them from.
    var canRemoveOriginals: Bool { !isStaged && camera == nil }
    var importTask: BackgroundTask? { library.tasks.first { $0.kind == "import" } }
    var chosenBytes: UInt64 { shots.reduce(0) { chosen.contains($1.id) ? $0 + $1.bytes : $0 } }

    /// Read what `urls` hold and offer it. The new photos are chosen already.
    func open(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        guard !isBusy, let engine = library.engine else {
            library.failure = String(localized: "Another import is still going on. Try again when it has ended.")
            return
        }
        if !isStaged { sourceName = urls[0].hasDirectoryPath ? urls[0].lastPathComponent : "Files" }
        choices = .remembered(for: sourceName)
        generation += 1
        let mine = generation
        reading = true
        opened = urls.filter { $0.startAccessingSecurityScopedResource() }
        if !isStaged { remember(urls) }
        let paths = urls.map { $0.path(percentEncoded: false) }
        await fetch(urls, mine)
        guard mine == generation, reading else { return }
        do {
            let review = try await engine.reviewImport(paths)
            // (closed meanwhile)
            guard mine == generation, reading else { return }
            self.review = review
            offer(review.candidates())
            incomplete = review.incomplete()
            reading = false
        } catch {
            guard mine == generation else { return }
            close()
            library.failure = text(of: error)
        }
    }

    /// Bring what a file provider (iCloud Drive, a server…) has not put on this iPad yet: the engine reads files by path.
    private func fetch(_ urls: [URL], _ mine: Int) async {
        let away = await ProviderFiles.away(in: urls)
        guard !away.isEmpty else { return }
        for (index, file) in away.enumerated() {
            guard mine == generation, reading else { return }
            gathered = (index, away.count)
            // (one that does not come is unreadable in the review)
            try? await ProviderFiles.fetch(file)
        }
        if mine == generation { gathered = nil }
    }

    /// Files opened together in another app arrive one by one.
    func received(_ url: URL) {
        arrived.append(url)
        guard arrived.count == 1 else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            // (opening a photo may have started the app)
            while library.engine == nil, library.openFailure == nil { try? await Task.sleep(for: .milliseconds(100)) }
            let urls = arrived
            arrived = []
            await open(urls)
        }
    }

    func open(_ source: SavedFolder) async {
        do { await open([try source.url()]) } catch { library.failure = text(of: error) }
    }

    /// Let `copy` put files into a folder of ours, then offer what is in it. `copy` tells how many are there and returns
    /// what it could not get, in words. `name`: whose options are used.
    func gather(from name: String, total: Int, _ copy: @escaping (URL, @escaping @MainActor (Int) -> Void) async throws -> [String]) {
        guard !isBusy else {
            library.failure = String(localized: "Another import is still going on. Try again when it has ended.")
            return
        }
        gathered = (0, total)
        gathering = Task {
            var folder: URL?
            do {
                let new = try Staging.make()
                folder = new
                let problems = try await copy(new) { done in self.gathered?.done = done }
                try Task.checkCancellation()
                gathered = nil
                staging = new
                sourceName = name
                await open([new])
                if !problems.isEmpty { problem = problems.prefix(5).joined(separator: "\n") }
            } catch {
                // (closed: another may have begun)
                if !Task.isCancelled { gathered = nil }
                Staging.remove(folder)
                if !(error is CancellationError) { library.failure = text(of: error) }
            }
        }
    }

    /// Offer what was shared from other apps.
    func takeShared(from inbox: ShareInbox) {
        let count = inbox.ready().count
        guard count > 0, !isBusy else { return }
        gather(from: "Share", total: count) { folder, _ in
            try inbox.empty(into: folder)
            return []
        }
    }

    /// Show `candidates`, which begin with those shown before. New ones are chosen; what the person chose or left stays so.
    private func offer(_ candidates: [Candidate]) {
        let before = shots
        let picked = Set(before.filter { chosen.contains($0.id) }.flatMap(\.indexes))
        let left = Set(before.filter { $0.isNew && !chosen.contains($0.id) }.flatMap(\.indexes))
        shots = Shot.group(candidates)
        chosen = Set(
            shots.filter { shot in
                if shot.indexes.contains(where: picked.contains) { return true }
                return shot.isNew && choosesNew && !shot.indexes.contains(where: left.contains)
            }.map(\.id))
    }

    /// `all`: every shot there is, so those still to be listed follow.
    func choose(_ shots: [Shot], _ on: Bool, all: Bool = false) {
        let ids = shots.filter(\.isNew).map(\.id)
        if on { chosen.formUnion(ids) } else { chosen.subtract(ids) }
        if all { choosesNew = on }
    }

    /// The picture of a shot, 320 pixels at most. Cancelled with its task while it waits for its turn.
    func thumbnail(of shot: Shot) async -> CGImage? {
        let key = NSNumber(value: shot.id)
        if let kept = pictures.object(forKey: key) { return kept }
        let (cache, camera, review) = (pictures, camera, review)
        let picture: CGImage?
        if let camera {
            guard cameraFiles.indices.contains(shot.id) else { return nil }
            let file = cameraFiles[shot.id]
            picture = await turns.take { [self] in
                if let own = await camera.thumbnail(file) { return own }
                guard let url = await camera.url(of: file) else { return nil }
                return await thumbnail(at: url)
            }
        } else if shot.isVideo {
            picture = await turns.take { try? await VideoFrames.image(of: URL(filePath: shot.files[0].path), longEdge: 320) }
        } else if let review {
            picture = try? await library.engine?.candidateThumbnail(review, shot.id, longEdge: 320)
        } else {
            picture = nil
        }
        if let picture { cache.setObject(picture, forKey: key, cost: picture.bytesPerRow * picture.height) }
        return picture
    }

    private func thumbnail(at url: URL) async -> CGImage? {
        let opened = url.startAccessingSecurityScopedResource()
        defer { if opened { url.stopAccessingSecurityScopedResource() } }
        if VideoFrames.isVideo(url) { return try? await VideoFrames.image(of: url, longEdge: 320) }
        guard let engine = library.engine, let review = try? await engine.reviewImport([url.path(percentEncoded: false)]) else { return nil }
        return try? await engine.candidateThumbnail(review, 0, longEdge: 320)
    }

    // MARK: Cards and cameras

    /// Offer what is on a connected card or camera, from its first file on.
    func open(_ camera: any Camera) {
        cameras.answered()
        guard !isBusy, library.engine != nil else {
            library.failure = String(localized: "Another import is still going on. Try again when it has ended.")
            return
        }
        self.camera = camera
        sourceName = camera.name
        choices = .remembered(for: sourceName)
        choices.removesOriginals = false
        connect()
    }

    /// Also again, after a problem.
    func connect() {
        guard let camera else { return }
        generation += 1
        let mine = generation
        listing?.cancel()
        (cameraProblem, cameraFiles, arriving, shots, chosen, listing) = (nil, [], [], [], [], nil)
        (choosesNew, reading) = (true, true)
        renewPictures()
        Task {
            do {
                try await camera.open { [weak self] in self?.listed($0, from: camera) }
                while mine == generation, let listing { await listing.value }
            } catch {
                if mine == generation, self.camera === camera, cameraProblem == nil { cameraProblem = text(of: error) }
            }
            if mine == generation { reading = false }
        }
    }

    private func listed(_ files: [CameraFile], from camera: any Camera) {
        if following?.camera === camera {
            following?.waiting += files
            Task { await follow() }
            return
        }
        guard self.camera === camera else { return }
        arriving += files
        guard listing == nil else { return }
        let mine = generation
        listing = Task {
            while mine == generation, !arriving.isEmpty, let engine = library.engine {
                let all = cameraFiles + arriving
                arriving = []
                // (all of them again: whether one of a burst is known depends on the others)
                guard let found = try? await engine.lookUp(all.map(\.listed)), mine == generation else { break }
                cameraFiles = all
                offer(found)
                // (a camera lists its files one by one)
                try? await Task.sleep(for: .milliseconds(150))
            }
            if mine == generation { listing = nil }
        }
    }

    private func found(_ camera: any Camera) {
        // (the one that was just unplugged is back)
        guard let old = self.camera, cameraProblem != nil, !cameras.has(old), old.name == camera.name else { return }
        self.camera = camera
        cameras.answered()
        connect()
    }

    private func lost(_ camera: any Camera) {
        if following?.camera === camera { stopFollowing(why: String(localized: "“\(camera.name)” was disconnected.")) }
        guard self.camera === camera else { return }
        generation += 1
        listing?.cancel()
        (listing, arriving, shots, chosen, reading) = (nil, [], [], [], false)
        cameraProblem = String(localized: "“\(camera.name)” was disconnected. Connect it again to go on.")
    }

    /// Import `files` while they are fetched. Returns what happened, told so that it is clear what is missing.
    private func deliver(_ files: [CameraFile], from camera: any Camera, _ choices: ImportChoices, albumName: String, backup: String?, _ engine: Engine) async throws -> ImportSummary {
        let staging = try Staging.make()
        defer { Staging.remove(staging) }
        var choices = choices
        // (a preset may ask for it; nothing is ever removed from a camera or its card)
        choices.removesOriginals = false
        let delivery = await CameraDelivery(files, from: camera, staging: staging) { [cameras] in cameras.has(camera) }
        self.delivery = delivery
        defer {
            self.delivery = nil
            delivery.finish()
        }
        let parameters = choices.parameters(paths: delivery.paths, newAlbum: albumName, staged: delivery.isStaged, backup: backup)
        let summary = try await engine.importPhotos(.object(parameters), from: delivery)
        let missing = summary.failed.count { $0.reason == CameraDelivery.gone }
        guard missing > 0 else { return summary }
        let text = missing == 1
            ? String(localized: "“\(camera.name)” was disconnected: 1 item is missing. Connect it and import again.")
            : String(localized: "“\(camera.name)” was disconnected: \(missing) items are missing. Connect it and import again.")
        return summary.told(text, instead: CameraDelivery.gone)
    }

    // MARK: New shots by themselves

    /// Close the chooser and import every shot taken from now on, with its options.
    func startFollowing() {
        guard let camera, !reading, cameraProblem == nil else { return }
        problem = choices.problem
        guard problem == nil else { return }
        choices.remember(for: sourceName)
        following = Following(camera: camera, choices: choices, albumName: albumName, album: nil)
        endReview()
    }

    private func follow() async {
        guard let engine = library.engine, var now = following, !now.isWorking, !now.waiting.isEmpty else { return }
        let files = now.waiting
        (now.waiting, now.isWorking) = ([], true)
        following = now
        let summary: ImportSummary
        do {
            var backup: URL?
            if let folder = now.choices.backup { backup = try folder.url() }
            let opened = backup?.startAccessingSecurityScopedResource() == true
            defer { if opened { backup?.stopAccessingSecurityScopedResource() } }
            var choices = now.choices
            if let album = now.album { choices.album = album }
            choices.renameStart += Double(now.summary.imported.count)
            summary = try await deliver(files, from: now.camera, choices, albumName: now.album == nil ? now.albumName : "", backup: backup?.path(percentEncoded: false), engine)
        } catch {
            summary = .failure(files.map { ImportFailure(path: $0.name, reason: text(of: error)) })
        }
        guard following != nil else {
            // (stopped meanwhile: the result was told without these)
            result = [result, summary.message()].compactMap(\.self).joined(separator: "\n")
            return
        }
        following?.summary = now.summary.adding(summary)
        following?.album = summary.album ?? following?.album
        following?.isWorking = false
        await follow()
    }

    func stopFollowing(why: String? = nil) {
        guard let last = following else { return }
        following = nil
        last.camera.close()
        result = [why, last.summary.message(backup: last.choices.backup?.name)].compactMap(\.self).joined(separator: "\n")
    }

    /// Leave without importing.
    func close() {
        gathering?.cancel()
        gathered = nil
        guard isChoosing else { return }
        camera?.close()
        endReview()
        stopAccess()
    }

    func startImport() async {
        guard let engine = library.engine, review != nil || camera != nil, !importing else { return }
        let picked = shots.filter { chosen.contains($0.id) }
        guard !picked.isEmpty else { return }
        problem = choices.problem
        guard problem == nil else { return }
        do {
            try URL.documentsDirectory.checkSpace(for: isStaged ? 0 : chosenBytes)
            let backup = try choices.backup?.url()
            if let backup, backup.startAccessingSecurityScopedResource() { opened.append(backup) }
            try backup?.checkSpace(for: chosenBytes)
            choices.remember(for: sourceName)
            let (camera, files) = (camera, camera == nil ? [] : picked.flatMap(\.wanted).map { cameraFiles[$0] })
            let paths = picked.flatMap { shot in shot.wanted.compactMap { index in zip(shot.indexes, shot.files).first { $0.0 == index }?.1.path } }
            let (choices, albumName, backupPath) = (choices, albumName, backup?.path(percentEncoded: false))
            let parameters = choices.parameters(paths: paths, newAlbum: albumName, staged: isStaged, backup: backupPath)
            let backupName = choices.backup?.name
            importing = true
            endReview()
            defer {
                importing = false
                camera?.close()
                stopAccess()
            }
            let summary = try await BackgroundWork.run(
                String(localized: "Importing Photos"), progress: { [self] in importProgress }, cancel: { [self] in cancel(importTask) }
            ) {
                if let camera { return try await deliver(files, from: camera, choices, albumName: albumName, backup: backupPath, engine) }
                return try await engine.importPhotos(.object(parameters))
            }
            // (a bracket is found by its times and exposures, which the engine has read by now)
            brackets = (try? await engine.bracketSets(summary.imported)) ?? []
            result = summary.message(backup: backupName)
        } catch {
            // (over the sheet while it is there)
            if isChoosing { problem = text(of: error) } else { library.failure = text(of: error) }
        }
    }

    private var importProgress: (part: Double, text: String) {
        guard let task = importTask, task.total > 0 else { return (0, "") }
        return (Double(task.done) / Double(task.total), String(localized: "\(Int(task.done)) of \(Int(task.total))"))
    }

    func cancel(_ task: BackgroundTask?) {
        guard let task, let engine = library.engine else { return }
        Task {
            await library.report { try await engine.cancelTask(task.id) }
            delivery?.stop()
        }
    }

    private func endReview() {
        // (what is still being listed is for nobody)
        generation += 1
        listing?.cancel()
        (listing, camera, cameraProblem, cameraFiles, arriving) = (nil, nil, nil, [], [])
        choosesNew = true
        renewPictures()
        reading = false
        review = nil
        shots = []
        chosen = []
        albumName = ""
        incomplete = false
    }

    /// (what still waits for the old ones ends by itself)
    private func renewPictures() {
        pictures = NSCache()
        pictures.totalCostLimit = 64 << 20
        turns = Turns(3)
    }

    private func stopAccess() {
        opened.forEach { $0.stopAccessingSecurityScopedResource() }
        opened = []
        Staging.remove(staging)
        staging = nil
    }

    private func remember(_ urls: [URL]) {
        let folders = urls.filter(\.hasDirectoryPath).compactMap(SavedFolder.init)
        guard !folders.isEmpty else { return }
        let names = Set(folders.map(\.name))
        sources = Array((folders + sources.filter { !names.contains($0.name) }).prefix(5))
        UserDefaults.standard.set(try? JSONEncoder().encode(sources), forKey: Self.sourcesKey)
    }

    nonisolated deinit {}
}

nonisolated extension ImportSummary {
    static var empty: Self { .failure([]) }

    static func failure(_ failed: [ImportFailure]) -> Self {
        Self(imported: [], restored: [], duplicates: 0, failed: failed, backedUp: 0, noBackup: [], kept: [], cancelled: false, album: nil, stopped: nil)
    }

    func adding(_ more: Self) -> Self {
        Self(
            imported: imported + more.imported, restored: restored + more.restored, duplicates: duplicates + more.duplicates, failed: failed + more.failed,
            backedUp: backedUp + more.backedUp, noBackup: noBackup + more.noBackup, kept: kept + more.kept, cancelled: cancelled || more.cancelled,
            album: more.album ?? album, stopped: more.stopped ?? stopped)
    }

    /// Without `failed`'s entries that are only told as `stopped`.
    func told(_ stopped: String, instead reason: String) -> Self {
        Self(
            imported: imported, restored: restored, duplicates: duplicates, failed: failed.filter { $0.reason != reason }, backedUp: backedUp,
            noBackup: noBackup, kept: kept, cancelled: cancelled, album: album, stopped: stopped)
    }

    /// The result in words. Problems name their files, the first few of them. `backup`: where the second copies went.
    func message(backup: String? = nil) -> String {
        let count = imported.count + restored.count
        var lines = [count == 1 ? String(localized: "1 item imported.") : String(localized: "\(count) items imported.")]
        if let backup, backedUp > 0 { 
            lines.append(
                backedUp == 1
                    ? String(localized: "1 second copy is on “\(backup)”, checked against its original.")
                    : String(localized: "\(Int(backedUp)) second copies are on “\(backup)”, checked against the originals."))
        }
        if cancelled { lines.append(String(localized: "Stopped before the end.")) }
        if let stopped { lines.append(stopped) }
        if duplicates > 0 { lines.append(String(localized: "\(Int(duplicates)) were in the library already.")) }
        func list(_ failures: [ImportFailure]) {
            lines += failures.prefix(5).map { "\(URL(filePath: $0.path).lastPathComponent): \($0.reason)" }
        }
        if !failed.isEmpty {
            lines.append(String(localized: "\(failed.count) could not be imported:"))
            list(failed)
        }
        if !noBackup.isEmpty {
            lines.append(String(localized: "\(noBackup.count) were imported, but have no second copy:"))
            list(noBackup)
        }
        // (an original that stays because its second copy failed is told above)
        let named = Set(noBackup.map(\.path))
        let left = kept.filter { !named.contains($0.path) }
        if !left.isEmpty {
            lines.append(String(localized: "\(left.count) were imported, and are still on the source:"))
            list(left)
        } else if !kept.isEmpty {
            lines.append(String(localized: "Their originals were not removed from the source."))
        }
        return lines.joined(separator: "\n")
    }
}
