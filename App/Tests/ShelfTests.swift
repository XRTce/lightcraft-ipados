import Foundation
import Testing
@testable import LightCraftPad

/// Presets, albums and HDR brackets on two devices: real libraries, and a server in memory.
@Suite(.serialized)
struct ShelfTests {
    final class Device {
        let library: LibraryModel, home: URL, name: String, server: StandInImmich
        var sync: EditSync
        /// By file, the same on both devices.
        var photos: [UInt64] = []

        init(_ name: String, _ server: StandInImmich) async throws {
            (library, home) = try await TestMedia.library()
            (self.name, self.server) = (name, server)
            sync = try Self.sync(name, library, home, server)
        }

        private static func sync(_ name: String, _ library: LibraryModel, _ home: URL, _ server: StandInImmich) throws -> EditSync {
            EditSync(
                library: EngineLibrary(engine: try #require(library.engine)), store: try SyncStore(home.appending(path: "sync.db")), me: .init(id: name, name: name, kind: "iPad"),
                server: try #require(Immich(address: server.address, key: "test-key")))
        }
        /// The app was closed and starts again.
        func restart() throws { sync = try Self.sync(name, library, home, server) }

        func add(_ file: URL, _ asset: String?) async throws {
            let id = try #require(try await library.engine?.importPhotos(["paths": JSON([file.path(percentEncoded: false)]), "mode": "copy"]).imported.first)
            photos.append(id)
            if let asset { try await sync.link(id, to: asset) }
        }

        @discardableResult func run(_ command: String, _ parameters: JSON = [:]) async throws -> JSON {
            guard case .object(let all) = parameters else { return .null }
            return try await #require(library.engine).ask(Call(command, all), as: JSON.self)
        }
        func send() async throws {
            try await sync.poll()
            try await sync.syncShelf(isChanged: true)
            try await sync.tell()
        }
        /// As a round of the app does it when nothing changed here.
        func hear() async throws {
            try await sync.poll()
            try await sync.syncShelf(isChanged: false)
            try await sync.tell()
        }

        var shelf: JSON { get async throws { try await EngineLibrary(engine: #require(library.engine)).shelf() } }
        func presets() async throws -> [String] { try await shelf["presets"].array.compactMap { $0["name"].string }.sorted() }
        func preset(_ name: String) async throws -> JSON { try await shelf["presets"].array.first { $0["name"].string == name } ?? .null }
        func album(_ name: String) async throws -> JSON { try await shelf["albums"].array.first { $0["name"].string == name } ?? .null }
        func albums() async throws -> [String] { try await shelf["albums"].array.compactMap { $0["name"].string }.sorted() }
        /// The photos of an album by their place in `photos`.
        func members(_ name: String, _ key: String = "photos") async throws -> [Int] { try await album(name)[key].array.compactMap { id in photos.firstIndex { Double($0) == id.double } } }
        func brackets() async throws -> [[Int]] { try await shelf["brackets"]["sets"].array.map { $0.array.compactMap { id in photos.firstIndex { Double($0) == id.double } }.sorted() }.sorted { $0[0] < $1[0] } }
        func id(_ indexes: Int...) -> JSON { JSON(indexes.map { photos[$0] }) }
        func makePreset(_ name: String, exposure: Double) async throws -> String {
            try await run("library.select", ["ids": id(0)])
            try await run("develop.set", ["control": "light.exposure", "value": .number(exposure)])
            return try #require(try await run("preset.create", ["name": .string(name), "group": "Mine", "groups": ["light"]])["id"].string)
        }

        nonisolated deinit {}
    }

    private func two(_ count: Int = 3, missing: Set<Int> = []) async throws -> (a: Device, b: Device, assets: [String], end: () -> Void) {
        let server = try StandInImmich(), card = try TestMedia.folder("Card"), a = try await Device("Desk", server), b = try await Device("Sofa", server)
        let immich = try #require(Immich(address: server.address, key: "test-key"))
        var assets: [String] = []
        for i in 0..<count {
            let file = try TestMedia.photo(i, in: card)
            let asset = try await immich.uploadNow(try Data(contentsOf: file), name: file.lastPathComponent)
            assets.append(asset)
            try await a.add(file, asset)
            try await b.add(file, missing.contains(i) ? nil : asset)
        }
        return (a, b, assets, {
            server.stop()
            for url in [card, a.home, b.home] { try? FileManager.default.removeItem(at: url) }
        })
    }

    @Test func whatIsMadeChangedAndDeletedHereIsSoThere() async throws {
        let (a, b, _, end) = try await two()
        defer { end() }
        let preset = try await a.makePreset("Warm", exposure: 0.5)
        try await a.run("preset.favorite", ["id": .string(preset), "favorite": true])
        let folder = try await a.run("album.create", ["name": "2026", "folder": true])["id"], sea = try await a.run("album.create", ["name": "Sea", "parent": folder, "ids": a.id(0, 1, 2)])["id"]
        try await a.run("album.orderPhotos", ["album": sea, "ids": a.id(2), "before": JSON(a.photos[0])])
        try await a.run("album.createSmart", ["name": "Best of Sea", "rules": ["ruleSet": ["match": "all", "rules": [["field": "album", "op": "is", "value": sea]]]]])
        _ = try await a.library.engine?.editBracket(a.photos, into: [[a.photos[0], a.photos[2]]])
        try await a.send()
        try await b.hear()

        #expect(try await b.preset("Warm")["settings"] == a.preset("Warm")["settings"])
        #expect(try await b.preset("Warm")["favorite"] == true)
        #expect(try await b.albums() == ["2026", "Best of Sea", "Sea"])
        #expect(try await b.album("Sea")["parent"] == b.album("2026")["id"])
        #expect(try await b.members("Sea") == [0, 1, 2])
        #expect(try await b.members("Sea", "order") == a.members("Sea", "order"))
        #expect(try await b.album("Best of Sea")["rules"]["ruleSet"]["rules"].array.first?["value"] == b.album("Sea")["id"])
        #expect(try await b.brackets() == [[0, 2]])

        // back, changed there
        let id = try await b.preset("Warm")["id"], album = try await b.album("Sea")["id"]
        try await b.run("preset.rename", ["id": id, "name": "Golden"])
        try await b.run("album.rename", ["id": album, "name": "Coast"])
        try await b.run("album.move", ["id": album, "parent": nil])
        try await b.run("album.removePhotos", ["id": album, "ids": b.id(1)])
        try await b.run("album.delete", ["id": b.album("2026")["id"]])
        _ = try await b.library.engine?.restoreBracketEdits("")
        try await b.send()
        try await a.hear()
        #expect(try await a.presets() == ["Golden"])
        #expect(try await a.preset("Golden")["id"].string == preset, "the same preset, not a new one")
        #expect(try await a.albums() == ["Best of Sea", "Coast"])
        #expect(try await a.members("Coast") == [0, 2])
        #expect(try await a.brackets().isEmpty)

        try await a.run("preset.delete", ["id": .string(preset)])
        try await a.send()
        try await b.hear()
        #expect(try await b.presets().isEmpty)
        #expect(try await b.sync.syncShelf(isChanged: true) == false, "nothing is left to do")
    }

    @Test func whatBothHadBeforeIsThereOnceAndNoPhotoIsLost() async throws {
        let (a, b, _, end) = try await two()
        defer { end() }
        for device in [a, b] {
            _ = try await device.makePreset("Warm", exposure: 0.5)
            try await device.run("album.create", ["name": "Sea", "ids": device.id(device.name == "Desk" ? 0 : 1)])
        }
        _ = try await b.makePreset("Cold", exposure: -0.5)
        // (both begin at the same moment: neither knows of the other's yet)
        try await a.sync.syncShelf(isChanged: true)
        try await b.sync.syncShelf(isChanged: true)
        for device in [a, b] { try await device.sync.tell() }
        for device in [a, b, a] { try await device.hear() }
        for device in [a, b] {
            #expect(try await device.presets() == ["Cold", "Warm"])
            #expect(try await device.albums() == ["Sea"])
            #expect(try await device.members("Sea").sorted() == [0, 1])
        }
    }

    @Test func changesMadeOnBothMeetWithoutLoss() async throws {
        let (a, b, _, end) = try await two(4)
        defer { end() }
        let warm = try await a.makePreset("Warm", exposure: 0.5), sea = try await a.run("album.create", ["name": "Sea", "ids": a.id(0, 1)])["id"]
        try await a.run("album.create", ["name": "Old"])
        try await a.send()
        try await b.hear()

        try await a.run("album.addPhotos", ["id": sea, "ids": a.id(2)])
        try await a.run("develop.set", ["control": "light.exposure", "value": 0.8])
        try await a.run("preset.update", ["id": .string(warm)])
        try await a.run("album.delete", ["id": a.album("Old")["id"]])
        let there = try await b.album("Sea")["id"]
        try await b.run("album.addPhotos", ["id": there, "ids": b.id(3)])
        try await b.run("album.removePhotos", ["id": there, "ids": b.id(0)])
        try await b.run("album.rename", ["id": b.album("Old")["id"], "name": "New"])
        try await b.run("library.select", ["ids": b.id(0)])
        try await b.run("develop.set", ["control": "light.exposure", "value": -0.8])
        try await b.run("preset.update", ["id": b.preset("Warm")["id"]])
        try await a.send()
        try await b.send()
        for device in [a, b] { try await device.hear() }

        for device in [a, b] {
            #expect(try await device.members("Sea").sorted() == [1, 2, 3], "\(device.name)")
            #expect(try await device.albums() == ["New", "Sea"], "what was changed is not deleted")
            #expect(try await device.presets() == ["Warm", "Warm (Sofa)"])
            #expect(try await device.preset("Warm")["settings"]["light"]["exposure"].double.map { $0 > 0 } == true)
            #expect(try await device.preset("Warm (Sofa)")["settings"]["light"]["exposure"].double.map { $0 < 0 } == true)
        }
    }

    @Test func aPhotoThatIsNotThereYetStaysInItsAlbum() async throws {
        let (a, b, assets, end) = try await two(3, missing: [2])
        defer { end() }
        try await a.run("album.create", ["name": "Sea", "ids": a.id(0, 1, 2)])
        _ = try await a.library.engine?.editBracket(a.photos, into: [a.photos])
        try await a.send()
        try await b.hear()
        #expect(try await b.members("Sea") == [0, 1])
        #expect(try await b.brackets() == [[0, 1]])
        try await b.run("album.rename", ["id": b.album("Sea")["id"], "name": "Coast"])
        try await b.send()
        try await a.hear()
        #expect(try await a.members("Coast") == [0, 1, 2])
        #expect(try await a.brackets() == [[0, 1, 2]])

        try await b.sync.link(b.photos[2], to: assets[2])
        try await b.hear()
        #expect(try await b.members("Coast") == [0, 1, 2])
        #expect(try await b.brackets() == [[0, 1, 2]])
        // a photo deleted from one library is not taken out of the album elsewhere
        try await b.run("photo.delete", ["ids": b.id(1)])
        try await b.send()
        try await a.hear()
        #expect(try await a.members("Coast") == [0, 1, 2])
    }

    @Test func nothingIsDeletedByARestoredBackupALostConnectionOrALostPicture() async throws {
        let (a, b, _, end) = try await two()
        defer { end() }
        let warm = try await a.makePreset("Warm", exposure: 0.5)
        try await a.run("album.create", ["name": "Sea", "ids": a.id(0)])
        try await a.send()
        try await b.hear()

        // An older library is put back: the preset and the photo are not in it.
        try await a.run("preset.delete", ["id": .string(warm)])
        try await a.run("album.removePhotos", ["id": a.album("Sea")["id"], "ids": a.id(0)])
        try await a.sync.forgetStates()
        try await a.send()
        try await b.hear()
        for device in [a, b] {
            #expect(try await device.presets() == ["Warm"])
            #expect(try await device.members("Sea") == [0])
        }

        _ = try await b.makePreset("Cold", exposure: -0.5)
        b.server.fail("PUT /assets/", .hangUp, times: 1)
        await #expect(throws: (any Error).self) { try await b.send() }
        try b.restart()
        try await b.hear()
        try await a.hear()
        #expect(try await a.presets() == ["Cold", "Warm"])

        // Somebody deleted the picture everything lies on.
        a.server.change { state in for id in state.assets.filter({ $0.value.name == "LightCraft-shelf.png" }).keys { state.assets[id] = nil } }
        _ = try await a.makePreset("Third", exposure: 0.1)
        for device in [a, b, a] { try await device.send() }
        #expect(try await a.presets() == ["Cold", "Third", "Warm"])
        #expect(try await b.presets() == ["Cold", "Third", "Warm"])
        let c = try await Device("New", a.server)
        defer { try? FileManager.default.removeItem(at: c.home) }
        try await c.send()
        #expect(try await c.presets() == ["Cold", "Third", "Warm"], "a new device gets all of it")
    }
}
