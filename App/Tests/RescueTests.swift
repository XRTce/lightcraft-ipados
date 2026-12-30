import Foundation
import LightCraftBridge
import Testing
import UIKit
@testable import LightCraftPad

/// A library that does not open, and the way back from there.
struct RescueTests {
    @Test func aBackupTakesThePlaceOfALibraryThatDoesNotOpen() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let folder = dir.appending(path: "app/Library"), drive = dir.appending(path: "drive")
        for new in [folder, drive] { try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true) }
        do {
            let engine = try await Engine.open(folder)
            _ = try await engine.backUp(to: drive)
        }
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) where name.hasPrefix("catalog.") {
            try Data("{ damaged".utf8).write(to: folder.appending(path: name))
        }

        let library = LibraryModel(folder: folder)
        library.start()
        while library.openFailure == nil, library.engine == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(library.openFailure != nil && library.engine == nil)
        #expect(library.failure == nil, "one message, not two")

        let backup = BackupModel(library: library)
        await backup.look(in: drive)
        let found = try #require(backup.found)
        await backup.restore(found)
        #expect(backup.outcome != nil && library.failure == nil)
        library.start()
        while library.openFailure == nil, library.engine == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(library.openFailure == nil)
    }
}

/// Originals on a drive that is gone.
struct OfflineTests {
    @Test func aLostDriveIsNoticedAndTheExportSaysWhatItMisses() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let drive = dir.appending(path: "Drive", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 60, height: 40)).image { UIColor.red.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 60, height: 40)) }
        let file = drive.appending(path: "a.png")
        try #require(picture.pngData()).write(to: file)

        let library = LibraryModel(folder: dir.appending(path: "app/Library"))
        library.start()
        while library.openFailure == nil, library.engine == nil { try await Task.sleep(for: .milliseconds(20)) }
        let engine = try #require(library.engine)
        let id = try #require(try await engine.importPhotos(["paths": JSON([file.path(percentEncoded: false)]), "mode": "add"]).imported.first)
        try await engine.run(Call("library.smartPreviews", ["ids": JSON([id])]))

        let storage = StorageModel(library: library)
        await storage.refresh()
        #expect(!storage.isOffline(id) && storage.missingForExport([id]) == nil)
        try FileManager.default.removeItem(at: drive)
        await storage.refresh()
        #expect(storage.isOffline(id) && storage.standIns == [id], "it can still be edited")
        let text = try #require(storage.missingForExport([id]))
        #expect(text.contains("1 photo") && !text.contains("photos") && !text.contains("inflect"), "\(text)")
        #expect(counted("^[\(2) photo](inflect: true)") == "2 photos")
        #expect(library.failure == nil)
    }
}

@Test func theEnginesReasonIsShownWithoutTheCommand() {
    #expect(readable("invalid parameters for `keyword.create`: invalid: keyword names can't end in “*”: “Zebra*”") == "Keyword names can't end in “*”: “Zebra*”")
    #expect(readable("command `edit.undo` is not available right now: nothing to undo") == "Nothing to undo")
    #expect(readable("unknown command `x`") == "Unknown command `x`")
}

/// The engine names bytes only while a download runs. One that failed must still tell why.
@Test func aFailedModelDownloadSaysWhy() throws {
    let answer = Data(#"{"running":false,"downloads":[{"id":"m","state":"failed","error":"no connection"}]}"#.utf8)
    #expect(try JSONDecoder().decode(PeopleModel.Downloads.self, from: answer).downloads.first?.error == "no connection")
}

struct ParityTests {
    /// (one that has a recipe is in `DataPictures`)
    @Test func aPhotoOfAnotherCameraHasNoRecipe() async throws {
        let engine = try await Engine.open()
        #expect(try await !engine.ask(.filmRecipe(of: try #require(engine.grid().first).id), as: FilmRecipe.self).present)
    }

    @Test func aFileThatIsNoFaceModelIsRefusedWithAReason() async throws {
        let library = LibraryModel()
        library.start()
        while library.openFailure == nil, library.engine == nil { try await Task.sleep(for: .milliseconds(20)) }
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).onnx")
        try Data("no model".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let (copy, found) = try #require(await PeopleModel(library: library).inspect(file))
        defer { PeopleModel.discard(copy) }
        #expect(found.model == nil && found.reason?.isEmpty == false)
        #expect(library.failure == nil)
    }

    @Test func lensProfilesAreLookedUpForPagesOfTheLibrary() async throws {
        nonisolated struct Page: Decodable, Sendable { nonisolated struct Row: Decodable, Sendable { let id: UInt64 }; let total: Int; let photos: [Row] }
        nonisolated struct Answer: Decodable, Sendable { let checked: Int }
        let engine = try await Engine.open()
        let page = try await engine.ask(.everyPhoto(from: 20, 20), as: Page.self)
        #expect(page.total > 20 && !page.photos.isEmpty)
        _ = try await engine.ask(.lookUpLenses(of: page.photos.map(\.id)), as: Answer.self)
    }
}

@Test func backFromAPhotoLeadsToThePageItWasOpenedFrom() {
    let router = Router()
    router.show(.brackets)
    router.edit(7)
    #expect(router.path == [7] && router.place == .brackets)
    router.path = []
    #expect(router.place == .brackets)
    router.edit(7)
    router.place = .map
    #expect(router.path.isEmpty, "another page closes the editor")
    router.edit(8)
    router.show(.photos)
    #expect(router.path.isEmpty && router.place == .photos)
}
