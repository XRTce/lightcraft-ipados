import ImageIO
import LightCraftBridge
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import LightCraftPad

/// Import and export around their models: what is copied, named, repeated, and told.
struct DeliveryTests {
    @Test func anImportPresetComesBackAsItWasSaved() {
        let name = "Test \(UUID().uuidString)"
        var choices = ImportChoices()
        choices.rename = "{date}-{seq:3}"
        choices.keywords = "wedding"
        choices.removesOriginals = true
        ImportChoices.presets[name] = choices
        #expect(ImportChoices.presets[name] == choices)
        ImportChoices.presets[name] = nil
        #expect(ImportChoices.presets[name] == nil)
    }

    @Test func aSecondCopyThatFailedIsToldApartFromTheImport() {
        func summary(_ backedUp: UInt64, _ failed: [ImportFailure]) -> ImportSummary {
            ImportSummary(imported: [1, 2, 3], restored: [], duplicates: 0, failed: [], backedUp: backedUp, noBackup: failed, kept: failed, cancelled: false, stopped: nil)
        }
        #expect(summary(3, []).message(backup: "SSD").contains("3 second copies are on “SSD”"))
        let failure = ImportFailure(path: "/Card/A.JPG", reason: "the drive is full")
        let text = summary(2, [failure]).message(backup: "SSD")
        #expect(text.contains("3 items imported") && text.contains("2 second copies") && text.contains("1 were imported, but have no second copy:\nA.JPG: the drive is full"))
        #expect(text.contains("originals were not removed"))
    }

    @Test func aCopyIsCheckedOnTheSecondDriveAndNothingIsRemovedWhenItFails() async throws {
        let (library, home) = try await TestMedia.library()
        let card = try TestMedia.folder("Card"), drive = try TestMedia.folder("Drive")
        defer { [home, card, drive].forEach { try? FileManager.default.removeItem(at: $0) } }
        for n in 0..<2 { try TestMedia.photo(n, in: card) }
        let importer = ImportModel(library: library)
        await importer.open([card])
        importer.choices.backup = SavedFolder(drive)
        importer.choices.removesOriginals = true
        importer.chosen = [importer.shots[0].id]
        await importer.startImport()
        #expect(importer.result?.contains("1 second copy") == true, "\(importer.result ?? library.failure ?? "")")
        #expect(try FileManager.default.contentsOfDirectory(atPath: card.path(percentEncoded: false)).count == 1, "its original went, checked twice")

        // the drive is unplugged
        try FileManager.default.removeItem(at: drive)
        await importer.open([card])
        await importer.startImport()
        #expect(try FileManager.default.contentsOfDirectory(atPath: card.path(percentEncoded: false)).count == 1, "nothing is removed without its second copy")
        #expect((importer.problem ?? importer.result ?? library.failure) != nil, "it is told")
    }

    @Test func filesThatAreHereNeedNoFetching() async throws {
        let folder = try TestMedia.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try TestMedia.photo(0, in: folder)
        #expect(await ProviderFiles.away(in: [folder, file]).isEmpty)
        try await ProviderFiles.fetch(file)
        await #expect(throws: (any Error).self) { try await ProviderFiles.fetch(folder.appending(path: "gone.jpg")) }
    }

    @Test func aThumbnailNobodyWaitsForIsNotMade() async throws {
        let (library, home) = try await TestMedia.library()
        let card = try TestMedia.folder("Card")
        defer { [home, card].forEach { try? FileManager.default.removeItem(at: $0) } }
        try TestMedia.photo(0, in: card)
        let engine = try await library.opened()
        let review = try await engine.reviewImport([card.path(percentEncoded: false)])
        engine.pauseThumbnails(true)
        let cell = Task { try await engine.candidateThumbnail(review, 0, longEdge: 100) }
        try await Task.sleep(for: .milliseconds(100))
        cell.cancel()
        engine.pauseThumbnails(false)
        await #expect(throws: CancellationError.self) { try await cell.value }
        #expect(try await engine.candidateThumbnail(review, 0, longEdge: 100).width > 0, "the next one is made")
    }

    @Test func droppedFilesArriveWhole() async throws {
        let from = try TestMedia.folder(), to = try TestMedia.folder()
        defer { [from, to].forEach { try? FileManager.default.removeItem(at: $0) } }
        let files = try [TestMedia.photo(0, in: from), TestMedia.photo(1, in: from, type: .heic)]
        let text = NSItemProvider(object: "not a photo" as NSString)
        var done = 0
        let problems = try await DroppedFiles.copy(files.compactMap { NSItemProvider(contentsOf: $0) } + [text], into: to) { done = $0 }
        #expect(problems.count == 1 && done == 3)
        for (index, file) in files.enumerated() {
            let folder = to.appending(path: String(index))
            let name = try #require(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).first)
            #expect(try Data(contentsOf: folder.appending(path: name)) == Data(contentsOf: file))
        }
    }

