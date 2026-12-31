import LightCraftBridge
import Observation
import PDFKit
import UIKit

/// One print being set up: its settings, the engine's pages, and the picture of one of them.
@Observable
final class PrintModel {
    var settings: PageSettings { didSet { if settings != oldValue { refresh() } } }
    private(set) var pages: PrintPages?
    private(set) var templates: [Template] = []
    /// The default one first.
    private(set) var folders: [Folder] = []
    private(set) var profiles = PageSettings.kept()
    private(set) var picture: UIImage?
    private(set) var problem: String?
    private(set) var isPreparing = false
    /// On screen, from 0. Only packages show more than the first.
    var page = 0 { didSet { if page != oldValue { show() } } }
    /// The chosen frame of a package.
    var chosen: Int?

    let photos: [UInt64]
    private let library: LibraryModel
    private var staging: URL?
    private var document: PDFDocument?
    private var making: Task<Void, Never>?

    nonisolated struct Template: Decodable, Identifiable, Sendable {
        let name: String
        let folder: String
        var id: String { name }
    }
    nonisolated struct Folder: Decodable, Identifiable, Sendable {
        let name: String
        let `default`: Bool
        var id: String { name }
        var title: String { `default` ? String(localized: "My Templates") : name }
    }
    private nonisolated struct Templates: Decodable, Sendable { let folders: [Folder]; let templates: [Template] }

    func templates(in folder: Folder) -> [Template] { templates.filter { $0.folder == folder.name } }

    init(photos: [UInt64], library: LibraryModel) {
        self.photos = photos
        self.library = library
        settings = UserDefaults.standard.data(forKey: "pageSettings").flatMap { try? JSONDecoder().decode(PageSettings.self, from: $0) } ?? PageSettings()
    }

    func begin() async {
        await library.report { staging = try Staging.make() }
        await listTemplates()
        refresh()
    }

    func end() {
        making?.cancel()
        Staging.remove(staging)
        staging = nil
    }

    var frames: [PrintPages.Frame] { settings.layout.hasFrames ? (pages?.frames ?? []).filter { $0.page == page } : [] }
    var frame: PrintPages.Frame? { frames.first { $0.id == chosen } }
    var pageCount: Int { settings.layout.hasFrames ? pages?.pages ?? 1 : 1 }
    var isEmpty: Bool { settings.layout.hasFrames && pages?.frames.isEmpty == true }
    var canPrint: Bool { !isPreparing && !isEmpty && problem == nil && picture != nil }

    // MARK: Preview

