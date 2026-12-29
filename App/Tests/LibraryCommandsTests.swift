import Foundation
import LightCraftBridge
import Testing
import UIKit
@testable import LightCraftPad

/// Culling and organising through the same models the screens use.
struct LibraryCommandsTests {
    private func demo() async throws -> LibraryModel {
        let library = LibraryModel(folder: nil)
        library.start()
        try await wait { library.history.redo == nil && library.photos.count > 3 && !library.albums.isEmpty }
        return library
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<1500 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition())
    }

    private func selection(_ library: LibraryModel) async -> LibraryState.Selection? {
        let state: LibraryState? = await library.ask(.libraryState)
        return state?.selection
    }

    /// SwiftUI makes a model each time the view around it is drawn. When making one selected a photo, the app froze.
    @Test func makingACullingModelChangesNothing() async throws {
        let library = try await demo()
        let (first, second) = (library.photos[0].id, library.photos[1].id)
        await library.run(.select([second])).value
        let before = await selection(library)
        let cull = CullModel(library: library, photos: [first])
        #expect(await selection(library) == before)
        cull.start()
        try await wait { library.state.selection.active == first }
    }

    /// The point of loading ahead: going on needs no render.
    @Test func theNextPhotoIsReadyBeforeItIsAskedFor() async throws {
        let library = try await demo()
        let cull = CullModel(library: library, photos: [library.photos[0].id])
        cull.start()
        cull.pixels = CGSize(width: 400, height: 300)
        let next = library.photos[1].id
        try await wait { cull.pictures[next] != nil }
        cull.step(1)
        #expect(cull.current == next && cull.pictures[cull.current] != nil)
    }

    @Test func aPickGoesOnToTheNextPhoto() async throws {
        let library = try await demo()
        let cull = CullModel(library: library, photos: [library.photos[0].id])
        cull.start()
        try await wait { library.state.selection.active == library.photos[0].id }
        await library.run(.flag("pick", advance: true)).value
        try await wait { library.state.selection.active == library.photos[1].id }
        cull.follow()
        #expect(cull.current == library.photos[1].id)
    }

    @Test func aFilterPutAsideComesBackAsItWas() async throws {
        let library = try await demo()
        let all = library.photos.count
        await library.run(.filter(["rating": 4])).value
        try await wait { library.photos.count < all }
        let filtered = library.photos.map(\.id)
        library.toggleFilter()
        try await wait { library.filterIsAside && library.photos.count == all }
        library.toggleFilter()
        try await wait { !library.filterIsAside && library.photos.map(\.id) == filtered }
        library.toggleFilter()
        try await wait { library.filterIsAside }
        await library.run(.clearFilter).value
        #expect(!library.filterIsAside, "a new filter replaces the one put aside")
    }

    /// Every field of the rule editor starts with a rule the engine takes, or with an empty value the person has to fill in.
    @Test func everyRuleFieldStartsWithSomethingTheEngineUnderstands() async throws {
        let library = try await demo()
        let engine = try #require(library.engine)
        let fields: [RuleField] = try await engine.ask(.ruleFields)
        #expect(fields.count > 40)
        for field in fields {
            for op in field.ops {
                let value = field.startValue(for: op.op)
                if value == .null, op.op != "isEmpty", op.op != "isNotEmpty" { continue }
                if value == "" { continue }
                let rules = RuleSet(rules: [.init(field: field.field, op: op.op, value: value)])
                await #expect(throws: Never.self, "\(field.field) \(op.op)") { try await engine.run(.filter(["ruleSet": rules.json])) }
            }
        }
    }

    @Test func deletingAlbumsPhotosAndMarksCanBeTakenBack() async throws {
        let library = try await demo()
        let album = try #require(library.albums.flattened.first { $0.isOrdinary })
        let (photo, all) = (library.photos[0].id, library.photos.count)
        for call in [Call.deleteAlbum(album.id), .delete([photo]), .resetSettings([photo]), .setLabelNames(["blue": "Print"])] {
            await library.run(call).value
        }
        try await wait { library.photos.count == all - 1 && library.albums.find(album.id) == nil }
        try await wait { PhotoActions.title(ofLabel: "blue") == "Print" }
        for _ in 0..<4 { await library.run(.undo).value }
        try await wait { library.photos.count == all && library.albums.find(album.id)?.count == album.count }
        try await wait { PhotoActions.title(ofLabel: "blue") == PhotoActions.colorName(ofLabel: "blue") }
        #expect(library.failure == nil)
    }

    @Test func theTargetAlbumTakesPhotosAndGivesThemBack() async throws {
        let library = try await demo()
        let album = try #require(library.albums.flattened.first { $0.isOrdinary })
        library.setTarget(album.id)
        try await wait { library.quickTarget == album.id }
        let outside = try #require(library.photos.map(\.id).last)
        await library.run(.remove([outside], fromAlbum: album.id)).value
        try await wait { library.albums.find(album.id) != nil }
        let before = try #require(library.albums.find(album.id)?.count)
        library.toggleTarget([outside])
        try await wait { library.notice != nil }
        library.toggleTarget([outside])
        for _ in 0..<2 { await library.run(.libraryState).value }
        try await wait { library.albums.find(album.id)?.count == before }
    }

    @Test func quickAdjustStartsFromEachPhotosOwnValue() async throws {
        let library = try await demo()
        let engine = try #require(library.engine)
        let ids = library.photos.prefix(2).map(\.id)
        func contrast(_ id: UInt64) async throws -> Double? {
            let photo: JSON = try await engine.ask(Call("photo.inspect", ["id": JSON(id)]))
            return photo["develop"]["light"]["contrast"].double
        }
        try await engine.run(.quickAdjust("light.contrast", by: 30, [ids[0]]))
        let before = (try await contrast(ids[0]), try await contrast(ids[1]))
        try await engine.run(.quickAdjust("light.contrast", by: 5, Array(ids)))
        #expect(try await contrast(ids[0]) == (before.0 ?? 0) + 5)
        #expect(try await contrast(ids[1]) == (before.1 ?? 0) + 5)
        try await engine.run(.undo)
        #expect(try await contrast(ids[1]) == before.1)
        for control in QuickAdjustView.controls { try await engine.run(.quickAdjust(control.id, by: control.small, Array(ids))) }
    }

    @Test func theTimelineGoesFromYearsToDays() async throws {
        let library = try await demo()
        nonisolated struct Histogram: Decodable, Sendable { let counts: [String: Int]; let undated: Int }
        var date: String?
        for _ in 0..<3 {
            let bars: Histogram? = await library.ask(.dateHistogram(by: DateTimeline.step(below: date)))
            let (next, count) = try #require(bars?.counts.max { $0.value < $1.value })
            await library.run(.filter(["date": JSON(next)])).value
            try await wait { library.photos.count == count && library.state.filter["date"].string == next }
            #expect(DateTimeline.title(next) != "" && next.count > (date?.count ?? 0))
            date = next
        }
        #expect(DateTimeline.parents(of: date).count == 2)
    }

    @Test func newFoldersAreListedInTheirParent() {
        let folders = [LibraryFolder(name: "a", path: "/a", count: 1, children: [LibraryFolder(name: "b", path: "/a/b", count: 1, children: [], own: 1, selectable: true)], own: 1, selectable: true)]
        let places = FolderChooser.places(folders, made: [.init(path: "/a/new", depth: 0)])
        #expect(places.map(\.path) == [FolderChooser.home, "/a", "/a/new", "/a/b"])
        #expect(places[2].depth == places[3].depth)
    }
}

