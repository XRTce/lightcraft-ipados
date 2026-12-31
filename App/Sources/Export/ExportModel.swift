import Accessibility
import LightCraftBridge
import Observation
import UIKit
import UniformTypeIdentifiers

/// Exporting: the settings the sheet shows, presets, and the running export. One at a time; it goes on when its sheet or
/// window closes.
@Observable
final class ExportModel {
    nonisolated enum Destination: String, CaseIterable, Identifiable, Codable { case folder, photos, share, immich; var id: Self { self } }

    nonisolated struct Job: Codable {
        /// Of the preset, when several run: its files get a folder of that name.
        var preset: String?
        var settings: ExportSettings
    }

    /// The last export, to do the same with other photos.
    nonisolated struct Last: Codable {
        let jobs: [Job]
        let destination: Destination
        let folder: SavedFolder?
        let album: String
        var immich: ImmichTarget?

        var place: String {
            switch destination {
            case .folder: folder?.name ?? ""
            case .photos: album.isEmpty ? String(localized: "Photos") : album
            case .share: String(localized: "Share")
            case .immich: immich.map { $0.album.isEmpty ? "Immich" : $0.album } ?? ""
            }
        }
    }

    /// Finished files for the share sheet.
    struct Shared: Identifiable { let id = UUID(); let files: [URL]; let folder: URL? }

    var settings: ExportSettings { didSet { save(settings, "exportSettings") } }
    var destination: Destination { didSet { UserDefaults.standard.set(destination.rawValue, forKey: "exportDestination") } }
    var folder: SavedFolder? { didSet { save(folder, "exportFolder") } }
    /// In Photos; empty for none.
    var album: String { didSet { UserDefaults.standard.set(album, forKey: "exportAlbum") } }
    private(set) var presets: [ExportPreset] = []
    private(set) var last: Last? { didSet { save(last, "lastExport") } }

    private(set) var isRunning = false
    private(set) var isStopping = false
    private var finished = 0
    private var total = 0
    /// Until the person has seen it.
    var report: ExportReport?
    var shared: Shared?

    private let library: LibraryModel
    private let outbox: Outbox?
    /// Gets originals that are only in Immich. It throws when one can't be had: a small export must not pass for a full one.
    @ObservationIgnored var fetch: ([UInt64]) async throws -> Void = { _ in }
    /// Where in Immich. The sheet fills it in, as the album depends on the photos.
    var immich: ImmichTarget?

    init(library: LibraryModel, outbox: Outbox? = nil) {
        (self.library, self.outbox) = (library, outbox)
        let defaults = UserDefaults.standard
        settings = Self.saved("exportSettings") ?? ExportSettings(values: ["format": "jpeg", "quality": 90])
        folder = Self.saved("exportFolder")
        destination = defaults.string(forKey: "exportDestination").flatMap(Destination.init) ?? .photos
        album = defaults.string(forKey: "exportAlbum") ?? ""
        last = Self.saved("lastExport")
        #if DEBUG
        // (UI tests: a folder as if it had been picked)
        if let path = defaults.string(forKey: "exportTo") { folder = SavedFolder(URL(filePath: path, directoryHint: .isDirectory)) }
        #endif
    }

