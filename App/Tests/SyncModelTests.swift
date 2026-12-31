import CryptoKit
import Foundation
import LightCraftBridge
import Testing
@testable import LightCraftPad

/// Exports, originals and edits on their way to a server, with real libraries and a server that can fail.
@Suite(.serialized)
struct SyncModelTests {
    /// One iPad: a library, and what goes from it to the server.
    final class Device {
        let library: LibraryModel, home: URL, servers: ServerModel
        var test: SyncModel.Test
        var sync: SyncModel
        init(_ name: String, _ server: StandInImmich) async throws {
            (library, home) = try await TestMedia.library()
            servers = ServerModel(library: library)
            servers.addForTests(server.address)
            test = SyncModel.Test(name: "\(name)-\(UUID().uuidString.prefix(6))", folder: home)
            sync = SyncModel(library: library, servers: servers, test: test)
            sync.outbox.waits = [.milliseconds(200)]
        }

        var engine: Engine { get async throws { try await library.opened() } }
        func add(_ file: URL) async throws -> UInt64 {
            try #require(try await engine.importPhotos(["paths": JSON([file.path(percentEncoded: false)]), "mode": "copy"]).imported.first)
        }
        /// The app was closed and starts again.
        func restart() {
            sync.close()
            // (within one process a closed session's name can't be used again)
            test.start += 1
            sync = SyncModel(library: library, servers: servers, test: test)
            sync.outbox.waits = [.milliseconds(200)]
        }
        func export(_ photos: [UInt64], edge: Int = 200, to target: ImmichTarget) async throws {
            let exporter = ExportModel(library: library, outbox: sync.outbox)
            (exporter.destination, exporter.immich) = (.immich, target)
            exporter.start(photos, [.init(settings: .init(values: ["format": "jpeg", "longEdge": JSON(edge)]))], bytes: 0)
            try await TestMedia.wait { !exporter.isRunning && (exporter.note != nil || exporter.report != nil) }
            #expect(library.failure == nil && exporter.report == nil)
        }
        func arrived() async throws { try await TestMedia.wait { self.sync.outbox.items.isEmpty } }
        /// Turn the sync on, and until every photo is there.
        func turnOn(present: Bool = true) async throws {
            try await sync.turnOn(servers.servers[0], present: present)
            try await settled()
        }
        func settled() async throws { try await TestMedia.wait { self.sync.lastSync != nil && !self.sync.photos.values.contains { [.waiting, .sending].contains($0.state) } } }
        func remove() { try? FileManager.default.removeItem(at: home) }

        nonisolated deinit {}
    }

    private func photos(_ count: Int) throws -> (URL, [URL]) {
        let folder = try TestMedia.folder("Card")
        return (folder, try (0..<count).map { try TestMedia.photo($0, in: folder) })
    }

    @Test func anExportFillsItsAlbumLiesOnItsOriginalAndReplacesTheLastOne() async throws {
        let server = try StandInImmich(), pad = try await Device("a", server), (card, files) = try photos(2)
        defer { server.stop(); pad.remove(); try? FileManager.default.removeItem(at: card) }
        var ids: [UInt64] = []
        for file in files { ids.append(try await pad.add(file)) }
        try await pad.turnOn()
        #expect(server.read { $0.assets.values.filter { $0.name.hasPrefix("IMG") }.count } == 2)
        #expect(server.read { $0.assets.values.filter { $0.name.hasPrefix("IMG") }.allSatisfy { $0.sidecar != nil } })

        let target = ImmichTarget(server: server.address, album: "Alps")
        try await pad.export(ids, to: target)
        try await pad.arrived()
        #expect(server.read { $0.album("Alps")?.assets.count } == 2 && server.read { $0.stacks.count } == 2)
        #expect(server.read { state in state.stacks.values.allSatisfy { state.album("Alps")?.assets.contains($0.primary) == true && $0.assets.count == 2 } }, "the finished picture is on top")
        #expect(pad.sync.outbox.arrived?.target.albumID != nil)

        let first = Set(server.read { $0.album("Alps")?.assets ?? [] })
        try await pad.export([ids[0]], edge: 300, to: target)
        try await pad.arrived()
        #expect(server.read { $0.albums.count } == 1, "the album of that name is used")
        #expect(server.read { state in first.filter { state.assets[$0]?.isTrashed == true }.count } == 1)
        #expect(server.read { state in state.stacks.values.allSatisfy { stack in stack.assets.count == 2 && state.assets[stack.primary]?.isTrashed == false } })
        #expect(server.read { state in state.assets.values.filter { $0.name.hasPrefix("IMG") && $0.isTrashed }.count } == 1, "no original goes")
    }