    @Test func aWatermarkMovesWhereItIsDraggedAndStaysOnThePhoto() {
        let picture = CGSize(width: 1500, height: 1000)
        let box = CGRect(x: 0.7, y: 0.9, width: 0.2667, height: 0.05)
        func moved(_ x: Double, _ y: Double) -> Watermark {
            var mark = Watermark(values: ["text": "Mine", "anchor": "bottomRight", "inset": 0.05])
            mark.move(box, by: CGSize(width: x, height: y), picture: picture)
            return mark
        }
        let still = moved(0, 0)
        #expect(still[text: "anchor", default: ""] == "bottomRight" && still.values["insetX"] == 0.05, "a touch changes nothing")
        let up = moved(0, -0.1)
        #expect(up[text: "anchor", default: ""] == "bottomRight" && abs(up[number: "insetY", default: 0] - 0.15) < 1e-9)
        let corner = moved(-0.68, -0.88)
        #expect(corner[text: "anchor", default: ""] == "topLeft")
        #expect(abs(corner[number: "insetX", default: 0] - 0.03) < 1e-9 && abs(corner[number: "insetY", default: 0] - 0.02) < 1e-9, "in parts of the short side")
        #expect(moved(-0.33, -0.42)[text: "anchor", default: ""] == "center")
        #expect(moved(1, 1)[number: "insetX", default: 1] == 0)
    }

    @Test func anExportCanBeRepeatedAndAPhotoCopied() async throws {
        let library = LibraryModel(folder: nil)
        _ = try await library.opened()
        try await TestMedia.wait { !library.photos.isEmpty }
        let folder = try TestMedia.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let exporter = ExportModel(library: library)
        exporter.destination = .folder
        exporter.folder = SavedFolder(folder)
        func files() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).count) ?? 0 }
        exporter.start([library.photos[0].id], [.init(settings: .init(values: ["format": "jpeg", "longEdge": 200]))], bytes: 0)
        try await TestMedia.wait { exporter.report != nil }
        #expect(files() == 1)
        let later = ExportModel(library: library)
        later.exportAgain([library.photos[1].id, library.photos[2].id])
        try await TestMedia.wait { later.report != nil }
        #expect(files() == 3 && library.failure == nil)

        exporter.copy(library.photos[0].id)
        try await TestMedia.wait { exporter.note != nil || library.failure != nil }
        let copied = try #require(UIPasteboard.general.data(forPasteboardType: UTType.png.identifier).flatMap(UIImage.init(data:)))
        #expect(copied.size.width * copied.scale > 300)
    }

    @Test func anEditedFileComesBackOnTopOfItsPhoto() async throws {
        let (library, home) = try await TestMedia.library()
        let folder = try TestMedia.folder()
        defer { [home, folder].forEach { try? FileManager.default.removeItem(at: $0) } }
        let engine = try await library.opened()
        let file = try TestMedia.photo(0, in: folder)
        let original = try #require(try await engine.importPhotos(["paths": JSON([file.path(percentEncoded: false)]), "mode": "copy"]).imported.first)
        let edited = try TestMedia.photo(5, in: folder)
        try await library.takeBack(edited, onto: original)
        try await TestMedia.wait { library.photos.count == 2 }
        await #expect(throws: (any Error).self, "the same file again") { try await library.takeBack(edited, onto: original) }
        #expect(library.photos.contains { $0.id == original })
    }

    @Test func aRefusedCameraSaysWhereToAllowIt() async throws {
        final class Refused: CameraFinder {
            let access = CameraAccess.denied
            func ask() async {}
            func start(_ found: @escaping (any Camera) -> Void, _ lost: @escaping (any Camera) -> Void) {}

            nonisolated deinit {}
        }
        let library = LibraryModel(folder: nil)
        let importer = ImportModel(library: library, cameras: ConnectedCameras(finder: Refused()))
        importer.cameras.look()
        let view = ImportSourcesView { _ in }.environment(importer)
        Attachment.record(try #require(try await TestMedia.shot(view).pngData()), named: "camera-denied.png")
        #expect(UIApplication.shared.canOpenURL(try #require(URL(string: UIApplication.openSettingsURLString))))
    }
}
