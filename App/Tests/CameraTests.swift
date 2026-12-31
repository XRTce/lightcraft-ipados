import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import LightCraftPad

/// From plugging a card or camera in to its photos in the library, with a camera made of code.
@MainActor
struct CameraTests {
    /// Files are listed and sent when the test says so.
    private final class FakeCamera: Camera {
        let name: String
        var isCard = false
        var problem: String?
        /// By name.
        var contents: [String: Data] = [:]
        /// The files can be read where they are, in this folder.
        var folder: URL?
        var onDownload: ((CameraFile) throws -> Void)?
        /// The file of this number never arrives.
        var stallsAt: Int?
        private(set) var isStalled = false
        /// As long as it is set, thumbnails wait for ``release()``.
        var holdsThumbnails = false
        private(set) var asked: [Int] = []
        private(set) var isOpen = false
        private var added: (([CameraFile]) -> Void)?
        private var whole: CheckedContinuation<Void, Never>?
        private var held: [CheckedContinuation<Void, Never>] = []
        private var count = 0

        init(_ name: String = "Test Camera") { self.name = name }

        func open(_ added: @escaping ([CameraFile]) -> Void) async throws {
            if let problem { throw Problem(problem) }
            (isOpen, self.added, count) = (true, added, 0)
            await withCheckedContinuation { whole = $0 }
        }

        /// One file more, as a camera announces it.
        func list(_ name: String, _ data: Data, taken: Date = .now) {
            contents[name] = data
            added?([CameraFile(id: count, name: name, folder: "100TEST", bytes: UInt64(data.count), taken: taken)])
            count += 1
        }

        func endOfList() {
            whole?.resume()
            whole = nil
        }

        func release() {
            holdsThumbnails = false
            held.forEach { $0.resume() }
            held = []
        }

        func thumbnail(_ file: CameraFile) async -> CGImage? {
            asked.append(file.id)
            if holdsThumbnails { await withCheckedContinuation { held.append($0) } }
            return contents[file.name].flatMap(UIImage.init(data:))?.cgImage
        }

        func url(of file: CameraFile) async -> URL? { folder?.appending(path: file.name) }

        func download(_ file: CameraFile, to: URL) async throws {
            if file.id == stallsAt {
                isStalled = true
                try await Task.sleep(for: .seconds(600))
            }
            try contents[file.name]?.write(to: to)
            try onDownload?(file)
        }

        func close() { isOpen = false }

        nonisolated deinit {}
    }

    private final class FakeFinder: CameraFinder {
        var access = CameraAccess.unknown
        var answer = CameraAccess.allowed
        private(set) var questions = 0
        private(set) var found: ((any Camera) -> Void)?
        private(set) var lost: ((any Camera) -> Void)?

        func ask() async { (questions, access) = (questions + 1, answer) }
        func start(_ found: @escaping (any Camera) -> Void, _ lost: @escaping (any Camera) -> Void) { (self.found, self.lost) = (found, lost) }

        nonisolated deinit {}
    }

    private let finder = FakeFinder()
    private let camera = FakeCamera()
    private let home = URL.temporaryDirectory.appending(path: "Camera \(UUID().uuidString)", directoryHint: .isDirectory)

