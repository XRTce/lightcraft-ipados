import Foundation
import ImageIO
import Testing
@testable import LightCraftPad

/// Export settings, presets, and an export through the model the sheet uses.
struct ExportTests {
    @Test func aSizeReplacesTheOneBefore() {
        var settings = ExportSettings(values: ["longEdge": 1000, "dontEnlarge": false])
        settings.size = .init(mode: .dimensions, value: 800, height: 600)
        #expect(settings.values["longEdge"] == nil && settings.values["width"] == 800 && settings.values["height"] == 600)
        #expect(settings.size == .init(mode: .dimensions, value: 800, height: 600) && settings.enlarges)
        settings.size = .init()
        #expect(settings.size.mode == .full && settings.values["longEdge"] == 0, "0 also replaces a preset's size")

        let desktop = ExportSettings(values: ["resize": ["mode": "megapixels", "value": 8, "dontEnlarge": false]])
        #expect(desktop.size == .init(mode: .megapixels, value: 8, height: 2048) && desktop.enlarges)
    }

    @Test func theEngineIsNotAskedForWhatTheFormatCannotDo() {
        var settings = ExportSettings(values: ["format": "tiff", "bitDepth": 32, "limitKb": 500, "hdr": true, "addToPhotos": true])
        #expect(settings.parameters["bitDepth"] == 32 && settings.parameters["limitKb"] == nil && settings.parameters["addToPhotos"] == nil)
        settings.format = .webp
        #expect(settings.parameters["bitDepth"] == nil && settings.parameters["hdr"] == nil)
        settings[right: "creator"] = "Someone"
        #expect(settings.parameters["rights"] != nil)
        settings.metadata = "none"
        #expect(settings.parameters["rights"] == nil)
        settings[right: "creator"] = ""
        #expect(settings.values["rights"] == nil)
    }

    @Test func presetsUsedLastComeFirst() {
        let presets = ["A", "B", "C"].map { ExportPreset(name: $0, builtin: false, params: [:]) }
        #expect(ExportPreset.sorted(presets, recent: ["C", "gone"]).map(\.name) == ["C", "A", "B"])
    }

    @Test func aPresetComesBackAsItWasSaved() async throws {
        let library = try await demo()
        let exporter = ExportModel(library: library)
        exporter.settings = ExportSettings(values: ["format": "png", "bitDepth": 16, "longEdge": 640, "watermark": ["text": "Mine", "size": 0.1]])
        await exporter.savePreset("Delivery")
        #expect(library.failure == nil && exporter.presets.first?.name == "Delivery")
        #expect(exporter.presets.first?.settings.parameters == exporter.settings.parameters)
        await exporter.deletePreset("Delivery")
        #expect(!exporter.presets.contains { $0.name == "Delivery" })
    }

    @Test func severalPresetsMakeOneExportWithAFolderEach() async throws {
        let library = try await demo()
        let exporter = ExportModel(library: library)
        let folder = try Staging.make()
        defer { Staging.remove(folder) }
        let photos = library.photos.prefix(2).map(\.id)
        let jobs = [
            ExportModel.Job(preset: "Small", settings: .init(values: ["format": "jpeg", "longEdge": 200, "colorSpace": "displayP3"])),
            ExportModel.Job(preset: "Web/Tiny", settings: .init(values: ["format": "png", "longEdge": 100])),
        ]
        let report = try await exporter.run(photos, jobs, to: folder)
        #expect(report.isClean && report.files.count == 4 && !exporter.isRunning, "\(report)")
        #expect(Set(report.files.map { $0.deletingLastPathComponent().lastPathComponent }) == ["Small", "Web-Tiny"])
        let source = try #require(CGImageSourceCreateWithURL(report.files[0] as CFURL, nil))
        let picture = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(max(picture.width, picture.height) == 200)
        // (the profile is the engine's own, so the system has no name for it)
        #expect(picture.colorSpace?.isWideGamutRGB == true, "\(String(describing: picture.colorSpace))")
    }

    @Test func aReportNamesWhatWentWrong() {
        var report = ExportReport(files: [URL(filePath: "/a.jpg")], bytes: 10)
        #expect(report.isClean)
        report.failed = (1...7).map { .init(name: "\($0).raw", reason: "unreadable") }
        #expect(!report.isClean && report.message.contains("1.raw: unreadable") && !report.message.contains("7.raw"))
    }

    private func demo() async throws -> LibraryModel {
        let library = LibraryModel(folder: nil)
        library.start()
        for _ in 0..<1500 where library.photos.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        try #require(!library.photos.isEmpty)
        return library
    }
}