    private static func saved<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    private func save(_ value: some Encodable, _ key: String) { UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key) }

    // MARK: Presets

    private var recent: [String] {
        get { UserDefaults.standard.stringArray(forKey: "recentExportPresets") ?? [] }
        set { UserDefaults.standard.set(Array(newValue.prefix(10)), forKey: "recentExportPresets") }
    }

    func loadPresets() async { show(await library.ask(.exportPresets)) }

    func savePreset(_ name: String) async {
        guard let all = await library.ask(.saveExportPreset(name, settings), as: [ExportPreset].self) else { return }
        used([name])
        show(all)
    }

    func deletePreset(_ name: String) async { show(await library.ask(.deleteExportPreset(name))) }

    private func show(_ all: [ExportPreset]?) { if let all { presets = ExportPreset.sorted(all, recent: recent) } }

    private func used(_ names: [String]) { recent = names + recent.filter { !names.contains($0) } }

    // MARK: Running

    /// 0 to 1.
    var progress: Double {
        let task = library.tasks.first { $0.kind == "export" }
        return total == 0 ? 0 : min(Double(finished) + Double(task?.done ?? 0), Double(total)) / Double(total)
    }
    var progressText: String {
        let task = library.tasks.first { $0.kind == "export" }
        return String(localized: "Exporting \(min(finished + Int(task?.done ?? 0) + 1, max(total, 1))) of \(total)")
    }

    func stop() {
        guard isRunning else { return }
        isStopping = true
        if let task = library.tasks.first(where: { $0.kind == "export" }), let engine = library.engine {
            Task { await library.report { try await engine.cancelTask(task.id) } }
        }
    }

    /// Export to ``destination``. `bytes`: about what the files will take, if known.
    func start(_ photos: [UInt64], _ jobs: [Job], bytes: UInt64) {
        start(
            photos, Last(jobs: jobs, destination: destination, folder: folder, album: album.trimmingCharacters(in: .whitespacesAndNewlines), immich: destination == .immich ? immich : nil),
            bytes: bytes)
    }

    /// With the settings and to the place of the last export.
    func exportAgain(_ photos: [UInt64]) { if let last { start(photos, last, bytes: 0) } }

    private func start(_ photos: [UInt64], _ export: Last, bytes: UInt64) {
        guard !isRunning, !photos.isEmpty else { return }
        last = export
        let (jobs, destination, folder, album) = (export.jobs, export.destination, export.folder, export.album)
        Task {
            await library.report {
                switch destination {
                case .folder:
                    guard let url = try folder?.url() else { throw Problem(String(localized: "Choose a folder to export to.")) }
                    let opened = url.startAccessingSecurityScopedResource()
                    defer { if opened { url.stopAccessingSecurityScopedResource() } }
                    try url.checkSpace(for: bytes)
                    report = try await run(photos, jobs, to: url)
                case .photos:
                    let staging = try Staging.make()
                    defer { Staging.remove(staging) }
                    try staging.checkSpace(for: bytes)
                    report = try await run(photos, jobs, to: staging) { files in try await PhotosLibrary.add(files, album: album) }
                case .share:
                    let staging = try Staging.make()
                    try staging.checkSpace(for: bytes)
                    let done = try await run(photos, jobs, to: staging)
                    if done.files.isEmpty { Staging.remove(staging) } else { shared = Shared(files: done.files, folder: staging) }
                    if !done.isClean { report = done }
                case .immich:
                    guard let target = export.immich, let outbox else { throw Problem(String(localized: "Choose a server to export to.")) }
                    let staging = try outbox.newFolder()
                    try staging.checkSpace(for: bytes)
                    let done = try await run(photos, jobs, to: staging)
                    let times = library.photos.compactMap { photo in photo.captured.flatMap(EngineLibrary.date).map { (photo.id, $0) } }
                    try outbox.add(done, from: staging, to: target, taken: Dictionary(times) { $1 })
                    if done.files.isEmpty { Staging.remove(staging) }
                    if !done.isClean { report = done } else { say(String(localized: "Exported. Sending goes on in the background.")) }
                }
            }
        }
    }

    /// Write the files into `folder` and return when the last one is there and `then` has passed them on.
    func run(
        _ photos: [UInt64], _ jobs: [Job], to folder: URL, then: (([URL]) async throws -> ExportReport)? = nil
    ) async throws -> ExportReport {
        guard let engine = library.engine else { throw Problem(String(localized: "The library is not open.")) }
        guard !isRunning else { throw Problem(String(localized: "Another export is still running.")) }
        (isRunning, isStopping, finished, total) = (true, false, 0, photos.count * jobs.count)
        defer { isRunning = false }
        used(jobs.compactMap(\.preset))
        try await fetch(photos)
        return try await BackgroundWork.run(
            String(localized: "Exporting Photos"), progress: { [self] in (progress, progressText) }, cancel: { [self] in stop() }
        ) {
            var report = ExportReport()
            for job in jobs where !isStopping {
                var options = job.settings.parameters
                if jobs.count > 1, let name = job.preset {
                    let inside = job.settings[text: "subfolder", default: ""]
                    // (a preset's name may hold what a path or a template would read)
                    let safe = String(name.map { "/\\{}:".contains($0) ? "-" : $0 })
                    options["subfolder"] = JSON(inside.isEmpty ? safe : "\(safe)/\(inside)")
                }
                report.add(try await engine.export(photos, options: .object(options), to: folder), preset: job.preset)
                finished += photos.count
            }
            report.cancelled = report.cancelled || isStopping
            if let then, !report.files.isEmpty {
                let passed = try await then(report.files)
                report.files = passed.files
                report.failed += passed.failed
                report.notes += passed.notes
            }
            return report
        }
    }

    // MARK: The clipboard

    private(set) var isCopying = false
    /// Said over the window for a moment.
    private(set) var note: String?

    /// Put `photo` with its edits on the clipboard: a picture of moderate size, without metadata.
    func copy(_ photo: UInt64) {
        guard !isCopying else { return }
        isCopying = true
        Task {
            await library.report {
                let staging = try Staging.make()
                defer { Staging.remove(staging) }
                let options: JSON = ["format": "png", "longEdge": 2048, "metadata": "none"]
                guard let done = try await library.engine?.export([photo], options: options, to: staging) else { return }
                if let failure = done.failed.first { throw Problem(failure.reason) }
                guard let file = done.files.first else { return }
                UIPasteboard.general.setData(try Data(contentsOf: URL(filePath: file)), forPasteboardType: UTType.png.identifier)
                say(String(localized: "Photo Copied"))
            }
            isCopying = false
        }
    }

    private func say(_ text: String) {
        note = text
        AccessibilityNotification.Announcement(text).post()
        Task {
            try? await Task.sleep(for: .seconds(2))
            if note == text { note = nil }
        }
    }

    nonisolated deinit {}
}
