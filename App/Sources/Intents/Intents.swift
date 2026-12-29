import AppIntents
import LightCraftBridge
import UniformTypeIdentifiers

/// Photos an action works on when a shortcut does not say: those selected in the app.
private func chosenPhotos(in album: AlbumEntity?, _ engine: Engine) async throws -> [UInt64] {
    if let album {
        // (the grid shows the album for a moment; its own view comes back)
        let before: LibraryState = try await engine.ask(.selection)
        try await engine.run(.showAlbum(album.number))
        let photos = try await engine.grid().map(\.id)
        if case .object(let source) = before.source { try await engine.run(Call("library.source", source)) }
        guard !photos.isEmpty else { throw Problem(String(localized: "The album “\(album.name)” has no photos.")) }
        return photos
    }
    let selected = try await engine.ask(.selection, as: LibraryState.self).selection.ids
    guard !selected.isEmpty else { throw Problem(String(localized: "No photos are selected in LightCraft.")) }
    return selected
}

struct ImportFolderIntent: AppIntent {
    static let title: LocalizedStringResource = "Import Photos from Folder"
    static let description = IntentDescription("Copies the new photos of a folder, card or drive into your library.")

    @Parameter(title: "Folder", supportedContentTypes: [.folder]) var folder: IntentFile
    @Parameter(title: "New Album") var album: String?
    @Dependency var library: LibraryModel

    static var parameterSummary: some ParameterSummary { Summary("Import photos from \(\.$folder)") { \.$album } }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let engine = try await library.opened()
        guard let url = folder.fileURL else { throw Problem(String(localized: "The folder can't be read.")) }
        let opened = url.startAccessingSecurityScopedResource()
        defer { if opened { url.stopAccessingSecurityScopedResource() } }
        let review = try await engine.reviewImport([url.path(percentEncoded: false)])
        let new = Shot.group(review.candidates()).filter(\.isNew).flatMap(\.files).filter { $0.state == .new }.map(\.path)
        guard !new.isEmpty else { return .result(value: 0, dialog: "There are no new photos in this folder.") }
        let options = ImportChoices().parameters(paths: new, newAlbum: album ?? "", staged: false, backup: nil)
        let summary = try await engine.importPhotos(.object(options))
        if summary.imported.isEmpty, summary.restored.isEmpty, !summary.failed.isEmpty { throw Problem(summary.message()) }
        return .result(value: summary.imported.count + summary.restored.count, dialog: "\(summary.message())")
    }
}

struct ApplyPresetIntent: AppIntent {
    static let title: LocalizedStringResource = "Apply Edit Preset"
    static let description = IntentDescription("Applies a preset to the photos of an album, or to the selected photos. You can undo it in the app.")

    @Parameter(title: "Preset") var preset: EditPresetEntity
    @Parameter(title: "Album") var album: AlbumEntity?
    @Dependency var library: LibraryModel

    static var parameterSummary: some ParameterSummary { Summary("Apply \(\.$preset) to \(\.$album)") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Int> {
        let engine = try await library.opened()
        let photos = try await chosenPhotos(in: album, engine)
        try await engine.run(.applyPreset(preset.id, to: photos))
        try await engine.saveAll()
        return .result(value: photos.count)
    }
}

struct ExportIntent: AppIntent {
    static let title: LocalizedStringResource = "Export Photos"
    static let description = IntentDescription("Exports the photos of an album, or the selected photos, with an export preset and gives the files to the next action.")

    @Parameter(title: "Export Preset") var preset: ExportPresetEntity
    @Parameter(title: "Album") var album: AlbumEntity?
    @Dependency var library: LibraryModel
    @Dependency var exporter: ExportModel

    static var parameterSummary: some ParameterSummary { Summary("Export \(\.$album) with \(\.$preset)") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let engine = try await library.opened()
        let photos = try await chosenPhotos(in: album, engine)
        guard let found = try await engine.ask(.exportPresets, as: [ExportPreset].self).first(where: { $0.name == preset.id }) else {
            throw Problem(String(localized: "There is no export preset “\(preset.id)”."))
        }
        // (the next action reads the files after this returns: they go when the app starts again)
        let report = try await exporter.run(photos, [.init(preset: found.name, settings: found.settings)], to: try Staging.make())
        guard report.isClean else { throw Problem(report.message) }
        return .result(value: report.files.map { IntentFile(fileURL: $0) })
    }
}

struct OpenAlbumIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Album"
    @Parameter(title: "Album") var target: AlbumEntity
    @Dependency var library: LibraryModel

    @MainActor func perform() async throws -> some IntentResult {
        try await library.opened().run(.showAlbum(target.number))
        return .result()
    }
}

struct LightCraftShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenAlbumIntent(), phrases: ["Open an album in \(.applicationName)", "Show \(\.$target) in \(.applicationName)"],
            shortTitle: "Open Album", systemImageName: "rectangle.stack")
        AppShortcut(
            intent: ExportIntent(), phrases: ["Export photos with \(.applicationName)"], shortTitle: "Export Photos",
            systemImageName: "square.and.arrow.up")
        AppShortcut(
            intent: ImportFolderIntent(), phrases: ["Import photos into \(.applicationName)"], shortTitle: "Import Folder",
            systemImageName: "square.and.arrow.down")
    }
}