    private static func jpeg(_ number: Int) throws -> Data {
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200)).image { context in
            UIColor(hue: Double(number) / 20, saturation: 1, brightness: 1, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        }
        return try #require(picture.jpegData(compressionQuality: 0.9)) + Data("\(number)".utf8)
    }

    /// With the camera plugged in.
    private func started() async throws -> (importer: ImportModel, library: LibraryModel) {
        let library = LibraryModel(folder: home.appending(path: "Library"))
        library.start()
        let importer = ImportModel(library: library, cameras: ConnectedCameras(finder: finder))
        try await wait { library.engine != nil }
        await importer.cameras.ask()
        finder.found?(camera)
        return (importer, library)
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition())
    }

    /// Connected, with `count` photos listed and all of them read.
    private func offered(_ count: Int) async throws -> (importer: ImportModel, library: LibraryModel) {
        let (importer, library) = try await started()
        importer.open(camera)
        try await wait { camera.isOpen }
        for n in 0..<count { camera.list("IMG_\(n).JPG", try Self.jpeg(n)) }
        camera.endOfList()
        try await wait { !importer.reading }
        return (importer, library)
    }

    @Test func thePersonIsAskedOnceAndNotAtTheStart() async {
        let cameras = ConnectedCameras(finder: finder)
        cameras.look()
        #expect(finder.questions == 0 && finder.found == nil && cameras.access == .unknown)
        finder.answer = .denied
        await cameras.ask()
        await cameras.ask()
        #expect(finder.questions == 1 && cameras.access == .denied && finder.found == nil)
    }

    @Test func whatIsPluggedInIsToldUntilItIsAnsweredOrGone() async {
        let cameras = ConnectedCameras(finder: finder)
        finder.access = .allowed
        cameras.look()
        finder.found?(camera)
        #expect(cameras.news === camera && cameras.all.count == 1)
        cameras.answered()
        #expect(cameras.news == nil && cameras.has(camera))
        finder.lost?(camera)
        finder.found?(camera)
        finder.lost?(camera)
        #expect(cameras.news == nil && cameras.all.isEmpty)
    }

    @Test func photosCanBeChosenWhileTheRestIsListed() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let (importer, _) = try await started()
        importer.open(camera)
        #expect(importer.isChoosing, "the chooser is there before the first file")
        try await wait { camera.isOpen }
        camera.list("P1.JPG", try Self.jpeg(1))
        camera.list("P2.JPG", try Self.jpeg(2))
        try await wait { importer.shots.count == 2 }
        #expect(importer.reading && importer.chosen.count == 2)
        importer.chosen.remove(0)

        camera.list("P1.RW2", Data("raw".utf8))
        camera.list("P3.JPG", try Self.jpeg(3))
        try await wait { importer.shots.count == 3 && importer.shots.contains { $0.isRawAndJPEG } }
        let names = Set(importer.shots.filter { importer.chosen.contains($0.id) }.map(\.name))
        #expect(names == ["P2.JPG", "P3.JPG"], "what was left out stays out when its raw comes")

        importer.choose(importer.shots, false, all: true)
        camera.list("P4.JPG", try Self.jpeg(4))
        camera.endOfList()
        try await wait { !importer.reading }
        #expect(importer.shots.count == 4 && importer.chosen.isEmpty, "none means none")
        importer.close()
        #expect(!camera.isOpen && !importer.isBusy)
    }

    @Test func picturesComeAFewAtATimeAndNotForCellsThatAreGone() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let (importer, _) = try await offered(8)
        camera.holdsThumbnails = true
        let shots = importer.shots
        let cells = shots.map { shot in Task { await importer.thumbnail(of: shot) } }
        try await wait { camera.asked.count >= 3 }
        #expect(camera.asked.count < shots.count)
        cells[7].cancel()
        camera.release()
        for cell in cells.dropLast() { #expect(await cell.value != nil) }
        #expect(await cells[7].value == nil)
        #expect(!camera.asked.contains(7), "it was gone before its turn")
        let asked = camera.asked.count
        #expect(await importer.thumbnail(of: shots[0]) != nil)
        #expect(camera.asked.count == asked, "a picture is fetched once")
    }

    @Test func aCamerasPhotosJoinTheLibraryAndAreKnownAfterwards() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let (importer, library) = try await offered(3)
        importer.chosen.remove(1)
        // (options kept for a card of the same name must not reach the camera)
        importer.choices.removesOriginals = true
        await importer.startImport()
        #expect(importer.result?.hasPrefix("2 ") == true, "\(importer.result ?? "")")
        #expect(library.failure == nil && !camera.isOpen)
        try await wait { library.photos.count == 2 }

        importer.result = nil
        importer.open(camera)
        try await wait { camera.isOpen }
        for n in 0..<3 { camera.list("IMG_\(n).JPG", try Self.jpeg(n)) }
        camera.endOfList()
        try await wait { !importer.reading }
        #expect(importer.shots.map(\.isNew) == [false, true, false] && importer.chosen == [1])
        importer.close()
    }

    @Test func aCardIsReadWhereItIsAndKeepsItsPhotos() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let card = home.appending(path: "Card", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
        for n in 0..<2 { try Self.jpeg(n).write(to: card.appending(path: "IMG_\(n).JPG")) }
        (camera.isCard, camera.folder) = (true, card)
        var downloads = 0
        camera.onDownload = { _ in downloads += 1 }
        let (importer, library) = try await offered(2)
        importer.choices.removesOriginals = true
        await importer.startImport()
        #expect(importer.result?.hasPrefix("2 ") == true && downloads == 0, "\(importer.result ?? "")")
        try await wait { library.photos.count == 2 }
        #expect(try FileManager.default.contentsOfDirectory(atPath: card.path(percentEncoded: false)).count == 2)
    }

    @Test func oneBadFileDoesNotStopTheRest() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let (importer, library) = try await offered(3)
        camera.onDownload = { if $0.id == 0 { throw Problem("unreadable") } }
        await importer.startImport()
        let result = try #require(importer.result)
        #expect(result.hasPrefix("2 ") && result.contains("IMG_0.JPG: unreadable"), "\(result)")
        try await wait { library.photos.count == 2 }
    }

    @Test func aFileThatArrivesInPartIsNotImported() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let (importer, library) = try await offered(2)
        camera.contents["IMG_1.JPG"] = try Self.jpeg(1).dropLast(9)
        await importer.startImport()
        #expect(importer.result?.hasPrefix("1 ") == true && importer.result?.contains("IMG_1.JPG") == true, "\(importer.result ?? "")")
        try await wait { library.photos.count == 1 }
    }

    @Test func unpluggingDuringTheImportKeepsWhatIsThereAndCountsTheRest() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let (importer, library) = try await offered(9)
        camera.onDownload = { [finder, camera] file in
            guard file.id == 5 else { return }
            finder.lost?(camera)
            throw Problem("gone")
        }
        await importer.startImport()
        let result = try #require(importer.result)
        #expect(result.hasPrefix("5 ") && result.contains("4 items are missing"), "\(result)")
        try await wait { library.photos.count == 5 }
        #expect(!importer.isBusy)
    }

    @Test func stoppingDoesNotWaitForTheFileOnItsWay() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let (importer, library) = try await offered(9)
        camera.stallsAt = 5
        let work = Task { await importer.startImport() }
        try await wait { camera.isStalled && library.photos.count == 4 && importer.importTask != nil }
        importer.cancel(importer.importTask)
        try await wait { importer.result != nil }
        await work.value
        let result = try #require(importer.result)
        #expect(result.hasPrefix("4 ") && !result.contains("IMG_"), "\(result)")
        #expect(!importer.isBusy && library.failure == nil)
    }

    @Test func unpluggingWhileChoosingSaysSoAndConnectingAgainGoesOn() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let (importer, _) = try await offered(2)
        finder.lost?(camera)
        #expect(importer.cameraProblem?.contains("Test Camera") == true && importer.shots.isEmpty && importer.isChoosing)
        let again = FakeCamera()
        finder.found?(again)
        #expect(importer.cameraProblem == nil && importer.camera === again)
        try await wait { again.isOpen }
        again.list("IMG_0.JPG", try Self.jpeg(0))
        again.endOfList()
        try await wait { importer.shots.count == 1 && !importer.reading }
        importer.close()
    }

    @Test func aCameraThatDoesNotOpenSaysWhyAndCanBeTriedAgain() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        camera.problem = "It is busy."
        let (importer, _) = try await started()
        importer.open(camera)
        try await wait { importer.cameraProblem != nil }
        #expect(importer.cameraProblem == "It is busy." && !importer.reading)
        camera.problem = nil
        importer.connect()
        try await wait { camera.isOpen }
        #expect(importer.cameraProblem == nil)
        camera.endOfList()
        importer.close()
    }

    @Test func newShotsJoinTheLibraryByThemselvesUntilTheCameraIsGone() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let (importer, library) = try await offered(1)
        importer.albumName = "Studio"
        importer.startFollowing()
        #expect(!importer.isChoosing && importer.following != nil && camera.isOpen)
        camera.list("NEW_1.JPG", try Self.jpeg(11))
        try await wait { importer.following?.summary.imported.count == 1 }
        camera.list("NEW_2.JPG", try Self.jpeg(12))
        camera.list("NEW_3.JPG", try Self.jpeg(13))
        try await wait { importer.following?.summary.imported.count == 3 }
        try await wait { library.photos.count == 3 && library.albums.count == 1 }
        #expect(importer.result == nil, "no message after each shot")
        finder.lost?(camera)
        #expect(importer.following == nil && importer.result?.contains("3 ") == true && !importer.isBusy)
    }
}