    @Test func aBrokenConnectionLosesNothingAndSendsNothingTwice() async throws {
        let server = try StandInImmich(), pad = try await Device("b", server), (card, files) = try photos(1)
        defer { server.stop(); pad.remove(); try? FileManager.default.removeItem(at: card) }
        let id = try await pad.add(files[0])
        server.fail("POST /assets ", .hangUp, times: 2)
        server.fail("POST /albums ", .status(502, "Bad Gateway"))
        try await pad.export([id], to: ImmichTarget(server: server.address, album: "Alps"))
        try await pad.arrived()
        #expect(server.read { $0.album("Alps")?.assets.count } == 1 && server.read { $0.assets.count } == 1 && server.read { $0.albums.count } == 1)
    }

    @Test func whatTheServerRefusesStaysAndCanBeTriedAgain() async throws {
        let server = try StandInImmich(), pad = try await Device("c", server), (card, files) = try photos(1)
        defer { server.stop(); pad.remove(); try? FileManager.default.removeItem(at: card) }
        let id = try await pad.add(files[0])
        server.change { $0.largest = 100 }
        try await pad.export([id], to: ImmichTarget(server: server.address, album: "Alps"))
        try await TestMedia.wait { pad.sync.outbox.failed == 1 }
        #expect(pad.sync.outbox.items.first?.reason?.isEmpty == false && server.read { $0.assets.isEmpty })
        pad.restart()
        #expect(pad.sync.outbox.failed == 1, "it is kept over a start")
        server.change { $0.largest = .max }
        pad.sync.outbox.retry()
        try await pad.arrived()
        #expect(server.read { $0.album("Alps")?.assets.count } == 1)
        let left = try FileManager.default.contentsOfDirectory(atPath: pad.home.appending(path: "Outbox").path(percentEncoded: false)).filter { UUID(uuidString: $0) != nil }
        #expect(left.isEmpty, "nothing is left on the iPad")
    }

    @Test func anExportGoesOnAfterTheAppWasClosed() async throws {
        let server = try StandInImmich(), pad = try await Device("d", server), (card, files) = try photos(3)
        defer { server.stop(); pad.remove(); try? FileManager.default.removeItem(at: card) }
        var ids: [UInt64] = []
        for file in files { ids.append(try await pad.add(file)) }
        // (the server is not there)
        server.fail("POST /assets/bulk-upload-check", .hangUp, times: 1000)
        try await pad.export(ids, to: ImmichTarget(server: server.address, album: "Alps"))
        #expect(pad.sync.outbox.waiting == 3)
        pad.restart()
        server.change { $0.failures = [] }
        try await pad.arrived()
        #expect(server.read { $0.album("Alps")?.assets.count } == 3 && server.read { $0.assets.count } == 3)
    }

    @Test func aPhotoThatWasThereBeforeIsNeverReplaced() async throws {
        let server = try StandInImmich(), pad = try await Device("e", server), (card, files) = try photos(1)
        defer { server.stop(); pad.remove(); try? FileManager.default.removeItem(at: card) }
        let id = try await pad.add(files[0])
        try await pad.turnOn()
        // (as it is: the same bytes as the original)
        let exporter = ExportModel(library: pad.library, outbox: pad.sync.outbox)
        (exporter.destination, exporter.immich) = (.immich, ImmichTarget(server: server.address, album: "Alps"))
        exporter.start([id], [.init(settings: .init(values: ["format": "original"]))], bytes: 0)
        try await TestMedia.wait { !exporter.isRunning && (exporter.note != nil || exporter.report != nil) }
        try await pad.arrived()
        #expect(pad.sync.outbox.exports(of: id, on: server.address).isEmpty)
        #expect(server.read { $0.assets.values.filter { $0.name.hasPrefix("IMG") }.count } == 1 && server.read { $0.assets.values.allSatisfy { !$0.isTrashed } })
        #expect(server.read { $0.album("Alps")?.assets.count } == 1)
    }

