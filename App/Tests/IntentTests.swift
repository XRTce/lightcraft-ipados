import AppIntents
import ImageIO
import Testing
@testable import LightCraftPad

/// What Shortcuts runs, one action after the other as in a shortcut.
@Suite(.serialized)
struct IntentTests {
    @Test func aShortcutImportsAFolderAppliesAPresetAndExports() async throws {
        let (library, home) = try await TestMedia.library()
        let card = try TestMedia.folder("Card")
        defer { [home, card].forEach { try? FileManager.default.removeItem(at: $0) } }
        for n in 0..<2 { try TestMedia.photo(n, in: card) }
        let exporter = ExportModel(library: library)
        let engine = try await library.opened()

        let importing = ImportFolderIntent()
        importing.library = library
        importing.folder = IntentFile(fileURL: card, filename: card.lastPathComponent, type: .folder)
        importing.album = "Shortcut"
        #expect(try await importing.perform().value == 2)
        #expect(try await importing.perform().value == 0, "nothing new the second time")

        let albums = AlbumQuery()
        albums.library = library
        let album = try #require(try await albums.entities(matching: "shortcut").first)
        #expect(album.count == 2)
        let query = EditPresetQuery()
        query.library = library
        let presets = try await query.suggestedEntities()
        let preset = try #require(presets.first { ($0.group + $0.name).localizedCaseInsensitiveContains("b&w") } ?? presets.first)
        let applying = ApplyPresetIntent()
        applying.library = library
        (applying.preset, applying.album) = (preset, album)
        #expect(try await applying.perform().value == 2)
        #expect(try await engine.grid().allSatisfy(\.edited))

        let exporting = ExportIntent()
        (exporting.library, exporting.exporter) = (library, exporter)
        let exportPresets = ExportPresetQuery()
        exportPresets.library = library
        exporting.preset = try #require(try await exportPresets.suggestedEntities().first)
        exporting.album = album
        let files = try #require(try await exporting.perform().value)
        #expect(files.count == 2)
        for file in files {
            let source = try #require(CGImageSourceCreateWithData(file.data as CFData, nil))
            #expect(CGImageSourceCreateImageAtIndex(source, 0, nil) != nil)
        }

        let opening = OpenAlbumIntent()
        opening.library = library
        opening.target = album
        _ = try await opening.perform()
        let state: LibraryState = try await engine.ask(.selection)
        #expect(state.source["id"].double == Double(album.number))
    }

    @Test func anErrorReachesTheShortcutInWords() async throws {
        let (library, home) = try await TestMedia.library()
        defer { try? FileManager.default.removeItem(at: home) }
        let exporter = ExportModel(library: library)
        let exporting = ExportIntent()
        (exporting.library, exporting.exporter) = (library, exporter)
        let exportPresets = ExportPresetQuery()
        exportPresets.library = library
        exporting.preset = try #require(try await exportPresets.suggestedEntities().first)
        await #expect(throws: Problem("No photos are selected in LightCraft.")) { _ = try await exporting.perform() }
    }
}
