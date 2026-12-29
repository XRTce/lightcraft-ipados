import CoreGraphics
import Foundation
import ImageIO
import LightCraftBridge
import Testing
@testable import LightCraftPad

/// Info, backup, people, servers and video, below their views.
struct DataTests {
    @Test func mixedMetadataIsOnlyWrittenWhenSomethingIsTyped() {
        var draft = InfoDraft(InfoField(id: "title", value: "Lake", mixed: true))
        #expect(draft.text.isEmpty && draft.change == nil)
        draft.text = " Hut "
        #expect(draft.change == "Hut")
        var same = InfoDraft(InfoField(id: "title", value: "Lake", mixed: false))
        #expect(same.change == nil)
        same.text = ""
        #expect(same.change == "", "clearing is a change")
    }

    @Test func keywordsAreReadAsTyped() {
        #expect(Keywords.typed("Lake, Travel > Alps ,, ") == ["Lake", "Travel|Alps"])
        #expect(Keywords.shown("Travel|Alps") == "Travel › Alps")
    }

    @Test func captureTimesKeepTheCamerasClock() throws {
        let time = "2026-07-01T23:30:05"
        #expect(CaptureTime.text(try #require(CaptureTime.date(time))) == time)
    }

    @Test func trimHandlesNeverCross() {
        var trim = VideoTrim(duration: 10)
        #expect(trim.isWhole)
        trim.moveEnd(to: 4)
        trim.moveStart(to: 9)
        #expect(trim.start < trim.end && trim.end == 4 && !trim.isWhole)
        trim.moveEnd(to: 99)
        #expect(trim.end == 10)
        #expect(VideoTrim.text(62.5) == "1:02.5")
    }

    @Test func serverAddressesAreCompletedOrRefused() {
        #expect(SavedServer.address(from: " photos.local:2283/ ") == "http://photos.local:2283")
        #expect(SavedServer.address(from: "https://photos.example.com") == "https://photos.example.com")
        for bad in ["", "ftp://a", "https://a/?key=1", "https://me:secret@a"] { #expect(SavedServer.address(from: bad) == nil, "\(bad)") }
    }

    @Test func backgroundWorkRestsWhenTheIPadIsHotOrEmpty() {
        #expect(DeviceLimit.pace(.normal, hot: false, saving: false, battery: 0.8, charging: false) == .normal)
        #expect(DeviceLimit.pace(.normal, hot: true, saving: false, battery: 1, charging: true) == .pause)
        #expect(DeviceLimit.pace(.normal, hot: false, saving: false, battery: 0.1, charging: false) == .pause)
        #expect(DeviceLimit.pace(.normal, hot: false, saving: false, battery: 0.1, charging: true) == .normal)
        #expect(DeviceLimit.pace(.pause, hot: false, saving: true, battery: 1, charging: true) == .pause)
    }

    /// The answers of the commands as this engine gives them.
    @Test func theEnginesAnswersAreUnderstood() async throws {
        let engine = try await Engine.open(nil)
        let models: FaceModels = try await engine.ask(.faceModels)
        #expect(models.models.contains(where: \.isDetector) && models.models.contains { !$0.isDetector })
        let unnamed: PeopleModel.Unnamed = try await engine.ask(.unnamedFaces)
        #expect(unnamed.faces.count <= unnamed.total)
        let ids = try await engine.grid().map(\.id)
        let source = try await engine.maskSource(ids[0], longEdge: 512)
        #expect(max(source.width, source.height) == 512)
        #expect(try await engine.videoFile(ids[0]) == nil)
    }

    @Test func aBackupBringsPhotosAndEditsBack() async throws {
        let home = URL.temporaryDirectory.appending(path: "Backup \(UUID().uuidString)", directoryHint: .isDirectory)
        let drive = home.appending(path: "Drive", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = LibraryModel(folder: home.appending(path: "Library"))
        library.start()
        try await wait { library.engine != nil }
        let engine = try #require(library.engine)
        let shot = home.appending(path: "a.png")
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let picture = try #require(context.makeImage())
        let file = try #require(CGImageDestinationCreateWithURL(shot as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(file, picture, nil)
        #expect(CGImageDestinationFinalize(file))
        #expect(try await engine.importPhotos(["paths": JSON([shot.path(percentEncoded: false)]), "mode": "copy"]).imported.count == 1)

        let backup = BackupModel(library: library)
        await backup.backUp(to: drive)
        #expect(library.failure == nil && !backup.isRunning)
        let id = try #require(try await engine.grid().first?.id)
        try await engine.run(Call("photo.delete", ["ids": JSON([id])]))
        await backup.look(in: drive)
        await backup.restore(try #require(backup.found))
        #expect(library.failure == nil)
        #expect(try await engine.grid().count == 1)
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition())
    }
}