    /// Bring the engine's pages up to date and draw them. Changes made quickly after each other are drawn once.
    private func refresh() {
        making?.cancel()
        making = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let engine = library.engine, let staging else { return }
            UserDefaults.standard.set(try? JSONEncoder().encode(settings), forKey: "pageSettings")
            do {
                try await arrange(engine)
                guard !Task.isCancelled else { return }
                page = min(page, pageCount - 1)
                if let chosen, !(pages?.frames.contains { $0.id == chosen } ?? false) { self.chosen = nil }
                if isEmpty {
                    (document, picture, problem) = (nil, nil, nil)
                    return
                }
                let file = staging.appending(path: "\(UUID().uuidString).pdf")
                defer { try? FileManager.default.removeItem(at: file) }
                try await write(file, engine, preview: true)
                guard !Task.isCancelled else { return }
                // (from memory: the file goes)
                document = PDFDocument(data: try Data(contentsOf: file))
                problem = nil
                show()
            } catch {
                guard !Task.isCancelled else { return }
                (document, picture, problem) = (nil, nil, text(of: error))
            }
        }
    }

    private func show() {
        picture = document?.page(at: min(page, max(0, (document?.pageCount ?? 1) - 1))).map { $0.thumbnail(of: CGSize(width: 1400, height: 1400), for: .mediaBox) }
    }

    /// Give the engine the settings, and read what it makes of them.
    private func arrange(_ engine: Engine) async throws {
        var now: PrintPages = try await engine.ask(.setPrint(settings.printParameters))
        if settings.layout == .free {
            // (frames of an earlier print, or of a template, take the photos of this one)
            var given = false
            for (index, frame) in now.frames.enumerated() where frame.photo.map(photos.contains) != true {
                try await engine.run(.setFramePhoto(frame.id, photos[index % photos.count]))
                given = true
            }
            if given { now = try await engine.ask(.printSettings) }
        }
        pages = now
    }

    private func write(_ file: URL, _ engine: Engine, preview: Bool) async throws {
        if settings.hasCaptions {
            let shown = preview ? Array(photos.prefix(settings.columns * settings.rows)) : photos
            try await engine.contactSheetPDF(shown, options: settings.sheetParameters, to: file)
        } else {
            try await engine.printPDF(photos, to: file, preview: preview)
        }
    }

    /// Write all pages, then `use` the file.
    func prepare(_ use: @escaping (URL) -> Void) {
        guard let file = staging?.appending(path: "LightCraft.pdf"), let engine = library.engine, !isPreparing else { return }
        isPreparing = true
        Task {
            await library.report {
                try await arrange(engine)
                try await write(file, engine, preview: false)
                use(file)
            }
            isPreparing = false
        }
    }

    // MARK: Frames

    /// Do `work` with the frames, then draw the pages again.
    private func change(_ work: @escaping (Engine) async throws -> Void) {
        guard let engine = library.engine else { return }
        Task {
            await library.report {
                // (the engine has frames only in a package's layout)
                try await engine.run(.setPrint(settings.printParameters))
                try await work(engine)
            }
            refresh()
        }
    }

    func add(_ size: CGSize) {
        change { [self] engine in
            var new: [String: JSON] = ["width": JSON(size.width), "height": JSON(size.height)]
            if settings.layout == .free { new["photo"] = JSON(photos[(pages?.frames.count ?? 0) % photos.count]) }
            let added: JSON = try await engine.ask(.addFrame(new))
            chosen = added["id"].double.map { Int($0) }
            page = added["cell"]["page"].double.map { Int($0) } ?? page
        }
    }

    func move(_ frame: PrintPages.Frame, x: Double, y: Double, snaps: Bool = false) {
        change { try await $0.run(.moveFrame(frame.id, x, y, snaps: snaps)) }
    }
    func resize(_ frame: PrintPages.Frame, width: Double, height: Double, snaps: Bool = false) {
        change { try await $0.run(.resizeFrame(frame.id, width, height, snaps: snaps)) }
    }
    func remove(_ frame: PrintPages.Frame) { change { try await $0.run(.deleteFrame(frame.id)) } }
    func use(_ photo: UInt64, in frame: PrintPages.Frame) { change { try await $0.run(.setFramePhoto(frame.id, photo)) } }
    func arrange(_ frame: PrintPages.Frame, _ order: String) { change { try await $0.run(.stackFrame(frame.id, order)) } }
    func put(_ frame: PrintPages.Frame, onPage new: Int) {
        change { [self] in
            try await $0.run(.setFramePage(frame.id, new))
            page = new
        }
    }
    func packFrames() { change { try await $0.run(.packFrames) } }
    func removeAll() { change { try await $0.run(.clearFrames) } }
    func addPage() {
        change { [self] in
            let new: JSON = try await $0.ask(.newPrintPage)
            pages = try await $0.ask(.printSettings)
            page = new["page"].double.map { Int($0) } ?? page
        }
    }

    /// Back to how a first print is set up. Templates stay.
    func reset() {
        guard let engine = library.engine else { return }
        Task {
            await library.report { try await engine.run(.resetPrint) }
            (settings, page, chosen) = (PageSettings(), 0, nil)
            refresh()
        }
    }

    // MARK: Profiles

    func use(profile file: URL) {
        guard let engine = library.engine else { return }
        Task {
            await library.report {
                let opened = file.startAccessingSecurityScopedResource()
                defer { if opened { file.stopAccessingSecurityScopedResource() } }
                // (read first, so a file that is no profile is not kept)
                let name = try await engine.loadProofProfile(file, relative: false, paper: false).name
                let data = try await Task.detached { try Data(contentsOf: file) }.value
                settings.profile = try PageSettings.keep(data, named: name.isEmpty ? file.deletingPathExtension().lastPathComponent : name)
                profiles = PageSettings.kept()
            }
        }
    }

    /// The chosen one is not needed any more.
    func removeProfile() {
        guard let name = settings.profile else { return }
        settings.profile = nil
        do { try FileManager.default.removeItem(at: PageSettings.file(of: name)) } catch { library.failure = error.localizedDescription }
        profiles = PageSettings.kept()
    }

    // MARK: Templates

    private func listTemplates() async {
        if let new = await library.ask(.printTemplates, as: Templates.self) { (templates, folders) = (new.templates, new.folders) }
    }

    /// Moves templates and changes their folders.
    func organize(_ call: Call) { withTemplates { try await $0.run(call) } }

    private func withTemplates(_ work: @escaping (Engine) async throws -> Void) {
        guard let engine = library.engine else { return }
        Task {
            await library.report { try await work(engine) }
            await listTemplates()
        }
    }

    func apply(_ template: Template) {
        withTemplates { [self] engine in
            let now: PrintPages = try await engine.ask(.applyPrintTemplate(template.name))
            settings.read(now.settings)
            (page, chosen) = (0, nil)
            refresh()
        }
    }
    func saveTemplate(_ name: String) {
        withTemplates { [self] engine in
            try await engine.run(.setPrint(settings.printParameters))
            try await engine.run(.savePrintTemplate(name))
        }
    }
    func delete(_ template: Template) { withTemplates { try await $0.run(.deletePrintTemplate(template.name)) } }
    func importTemplate(_ file: URL) {
        withTemplates { engine in
            let opened = file.startAccessingSecurityScopedResource()
            defer { if opened { file.stopAccessingSecurityScopedResource() } }
            try await engine.run(.importPrintTemplate(file.path(percentEncoded: false)))
        }
    }
    func share(_ template: Template, _ use: @escaping (ExportModel.Shared) -> Void) {
        withTemplates { engine in
            let folder = try Staging.make()
            let file = folder.appending(path: template.name.replacingOccurrences(of: "/", with: "-") + ".lcprint")
            try await engine.run(.exportPrintTemplate(template.name, to: file.path(percentEncoded: false)))
            use(.init(files: [file], folder: folder))
        }
    }

    nonisolated deinit {}
}