/// What changes files on disk, on a real library of generated photos.
struct LibraryFilesTests {
    private let root = URL.temporaryDirectory.appending(path: "Files \(UUID().uuidString)", directoryHint: .isDirectory)

    private func photo(_ name: String, _ color: UIColor, in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 80)).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        }
        let file = folder.appending(path: name)
        try #require(picture.jpegData(compressionQuality: 0.9)).write(to: file)
        return file
    }

    private func open(_ files: [URL]) async throws -> LibraryModel {
        let library = LibraryModel(folder: root.appending(path: "Library", directoryHint: .isDirectory))
        library.start()
        try await wait { library.engine != nil }
        if !files.isEmpty {
            _ = try await library.engine?.importPhotos(["paths": JSON(files.map { $0.path(percentEncoded: false) }), "mode": "add"])
            try await wait { library.photos.count == files.count && !library.folders.isEmpty }
        }
        return library
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<1500 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition())
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    @Test func renamingMovingAndDuplicatingChangeTheFilesAndCanBeTakenBack() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "Shoot", directoryHint: .isDirectory)
        let (a, b) = (try photo("a.jpg", .red, in: folder), try photo("b.jpg", .blue, in: folder))
        let library = try await open([a, b])
        let engine = try #require(library.engine)
        let ids = library.photos.map(\.id)

        try await engine.run(.rename(ids, template: "Trip-{seq:3}", start: 7))
        #expect(!exists(a) && exists(folder.appending(path: "Trip-007.jpg")) && exists(folder.appending(path: "Trip-008.jpg")))
        try await engine.run(.undo)
        #expect(exists(a) && exists(b))

        let path = folder.path(percentEncoded: false).trimmingSuffix("/")
        let made: JSON = try await engine.ask(.createFolder("Best", in: path))
        let best = try #require(made["path"].string)
        try await engine.run(.moveFiles([ids[0]], to: best))
        #expect(try FileManager.default.contentsOfDirectory(atPath: best).count == 1)
        try await engine.run(.undo)
        #expect(try FileManager.default.contentsOfDirectory(atPath: best).isEmpty && exists(a) && exists(b))

        try await engine.run(.duplicateFiles([ids[0]]))
        try await wait { library.photos.count == 3 }
        await library.run(.labelFolder(path, "green")).value
        try await wait { library.folders.shortened.first?.label == "green" }
    }

    @Test func aFolderTakenOutKeepsItsFilesAndComesBackWithUndo() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "Shoot", directoryHint: .isDirectory)
        let (a, b) = (try photo("a.jpg", .red, in: folder), try photo("b.jpg", .blue, in: folder))
        let library = try await open([a, b])
        await library.run(.removeFolder(folder.path(percentEncoded: false).trimmingSuffix("/"))).value
        try await wait { library.photos.isEmpty }
        #expect(exists(a) && exists(b))
        await library.run(.undo).value
        try await wait { library.photos.count == 2 && !library.folders.isEmpty }
        #expect(library.failure == nil)
    }

    @Test func savingAFoldersMetadataWritesAFilePerPhoto() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "Shoot", directoryHint: .isDirectory)
        let library = try await open([try photo("a.jpg", .red, in: folder), try photo("b.jpg", .blue, in: folder)])
        await library.run(.rate(4, library.photos.map(\.id))).value
        let work = FileWork()
        work.folderMetadata(folder.path(percentEncoded: false).trimmingSuffix("/"), save: true, in: library)
        #expect(work.isRunning)
        try await wait { !work.isRunning }
        #expect(library.failure == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).count { $0.hasSuffix(".xmp") } == 2)
    }

    @Test func aFoundOriginalThatIsOutOfReachLaterIsCopied() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let file = try photo("lost.jpg", .red, in: root.appending(path: "Elsewhere"))
        let copies = root.appending(path: "Found", directoryHint: .isDirectory)
        let first = try FoundOriginal.place(file, open: [], copiesIn: copies)
        let second = try FoundOriginal.place(file, open: [], copiesIn: copies)
        #expect(first != second && exists(file) && exists(URL(filePath: first)) && exists(URL(filePath: second)))
        let elsewhere = file.deletingLastPathComponent().resolvingSymlinksInPath().path(percentEncoded: false)
        #expect(try FoundOriginal.place(file, open: [elsewhere], copiesIn: copies) == file.path(percentEncoded: false))
    }

    @Test func photosPutIntoTheWatchedFolderJoinTheLibraryOnce() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appending(path: "Inbox", directoryHint: .isDirectory)
        let library = try await open([])
        await NewPhotosFolder.setWatching(true, in: library, folder: inbox)
        #expect(exists(inbox))
        let file = try photo("new.jpg", .green, in: inbox)
        await NewPhotosFolder.look(for: library)
        #expect(library.photos.isEmpty, "a file may still be arriving")
        await NewPhotosFolder.look(for: library)
        try await wait { library.photos.count == 1 && library.tasks.isEmpty }
        for _ in 0..<3 { await NewPhotosFolder.look(for: library) }
        #expect(library.photos.count == 1 && exists(file) && library.failure == nil)
    }
}
