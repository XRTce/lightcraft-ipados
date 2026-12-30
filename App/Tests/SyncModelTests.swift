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
}
