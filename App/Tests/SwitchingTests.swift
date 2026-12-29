import Foundation
import LightCraftBridge
import Testing
import UIKit
@testable import LightCraftPad

/// Going from photo to photo in the editor.
@Suite(.serialized) @MainActor
struct SwitchingTests {
    private let pixels = CGSize(width: 900, height: 700)

    private func opened(_ library: LibraryModel) async throws -> EditorModel {
        library.start()
        try await wait { library.photos.count > 4 }
        let editor = EditorModel(library: library)
        editor.loupeChanged(pixels: pixels, visible: nil)
        return editor
    }

    private func key(_ photo: UInt64) -> RenderedPictures.Key { .init(photo: photo, pixels: pixels, hdr: false) }

    @Test func goingBackShowsTheSettledPictureAtOnce() async throws {
        let library = LibraryModel(folder: nil), editor = try await opened(library)
        let (first, second) = (library.photos[2].id, library.photos[3].id)
        editor.show(first)
        try await wait { editor.map != nil }
        editor.show(second)
        try await wait { editor.map != nil }
        // (the library may still have been opening: what counts is the picture of the photo as it is now)
        var settled: LoupePicture?
        try await wait {
            settled = library.rendered.picture(key(first), version: library.version(of: first))?.picture
            return settled != nil
        }
        editor.show(first)
        #expect(editor.picture === settled && editor.map != nil, "without waiting, and the very same picture")
    }

    @Test func thePhotosAroundAreReady() async throws {
        let library = LibraryModel(folder: nil), editor = try await opened(library)
        editor.show(library.photos[2].id)
        let around = [1, 3].map { library.photos[$0].id }
        try await wait { around.allSatisfy { library.rendered.picture(key($0), version: library.version(of: $0)) != nil } }
        let ready = try #require(library.rendered.picture(key(around[1]), version: library.version(of: around[1])))
        // What was made ahead is what the editor would have made.
        let engine = try #require(library.engine)
        let settled = try await engine.frame(.settled(key(around[1])), hdr: false).picture
        #expect(try pixels(of: ready.picture) == pixels(of: settled))
        editor.step(1)
        #expect(editor.picture === ready.picture)
    }

    @Test func anEditMakesTheKeptPictureWorthless() async throws {
        let library = LibraryModel(folder: nil), editor = try await opened(library)
        let photo = library.photos[2].id
        editor.show(photo)
        try await wait { editor.map != nil && library.develop?.photo == photo }
        let before = editor.picture, version = library.version(of: photo)
        try await library.engine?.setControl("light.exposure", to: 1)
        try await wait { library.version(of: photo) > version }
        #expect(library.rendered.picture(key(photo), version: library.version(of: photo)) == nil)
        editor.invalidate()
        try await wait { editor.picture !== before }
    }

    @Test func aMemoryWarningEmptiesIt() async throws {
        let library = LibraryModel(folder: nil), editor = try await opened(library)
        editor.show(library.photos[2].id)
        try await wait { library.rendered.count > 0 }
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: UIApplication.shared)
        #expect(library.rendered.count == 0)
    }

    @Test func theOldestGoesFirst() async throws {
        let engine = try await Engine.open(), photos = try await engine.grid().prefix(3).map(\.id)
        var made: [RenderedPictures.Kept] = []
        for photo in photos {
            let frame = try await engine.frame(.settled(key(photo)), hdr: false)
            made.append(.init(picture: frame.picture, histogram: frame.histogram, map: try await engine.photoMap(photo, cropped: true), key: frame.key))
        }
        let kept = RenderedPictures(limit: made.map { Int($0.picture.size.width * $0.picture.size.height) * 4 }.reduce(0, +) - 1)
        for (photo, picture) in zip(photos, made).prefix(2) { kept.keep(picture, as: key(photo), version: 0) }
        _ = kept.picture(key(photos[0]), version: 0)
        kept.keep(made[2], as: key(photos[2]), version: 0)
        #expect(photos.map { kept.picture(key($0), version: 0) != nil } == [true, false, true], "the one not looked at")
        #expect(kept.picture(key(photos[0]), version: 1) == nil)
    }

    @Test func nothingIsPreparedWhenItIsHotOrTheBatteryIsLow() {
        #expect(Ahead.plan(2, saving: false, heat: .nominal) == (2, 1))
        #expect(Ahead.plan(2, saving: false, heat: .fair) == (1, 0))
        #expect(Ahead.plan(2, saving: true, heat: .nominal) == (0, 0))
        #expect(Ahead.plan(2, saving: false, heat: .serious) == (0, 0))
        #expect(Ahead.plan(0, saving: false, heat: .nominal) == (0, 0))
    }

    /// How long switching takes with the raw files in the folder `TEST_RUNNER_RAWS`; written to `times.txt` beside them.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RAWS"] != nil))
    func measure() async throws {
        let folder = try #require(ProcessInfo.processInfo.environment["RAWS"])
        let files = try FileManager.default.contentsOfDirectory(atPath: folder).filter { $0.hasSuffix(".dng") }.sorted().map { "\(folder)/\($0)" }
        var lines: [String] = []
        for isKept in [false, true] {
            let library = LibraryModel(folder: URL.temporaryDirectory.appending(path: UUID().uuidString))
            library.start()
            try await wait { library.engine != nil }
            await library.run(Call("library.import", ["paths": JSON(files), "mode": "add"])).value
            try await wait { library.photos.count == files.count }
            let editor = EditorModel(library: library), ids = library.photos.map(\.id)
            library.ahead.editing = isKept ? 2 : 0
            func time(_ name: String, _ photo: UInt64) async throws {
                if !isKept { library.rendered.empty() }
                editor.show(photo)
                try await wait { editor.map != nil }
                lines.append("\(isKept ? "after" : "before") \(name): \(try #require(editor.switching))")
            }
            editor.loupeChanged(pixels: CGSize(width: 1920, height: 1600), visible: nil)
            try await time("first visit", ids[0])
            try await Task.sleep(for: .seconds(12))
            try await time("neighbour after a rest", ids[1])
            try await time("back", ids[0])
            try await time("and forth", ids[1])
            try await time("far away", ids[5])
        }
        try lines.joined(separator: "\n").write(toFile: "\(folder)/times.txt", atomically: true, encoding: .utf8)
    }

    private func pixels(of picture: LoupePicture) throws -> Data { try #require(picture.image?.dataProvider?.data as Data?) }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<3000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition())
    }
}