    @Test func editsGoFromOneLibraryToTheOther() async throws {
        let server = try StandInImmich(), a = try await Device("a", server), b = try await Device("b", server), (card, files) = try photos(1)
        defer { server.stop(); a.remove(); b.remove(); try? FileManager.default.removeItem(at: card) }
        let onA = try await a.add(files[0]), onB = try await b.add(files[0])
        try await a.turnOn()
        try await b.turnOn()
        #expect(server.read { $0.assets.values.filter { $0.name.hasPrefix("IMG") }.count } == 1, "the same photo is there once")
        let before = try await b.engine.syncDevelop(onB)
        _ = try await a.engine.takeDevelop(#"{"settings":{"exposure":1.25},"versions":[]}"#, for: onA, label: "Test")
        try await TestMedia.wait {
            a.sync.go(); b.sync.go()
            return server.read { $0.requests.contains { $0.hasPrefix("PUT /assets/") && $0.contains("metadata") } }
        }
        for _ in 0..<100 where try await b.engine.syncDevelop(onB) == before {
            b.sync.go()
            try await Task.sleep(for: .milliseconds(100))
        }
        let (one, two) = (try #require(try await a.engine.syncDevelop(onA)), try #require(try await b.engine.syncDevelop(onB)))
        #expect(SyncMerge.same(one, two) && two != before)
        #expect(b.sync.devices.map(\.id) == [a.test.name])
    }

    @Test func aSecondDeviceGetsThePhotoWithItsEditsAndCanGiveTheOriginalBack() async throws {
        let server = try StandInImmich(), a = try await Device("a", server), b = try await Device("b", server), (card, files) = try photos(2)
        defer { server.stop(); a.remove(); b.remove(); try? FileManager.default.removeItem(at: card) }
        let onA = try await a.add(files[0])
        _ = try await a.engine.takeDevelop(#"{"settings":{"exposure":1.25},"versions":[]}"#, for: onA, label: "Test")
        try await a.turnOn()
        try await b.turnOn()
        try await TestMedia.wait { a.sync.go(); return server.read { $0.assets.values.contains { !$0.metadata.isEmpty && $0.name.hasPrefix("IMG") } } }
        var away: [String] = []
        for _ in 0..<50 where away.isEmpty { a.sync.go(); away = try await b.sync.elsewhere(); try await Task.sleep(for: .milliseconds(100)) }
        #expect(away == [a.sync.photos[onA]?.asset])

        let onB = try await b.sync.fetch(try #require(away.first), small: true)
        #expect(try await SyncMerge.same(try #require(a.engine.syncDevelop(onA)), try #require(b.engine.syncDevelop(onB))))
        #expect(try await b.sync.elsewhere().isEmpty)
        let path = try #require(try await b.engine.syncPhotos().first?.path)
        #expect(b.sync.isFreed(onB) && !FileManager.default.fileExists(atPath: path), "only a small copy stays")
        #expect(try await b.engine.view(ViewRequest(photo: onB, maxWidth: 300, maxHeight: 300, draft: false, cropped: true, before: false, overlay: .none, part: nil)).image.width > 0)

        try await b.sync.bringBack([onB])
        #expect(!b.sync.isFreed(onB) && FileManager.default.contentsEqual(atPath: path, andPath: files[0].path(percentEncoded: false)))
        try await b.settled()
        #expect(server.read { $0.assets.values.filter { $0.name.hasPrefix("IMG") }.count } == 1)
    }

    @Test func anOriginalOnlyGoesWhenImmichHasIt() async throws {
        let server = try StandInImmich(), pad = try await Device("g", server), (card, files) = try photos(3)
        defer { server.stop(); pad.remove(); try? FileManager.default.removeItem(at: card) }
        var ids: [UInt64] = []
        for file in files { ids.append(try await pad.add(file)) }
        try await pad.turnOn()
        let paths = Dictionary(uniqueKeysWithValues: try await pad.engine.syncPhotos().map { ($0.id, $0.path) })
        func isHere(_ i: Int) -> Bool { FileManager.default.fileExists(atPath: paths[ids[i]] ?? "") }
        let assets = ids.map { pad.sync.photos[$0]?.asset ?? "" }
        server.change { $0.assets[assets[0]]?.isTrashed = true; $0.assets[assets[1]] = nil }
        let kept = try await pad.sync.free(ids)
        #expect(isHere(0) && isHere(1) && !isHere(2) && kept.values.reduce(0, +) == 2, "\(kept)")

        // (an export fetches it, or says that it can't)
        let exporter = ExportModel(library: pad.library, outbox: pad.sync.outbox)
        exporter.fetch = { try await pad.sync.bringBack($0) }
        server.fail("GET /assets/\(assets[2])/original", .status(500, "broken"))
        let folder = try TestMedia.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let job = ExportModel.Job(settings: .init(values: ["format": "jpeg", "longEdge": 200]))
        await #expect(throws: (any Error).self) { try await exporter.run([ids[2]], [job], to: folder) }
        #expect(!isHere(2))
        #expect(try await exporter.run([ids[2]], [job], to: folder).files.count == 1 && isHere(2))
    }

    /// Put there by another app, as Immich's own on a phone.
    private func foreign(_ file: URL, _ server: StandInImmich, name: String? = nil) async throws -> String {
        try await #require(Immich(address: server.address, key: "test-key")).uploadNow(Data(contentsOf: file), name: name ?? file.lastPathComponent)
    }

    @Test func aLibraryThatIsInImmichAlreadyComesHereOnceWithItsStars() async throws {
        let server = try StandInImmich(), pad = try await Device("h", server), (card, files) = try photos(4)
        defer { server.stop(); pad.remove(); try? FileManager.default.removeItem(at: card) }
        // here: the first one, under another name than there
        let own = try await pad.add(files[0])
        let same = try await foreign(files[0], server, name: "phone.jpg"), starred = try await foreign(files[1], server), trashed = try await foreign(files[2], server)
        server.change { $0.assets[starred]?.rating = 4; $0.assets[starred]?.caption = "Pier"; $0.assets[trashed]?.isTrashed = true }
        let broken = try await #require(Immich(address: server.address, key: "test-key")).uploadNow(Data("no photo".utf8), name: "broken.jpg")
        try await pad.turnOn(present: false)
        try await TestMedia.wait { pad.sync.photos[own]?.state == .there }
        #expect(pad.sync.photos[own]?.asset == same, "what is here already is found by its content, and not sent")
        #expect(try await pad.sync.elsewhere().isEmpty)
        #expect(try await Set(pad.sync.elsewhere(true)) == [starred, broken])

        try await pad.engine.run(.rate(2, [own]))
        let undo = try await pad.engine.history().undo
        pad.sync.settings.gets = .everything
        try await TestMedia.wait { pad.sync.photos.values.contains { $0.asset == starred && $0.isFreed == true } && pad.sync.refused[broken] != nil }
        let new = try #require(pad.sync.photos.first { $0.value.asset == starred }?.key), info = try #require(try await pad.engine.syncInfo(new))
        #expect(info.contains("\"rating\":4") && info.contains("Pier"), "\(info)")
        #expect(try await pad.engine.history().undo == undo, "undo is for what the person did")
        #expect(pad.sync.photos.count == 2)

        // deleted here only: it stays there, and does not come back by itself
        try await pad.engine.run(.delete([new]))
        try await TestMedia.wait { pad.sync.photos[new] == nil }
        pad.sync.getRefused()
        try await TestMedia.wait { pad.sync.refused[broken] != nil }
        #expect(pad.sync.photos.count == 1 && server.read { $0.assets[starred]?.isTrashed } == false)
        #expect(try await pad.sync.elsewhere(true).contains(starred), "the person can get it again")
        let again = try await pad.sync.fetch(starred)
        #expect(pad.sync.photos[again]?.state == .there)
    }

    @Test func whatIsDeletedInBothGoesToTheTrashThereAndNeverTheOtherWay() async throws {
        let server = try StandInImmich(), pad = try await Device("del", server), (card, files) = try photos(3)
        defer { server.stop(); pad.remove(); try? FileManager.default.removeItem(at: card) }
        var ids: [UInt64] = []
        for file in files { ids.append(try await pad.add(file)) }
        try await pad.engine.run(Call("photo.virtualCopy", ["ids": JSON([ids[2]])]))
        let copy = try #require(try await pad.engine.syncPhotos().first { $0.copyOf == ids[2] }?.id)
        try await pad.turnOn()
        let assets = try ids.map { try #require(pad.sync.photos[$0]?.asset) }
        func inTrash(_ index: Int) -> Bool? { server.read { $0.assets[assets[index]]?.isTrashed } }

        try await pad.engine.run(.delete([ids[0]]))
        pad.sync.deleteThere([ids[0]])
        try await TestMedia.wait { inTrash(0) == true }
        #expect(inTrash(1) == false && inTrash(2) == false)
        try await pad.engine.run(Call("photo.restore", ["ids": JSON([ids[0]])]))
        try await TestMedia.wait { inTrash(0) == false && pad.sync.photos[ids[0]]?.state == .there }

        // the file of a photo is needed as long as a copy of it is here
        try await pad.engine.run(.delete([ids[2]]))
        pad.sync.deleteThere([ids[2]])
        try await TestMedia.wait { pad.sync.photos[ids[2]] == nil }
        try await pad.sync.look()
        #expect(inTrash(2) == false)
        try await pad.engine.run(.delete([copy]))
        try await TestMedia.wait { inTrash(2) == true }

        // of a photo that stays, a copy is only here
        try await pad.engine.run(Call("photo.virtualCopy", ["ids": JSON([ids[0]])]))
        try await TestMedia.wait { pad.sync.present.values.contains { $0.copyOf == ids[0] } }
        let second = try #require(pad.sync.present.values.first { $0.copyOf == ids[0] }?.id)
        try await pad.engine.run(.delete([second]))
        pad.sync.deleteThere([second])
        try await pad.sync.look()
        #expect(inTrash(0) == false)

        // deleted there, into the trash and for good: it stays here
        server.change { $0.assets[assets[1]]?.isTrashed = true }
        try await pad.sync.look()
        #expect(pad.sync.photos[ids[1]]?.state == .trashed)
        server.change { $0.assets[assets[1]] = nil }
        try await pad.sync.look()
        let here = try await pad.engine.syncPhotos().map(\.id)
        #expect(here.contains(ids[1]) && here.contains(ids[0]) && pad.sync.photos[ids[1]]?.state == .gone)
    }

    @Test func aKeyThatMayNotDeleteHoldsNothingElseUp() async throws {
        let server = try StandInImmich()
        server.change { $0.rights = Immich.rights }
        let pad = try await Device("may", server), (card, files) = try photos(2)
        defer { server.stop(); pad.remove(); try? FileManager.default.removeItem(at: card) }
        let id = try await pad.add(files[0])
        try await pad.turnOn()
        #expect(pad.sync.missingRights.isEmpty)
        try await pad.engine.run(.delete([id]))
        pad.sync.deleteThere([id])
        try await TestMedia.wait { pad.sync.missingRights == [Immich.rightToReplace] }
        let other = try await pad.add(files[1])
        try await TestMedia.wait { pad.sync.photos[other]?.state == .there }
        #expect(server.read { !$0.assets.values.contains(where: \.isTrashed) } && pad.sync.problem == nil)
    }

    @Test func anOriginalComesBackWhenItsPhotoIsOpened() async throws {
        let server = try StandInImmich(), pad = try await Device("open", server), (card, files) = try photos(2)
        defer { server.stop(); pad.remove(); try? FileManager.default.removeItem(at: card) }
        let ids = [try await pad.add(files[0]), try await pad.add(files[1])]
        try await pad.turnOn()
        #expect(ids.allSatisfy { pad.sync.marks[$0] == "checkmark.icloud" } && pad.sync.canFree(ids) && !pad.sync.canDownload(ids))
        #expect(try await pad.sync.free(ids).isEmpty)
        #expect(ids.allSatisfy { pad.sync.marks[$0] == "icloud.fill" } && !pad.sync.canFree(ids) && pad.sync.canDownload(ids))

        // only passed over
        let passing = Task { await pad.sync.openedPhoto(ids[1]) }
        try await Task.sleep(for: .milliseconds(200))
        passing.cancel()
        await passing.value
        await pad.sync.openedPhoto(ids[0])
        try await TestMedia.wait { !pad.sync.isFreed(ids[0]) && pad.sync.loading.isEmpty }
        #expect(pad.sync.isFreed(ids[1]))

        pad.sync.settings.loadsOpened = false
        await pad.sync.openedPhoto(ids[1])
        #expect(pad.sync.isFreed(ids[1]) && pad.sync.loading.isEmpty)
        pad.sync.download(ids)
        try await TestMedia.wait { !pad.sync.isFreed(ids[1]) }
    }

    @Test func albumsInImmichFollowTheOnesHere() async throws {
        let server = try StandInImmich(), pad = try await Device("alb", server), (card, files) = try photos(3)
        defer { server.stop(); pad.remove(); try? FileManager.default.removeItem(at: card) }
        var ids: [UInt64] = []
        for file in files { ids.append(try await pad.add(file)) }
        try await pad.turnOn()
        let assets = try ids.map { try #require(pad.sync.photos[$0]?.asset) }
        func there(_ name: String) -> Set<String>? { server.read { $0.album(name).map { Set($0.assets) } } }

        // an album made after the photos were sent
        try await pad.engine.run(Call("album.create", ["name": "Alps", "ids": JSON(ids)]))
        try await TestMedia.wait { there("Alps") == Set(assets) }
        let album = try #require(try await pad.engine.syncAlbums().first { $0.name == "Alps" }?.id)
        // somebody puts a picture of their own in
        server.change { state in for (id, album) in state.albums where album.name == "Alps" { state.albums[id]?.assets.append("theirs") } }
        try await pad.engine.run(Call("album.removePhotos", ["id": JSON(album), "ids": JSON([ids[0]])]))
        try await TestMedia.wait { there("Alps") == [assets[1], assets[2], "theirs"] }
        try await pad.engine.run(Call("album.rename", ["id": JSON(album), "name": "Andes"]))
        try await TestMedia.wait { there("Andes") == [assets[1], assets[2], "theirs"] && there("Alps") == nil }
        try await pad.engine.run(Call("album.delete", ["id": JSON(album)]))
        try await TestMedia.wait { there("Andes") == ["theirs"] }

        // one that nobody else uses goes with the one here, and no photo with it
        try await pad.engine.run(Call("album.create", ["name": "Coast", "ids": JSON([ids[0]])]))
        try await TestMedia.wait { there("Coast") == [assets[0]] }
        let coast = try #require(try await pad.engine.syncAlbums().first { $0.name == "Coast" }?.id)
        try await pad.engine.run(Call("album.delete", ["id": JSON(coast)]))
        try await TestMedia.wait { there("Coast") == nil }
        #expect(server.read { state in assets.allSatisfy { state.assets[$0]?.isTrashed == false } })
    }

    @Test func manyPhotosLieReadyForIPadOSAtOnce() async throws {
        let server = try StandInImmich(), pad = try await Device("many", server), (card, files) = try photos(30)
        defer { server.stop(); pad.remove(); try? FileManager.default.removeItem(at: card) }
        for file in files { _ = try await pad.add(file) }
        let last = try #require(try await pad.engine.syncPhotos().map(\.id).max()), name = try #require(files.last).lastPathComponent
        server.change { ($0.isSlow, $0.passes) = (true, name) }
        try await pad.sync.turnOn(pad.servers.servers[0], present: true)
        // (the one that is looked at does not wait for the others)
        pad.sync.opened(last)
        try await TestMedia.wait { pad.sync.photos[last]?.state == .there }
        #expect(pad.sync.sentPart > 0 && pad.sync.sentPart < 1)
        try await TestMedia.wait { pad.sync.count(.waiting) == 0 && pad.sync.count(.sending) > 12 }
        server.change { $0.isSlow = false }
        try await pad.settled()
        #expect(pad.sync.count(.there) == 30 && server.read { $0.assets.values.filter { $0.name.hasPrefix("IMG") }.count } == 30)
    }

    @Test func anOriginalThatIsOnlyInImmichIsNotForgotten() async throws {
        let server = try StandInImmich(), pad = try await Device("i", server), (card, files) = try photos(2)
        defer { server.stop(); pad.remove(); try? FileManager.default.removeItem(at: card) }
        let id = try await pad.add(files[0]), other = try await pad.add(files[1])
        try await pad.turnOn()
        #expect(try await pad.sync.free([id]).isEmpty)
        let path = try #require(try await pad.engine.syncPhotos().first { $0.id == id }?.path)
        func isHere() -> Bool { FileManager.default.fileExists(atPath: path) }

        // deleted, and back from Recently Deleted
        try await pad.engine.run(.delete([id]))
        try await TestMedia.wait { pad.sync.photos[id] == nil }
        try await pad.engine.run(Call("photo.restore", ["ids": JSON([id])]))
        try await TestMedia.wait { pad.sync.photos[id]?.state == .there }
        #expect(pad.sync.isFreed(id))

        // the list of what is where is lost, as with a backup on a new iPad
        let store = try #require(pad.sync.store)
        try store.removeAll("photo")
        try store.removeAll("asset")
        pad.restart()
        pad.sync.settings.server = server.address
        try await TestMedia.wait { pad.sync.photos[id]?.state == .there && pad.sync.photos[other]?.state == .there }
        #expect(pad.sync.isFreed(id) && !pad.sync.isFreed(other))

        // somebody puts it into the trash there: that is said, and it can still be got
        let asset = try #require(pad.sync.photos[id]?.asset)
        server.change { $0.assets[asset]?.isTrashed = true }
        try await pad.sync.look()
        #expect(pad.sync.atRisk == [id])
        try await pad.sync.bringBack([id])
        #expect(isHere() && FileManager.default.contentsEqual(atPath: path, andPath: files[0].path(percentEncoded: false)) && pad.sync.atRisk.isEmpty)
        #expect(server.read { $0.assets.values.filter { $0.name.hasPrefix("IMG") }.count } == 2, "nothing was sent twice")
    }

    @Test func aRestoredBackupKeepsWhatIsOnlyInImmichAndWhatWasNotToBeSent() async throws {
        let server = try StandInImmich(), pad = try await Device("j", server), (card, files) = try photos(3), drive = try TestMedia.folder("Drive")
        defer { server.stop(); pad.remove(); for folder in [card, drive] { try? FileManager.default.removeItem(at: folder) } }
        let left = try await pad.add(files[0])
        try await pad.turnOn(present: false)
        let sent = try await pad.add(files[1]), freed = try await pad.add(files[2])
        try await TestMedia.wait { pad.sync.photos[freed]?.state == .there && pad.sync.photos[sent]?.state == .there }
        _ = try await pad.sync.free([freed])
        _ = try await pad.engine.backUp(to: drive)
        // after the backup: a copy, which the restored library does not have
        let copy = try await pad.engine.takeCopy(of: sent, name: "Later")
        try await TestMedia.wait { pad.sync.go(); return server.read { $0.assets.values.contains { $0.metadata.keys.contains { $0.contains(".copy.") && $0.hasSuffix(".info") } } } }

        await pad.library.restoring?()
        _ = try await pad.engine.restoreBackup(from: drive)
        pad.library.restored?()
        for _ in 0..<150 where try await !pad.engine.syncPhotos().contains(where: { $0.copyOf == sent }) { pad.sync.go(); try await Task.sleep(for: .milliseconds(100)) }
        #expect(try await pad.engine.syncPhotos().contains { $0.copyOf == sent && $0.copyName == "Later" }, "it comes back (it was \(copy))")
        let asset = try #require(pad.sync.photos[sent]?.asset), metadata = try await #require(Immich(address: server.address, key: "test-key")).metadata(asset)
        #expect(SyncRecord.copies(in: metadata).allSatisfy { SyncRecord(SyncRecord.key(.info, copy: $0), in: metadata)?.payload.isEmpty == false }, "and is not taken from the others")
        pad.restart()
        pad.sync.settings.server = server.address
        try await pad.settled()
        try await TestMedia.wait { pad.sync.photos[freed]?.state == .there }
        #expect(pad.sync.isFreed(freed) && pad.sync.photos[left]?.state == .left && pad.sync.photos[sent]?.state == .there)
        #expect(server.read { $0.assets.values.filter { $0.name.hasPrefix("IMG") }.count } == 2)
    }

    @Test func aKeysNameHasNoByteThatEndsItEarly() {
        // (SHA-1 of the number's bytes: some begin with a zero among the first ones)
        for n in 0..<2000 { #expect(DirectLink.name(of: Data("\(n)".utf8)).allSatisfy { $0 > 32 && $0 < 127 }) }
    }

    @Test func devicesOnOneNetworkFollowEachOtherAndStrangersDoNot() async throws {
        let id = UUID().uuidString.prefix(6), own = LinkKey.own.publicKey
        let stranger = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
        let a = DirectLink(me: "a\(id)", isAlone: true), b = DirectLink(me: "b\(id)", isAlone: true), c = DirectLink(me: "c\(id)", isAlone: true)
        defer { a.stop(); b.stop(); c.stop() }
        var got: [LinkMessage] = [], atA: [LinkMessage] = []
        b.received = { _, message in got.append(message) }
        a.received = { _, message in atA.append(message) }
        a.use(["b\(id)": own, "z": stranger])
        b.use(["a\(id)": own, "c\(id)": stranger, "y": stranger])
        c.use(["b\(id)": own])
        // (a firewall on the Mac may keep the simulator's app from being called over the network)
        try await TestMedia.wait { b.port ?? 0 > 0 }
        a.meet("b\(id)", at: b.port!)
        c.meet("b\(id)", at: b.port!)
        b.meet("c\(id)", at: 9)
        try await TestMedia.wait { a.connected == ["b\(id)"] && b.connected == ["a\(id)"] }
        let large = String(repeating: "x", count: 3_000_000)
        for step in 0..<50 { a.send(LinkMessage(place: SyncPlace(asset: "photo"), develop: step == 49 ? large : "\(step)", isMoving: step < 49)) }
        try await TestMedia.wait { got.last?.isMoving == false }
        #expect(got.last?.develop == large && got.count < 50, "what is overtaken is left out, the last one never")
        b.send(LinkMessage(place: SyncPlace(asset: "other"), goesOn: true))
        try await TestMedia.wait { atA.last?.goesOn == true }
        try await Task.sleep(for: .seconds(1))
        #expect(c.connected.isEmpty && !b.connected.contains("c\(id)"))

        // it comes back by itself, also when there is something to say at once
        a.changed = { a.send(LinkMessage(place: SyncPlace(asset: "again")), to: a.connected.first) }
        b.stop()
        try await TestMedia.wait { a.connected.isEmpty }
        b.use(["a\(id)": own])
        try await TestMedia.wait { b.port ?? 0 > 0 }
        a.meet("b\(id)", at: b.port!)
        try await TestMedia.wait { a.connected.count == 1 && b.connected.count == 1 }
        try await TestMedia.wait { got.last?.place?.asset == "again" }
    }

    /// Nothing that is tapped on a remote is lost or out of order; only a slider's steps are left out. An earlier version is not disturbed.
    @Test func whatARemoteAsksForArrivesInOrder() async throws {
        let id = UUID().uuidString.prefix(6), own = LinkKey.own.publicKey
        let phone = DirectLink(me: "p\(id)", isAlone: true), pad = DirectLink(me: "q\(id)", isAlone: true)
        defer { phone.stop(); pad.stop() }
        var asked: [LinkAsk] = [], told: [LinkMessage] = []
        pad.received = { _, message in asked += message.asks ?? [] }
        phone.received = { _, message in told.append(message) }
        phone.use(["q\(id)": own])
        pad.use(["p\(id)": own])
        try await TestMedia.wait { pad.port ?? 0 > 0 }
        phone.meet("q\(id)", at: pad.port!)
        try await TestMedia.wait { phone.connected.count == 1 && pad.connected.count == 1 }
        func ask(_ what: String, _ name: String? = nil, _ value: Double? = nil) { phone.ask(LinkAsk(what, name, value), of: "q\(id)") }
        ask(LinkAsk.watch, nil, 800)
        for _ in 0..<5 { ask(LinkAsk.step, nil, 1) }
        ask(LinkAsk.hold)
        for value in 0..<200 { ask(LinkAsk.set, "light.exposure", Double(value)) }
        ask(LinkAsk.letGo)
        try await TestMedia.wait { asked.last?.what == LinkAsk.letGo }
        #expect(asked.count { $0.what == LinkAsk.step } == 5)
        #expect(asked.dropLast().last == LinkAsk(LinkAsk.set, "light.exposure", 199) && asked.count < 200)

        // the picture is kept until it is sent, also when newer words come after it
        let picture = Data(repeating: 7, count: 2_000_000)
        pad.send(LinkMessage(remote: LinkRemote(name: "a")))
        pad.send(LinkMessage(remote: LinkRemote(name: "a"), picture: picture))
        pad.send(LinkMessage(remote: LinkRemote(name: "a", rating: 3)))
        try await TestMedia.wait { told.last?.remote?.rating == 3 }
        #expect(told.contains { $0.picture == picture })
        // (what a device without remote control sends, and what one that knows more may send)
        let old = try JSONDecoder().decode(LinkMessage.self, from: Data(#"{"isMoving":false,"goesOn":true,"later":[1]}"#.utf8))
        #expect(old.goesOn && old.asks == nil && old.remote == nil)
    }

    @Test func aNewSignInGoesOnWithWhatTheOldKeyLeft() async throws {
        let server = try StandInImmich(), pad = try await Device("k", server), (card, files) = try photos(2)
        defer { server.stop(); pad.remove(); try? FileManager.default.removeItem(at: card) }
        _ = try await pad.add(files[0])
        try await pad.turnOn()
        let signIn = ImmichSignIn(server: try #require(Immich(address: server.address, key: "")))
        func again(mayReplace: Bool) async throws {
            _ = try await pad.servers.makeKey(signIn, signIn.logIn(email: "anna@example.com", password: "right"), for: server.address, name: "", mayReplace: mayReplace)
        }
        try await again(mayReplace: true)
        #expect(server.read { $0.keys.values.map(\.rights) } == [Immich.rights + [Immich.rightToReplace]])
        #expect(server.read { $0.sessions.isEmpty })

        // somebody deletes the key on the server
        server.change { $0.keys = [:] }
        let new = try await pad.add(files[1])
        try await TestMedia.wait { pad.sync.needsKey }
        #expect(pad.sync.photos[new]?.state != .there)
        try await again(mayReplace: false)
        #expect(server.read { $0.keys.values.map(\.rights) } == [Immich.rights])
        try await TestMedia.wait { pad.sync.photos[new]?.state == .there && pad.sync.problem == nil && !pad.sync.needsKey }
        #expect(pad.sync.missingRights.isEmpty && pad.servers.servers.count == 1)
    }

    @Test func onlyWhatIsChosenIsSentAndWhatWasDeletedThereStaysHere() async throws {
        let server = try StandInImmich(), pad = try await Device("f", server), (card, files) = try photos(2)
        defer { server.stop(); pad.remove(); try? FileManager.default.removeItem(at: card) }
        let old = try await pad.add(files[0])
        try await pad.turnOn(present: false)
        #expect(pad.sync.photos[old]?.state == .left)
        let new = try await pad.add(files[1])
        try await TestMedia.wait { pad.sync.photos[new]?.state == .there }
        #expect(server.read { $0.assets.values.filter { $0.name.hasPrefix("IMG") }.count } == 1)
        pad.sync.sendNow([old])
        try await TestMedia.wait { pad.sync.photos[old]?.state == .there }

        let asset = try #require(pad.sync.photos[old]?.asset)
        server.change { $0.assets[asset] = nil }
        try await pad.library.opened().run(.rate(4, [old]))
        try await TestMedia.wait { pad.sync.photos[old]?.state == .gone }
        #expect(pad.library.photos.contains { $0.id == old } && !server.read { $0.assets.keys.contains(asset) })
    }

    @Test func photosThatWereLeftOutCanAllBeSentLater() async throws {
        let server = try StandInImmich(), pad = try await Device("k", server), (card, files) = try photos(4)
        defer { server.stop(); pad.remove(); try? FileManager.default.removeItem(at: card) }
        var ids: [UInt64] = []
        for file in files { ids.append(try await pad.add(file)) }
        try await pad.turnOn(present: false)
        try await TestMedia.wait { pad.sync.toCompare == 0 && pad.sync.lastSync != nil }
        #expect(Set(pad.sync.left) == Set(ids) && pad.sync.canSend(ids))
        #expect(server.read { $0.assets.values.count { $0.name.hasPrefix("IMG") } } == 0)

        // chosen in the library, one of them by its copy
        let copy = try await pad.engine.takeCopy(of: ids[1], name: "Copy")
        try await TestMedia.wait { pad.sync.go(); return pad.sync.canSend([copy]) }
        pad.sync.sendNow([ids[0], copy])
        try await TestMedia.wait { pad.sync.photos[ids[0]]?.state == .there && pad.sync.photos[ids[1]]?.state == .there }
        #expect(!pad.sync.canSend([ids[0], ids[1], copy]) && Set(pad.sync.left) == Set(ids[2...]) && pad.sync.photos[copy] == nil)

        // or all of them, when the sync is turned on once more
        pad.sync.turnOff()
        #expect(!pad.sync.canSend(ids))
        try await pad.turnOn(present: true)
        try await TestMedia.wait { pad.sync.count(.there) == 4 }
        #expect(pad.sync.left.isEmpty && server.read { $0.assets.values.count { $0.name.hasPrefix("IMG") } } == 4)
    }
}

extension TestMedia {
    /// For views that ask whether a photo is in Immich: one that is turned off.
    static func sync(_ library: LibraryModel) -> SyncModel {
        let name = "view-\(UUID().uuidString.prefix(6))"
        return SyncModel(library: library, servers: ServerModel(library: library), test: .init(name: name, folder: .temporaryDirectory.appending(path: name)))
    }
}
