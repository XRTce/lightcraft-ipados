import Foundation
import XCTest

@testable import LightCraftPad

/// A library in memory: a photo's edits are any JSON text.
private actor PlainLibrary: SyncLibrary {
    nonisolated let engineVersion: String
    var entries: [SyncEntry]
    var texts: [String: String] = [:]
    var times: [UInt64: Date] = [:]
    var isDragging = false
    /// Settings this one's LightCraft does not know: they are lost here.
    var unknown: String?
    func forget(_ name: String) { unknown = name }

    init(photos: [UInt64], engine: String = "0.24.0") { (entries, engineVersion) = (photos.map { SyncEntry(id: $0) }, engine) }

    func edit(_ photo: UInt64, _ settings: JSON, at time: Date = .now) throws {
        texts["\(photo).develop"] = String(decoding: try JSONEncoder().encode(["settings": settings, "versions": versions(photo)] as JSON), as: UTF8.self)
        times[photo] = time
    }
    func give(_ photo: UInt64, _ info: JSON) throws { texts["\(photo).info"] = String(decoding: try JSONEncoder().encode(info), as: UTF8.self) }
    func drag(_ on: Bool) { isDragging = on }
    func add(_ entry: SyncEntry) { entries.append(entry) }
    func remove(_ photo: UInt64) { entries.removeAll { $0.id == photo } }

    private func json(_ photo: UInt64, _ part: SyncPart) -> JSON { texts["\(photo).\(part.rawValue)"].flatMap { try? JSONDecoder().decode(JSON.self, from: Data($0.utf8)) } ?? .null }
    func settings(_ photo: UInt64) -> JSON { json(photo, .develop)["settings"] }
    func versions(_ photo: UInt64) -> JSON { .array(json(photo, .develop)["versions"].array) }
    func info(_ photo: UInt64) -> JSON { json(photo, .info) }

    func photos() -> [SyncEntry] { entries }
    func stamps(_ photos: [UInt64]) -> [UInt64: [SyncPart: UInt64]] {
        Dictionary(photos.filter { id in entries.contains { $0.id == id } }.map { id in
            (id, Dictionary(SyncPart.allCases.map { ($0, texts["\(id).\($0.rawValue)"].map { UInt64(bitPattern: Int64($0.hashValue)) | 1 } ?? 0) }) { $1 })
        }) { $1 }
    }
    func payload(_ photo: UInt64, _ part: SyncPart) -> String? { texts["\(photo).\(part.rawValue)"] ?? #"{"settings":{},"versions":[]}"# }
    func defaults(for photo: UInt64) -> String? { #"{"ev":0,"glow":0}"# }
    func edited(_ photo: UInt64) -> Date? { times[photo] }
    func take(_ payload: String, _ part: SyncPart, for photo: UInt64, label: String) -> Bool {
        if isDragging { return false }
        var payload = payload
        if let unknown, part == .develop, var all = try? JSONDecoder().decode([String: JSON].self, from: Data(payload.utf8)), case .object(var settings) = all["settings"] {
            settings[unknown] = nil
            all["settings"] = .object(settings)
            payload = (try? JSONEncoder().encode(all)).map { String(decoding: $0, as: UTF8.self) } ?? payload
        }
        texts["\(photo).\(part.rawValue)"] = payload
        return true
    }
    func makeCopy(of photo: UInt64, name: String) -> UInt64 {
        let id = (entries.map(\.id).max() ?? 0) + 1
        entries.append(SyncEntry(id: id, copyOf: photo, copyName: name))
        return id
    }
    func deleteCopy(_ photo: UInt64) { remove(photo) }
}

private nonisolated final class Box: @unchecked Sendable { var text = "" }

nonisolated final class SyncTests: XCTestCase, @unchecked Sendable {
    private var server: StandInImmich!
    private var folder: URL!

    override func setUp() async throws {
        server = try StandInImmich()
        folder = FileManager.default.temporaryDirectory.appending(path: "sync-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        server.stop()
        try? FileManager.default.removeItem(at: folder)
    }

    private var immich: Immich { Immich(address: server.address, key: "test-key")! }

    private struct Device { let library: PlainLibrary; let sync: EditSync; let store: SyncStore }

    private func device(_ name: String, _ library: PlainLibrary, linked: [UInt64: String]) async throws -> Device {
        let store = try SyncStore(folder.appending(path: "\(name).db"))
        let sync = EditSync(library: library, store: store, me: .init(id: name, name: "\(name)'s iPad", kind: "iPad"), server: immich)
        for (photo, asset) in linked { try await sync.link(photo, to: asset) }
        return Device(library: library, sync: sync, store: store)
    }

    /// Two devices that number the same photo differently.
    private func two(engine: String = "0.24.0") async throws -> (a: Device, b: Device, asset: String) {
        let asset = try await immich.uploadNow(Data("photo".utf8), name: "a.dng")
        let a = try await device("A", PlainLibrary(photos: [1, 2]), linked: [1: asset])
        let b = try await device("B", PlainLibrary(photos: [7], engine: engine), linked: [7: asset])
        return (a, b, asset)
    }

    // MARK: Edits

    func testAnotherKeyOrNameReachesTheOthersWithoutAnEdit() async throws {
        let (a, b, _) = try await two()
        try await a.library.edit(1, ["ev": 1])
        try await a.sync.send()
        try await a.sync.tell()
        let key = Data(repeating: 7, count: 32)
        let again = EditSync(library: a.library, store: a.store, me: .init(id: "A", name: "Desk", kind: "Mac", publicKey: key), server: immich)
        try await again.poll()
        try await b.sync.poll()
        let devices = await b.sync.devices
        XCTAssertEqual(devices.map(\.name), ["Desk"])
        XCTAssertEqual(devices.first?.publicKey, key)
    }

    func testAnEditReachesTheOtherDeviceAndComesBackOnlyWhenChanged() async throws {
        let (a, b, _) = try await two()
        try await a.library.edit(1, ["light": ["exposure": 0.7]])
        try await a.library.give(1, ["rating": 4, "flag": "pick", "label": nil, "texts": ["title": "Pier"]])
        let sent = try await a.sync.send()
        XCTAssertEqual(sent, 1)
        try await a.sync.tell()
        try await b.sync.poll()
        let there = await b.library.settings(7), info = await b.library.info(7)
        XCTAssertEqual(there["light"]["exposure"].double, 0.7)
        XCTAssertEqual(info["texts"]["title"].string, "Pier")
        XCTAssertEqual(server.read { $0.named("a.dng").first?.asset.rating }, 4, "the stars are Immich's too")
        // (what was taken over is not sent back)
        let back = try await b.sync.send()
        XCTAssertEqual(back, 0)
        let devices = await b.sync.devices
        XCTAssertEqual(devices.map(\.name), ["A's iPad"])

        try await b.library.edit(7, ["light": ["exposure": -1]])
        try await b.sync.send()
        try await b.sync.tell()
        try await a.sync.poll()
        let again = await a.library.settings(1), versions = await a.library.versions(1)
        XCTAssertEqual(again["light"]["exposure"].double, -1)
        XCTAssertEqual(versions, [], "one after the other is no conflict")
    }

    func testBothEditedKeepsBothAndAllDevicesAgree() async throws {
        let (a, b, _) = try await two()
        try await a.library.edit(1, ["ev": 1], at: .now - 60)
        try await b.library.edit(7, ["ev": 2], at: .now + 60)
        try await a.sync.send(); try await a.sync.tell()
        // (b was offline and sends without having looked)
        try await b.sync.send(); try await b.sync.tell()
        try await a.sync.poll()
        try await b.sync.poll()
        let (left, right) = (await a.library.settings(1), await b.library.settings(7))
        XCTAssertEqual(left, ["ev": 2], "the newer one is shown")
        XCTAssertEqual(right, left)
        let (kept, other) = (await a.library.versions(1), await b.library.versions(7))
        XCTAssertEqual(kept.array.map { $0["settings"] }, [["ev": 1]], "the older one is a version")
        XCTAssertEqual(kept, other)
        let news = await b.sync.takeNews()
        XCTAssertTrue(news.contains { if case .keptBoth(7, _) = $0 { true } else { false } }, "\(news)")
        // it has settled
        for device in [a, b] { let n = try await device.sync.send(); XCTAssertEqual(n, 0) }
    }

    /// Both write at the same moment, so that neither sees the other's: the one written over notices.
    func testAStateWrittenOverIsKeptByItsDevice() async throws {
        let (a, b, asset) = try await two()
        try await a.library.edit(1, ["ev": 1], at: .now - 60)
        try await a.sync.send(); try await a.sync.tell()
        let key = SyncRecord.key(.develop)
        let foreign = SyncRecord(id: "B:1", from: [], device: "B's iPad", time: .now, engine: "0.24.0", payload: #"{"settings":{"ev":9},"versions":[]}"#)
        try await immich.setMetadata(asset, try foreign.items(key))
        try await a.sync.fetch([asset])
        let (settings, versions) = (await a.library.settings(1), await a.library.versions(1))
        XCTAssertEqual(settings, ["ev": 9])
        XCTAssertEqual(versions.array.map { $0["settings"] }, [["ev": 1]])
        _ = b
    }

    func testNothingIsTakenUnderTheFingerAndItComesLater() async throws {
        let (a, b, _) = try await two()
        try await a.library.edit(1, ["ev": 1])
        try await a.sync.send(); try await a.sync.tell()
        await b.library.drag(true)
        try await b.sync.poll()
        let during = await b.library.settings(7)
        XCTAssertEqual(during, .null)
        await b.library.drag(false)
        try await b.sync.poll()
        let after = await b.library.settings(7)
        XCTAssertEqual(after, ["ev": 1])
    }

    func testAnOlderAppShowsNewerEditsButDoesNotWriteOverThem() async throws {
        let (a, b, asset) = try await two(engine: "0.9.2")
        await b.library.forget("glow")
        try await a.library.edit(1, ["ev": 1, "glow": 3])
        try await a.sync.send(); try await a.sync.tell()
        try await b.sync.poll()
        let news = await b.sync.takeNews()
        XCTAssertTrue(news.contains(.needsUpdate(photo: 7, version: "0.24.0")), "\(news)")
        try await b.library.edit(7, ["ev": 5])
        let sent = try await b.sync.send()
        XCTAssertEqual(sent, 0)
        let record = SyncRecord(SyncRecord.key(.develop), in: try await immich.metadata(asset))
        XCTAssertEqual(record?.writer, "A")
    }

    func testAnOlderAppGoesOnWithEditsItKnowsAllOf() async throws {
        let (a, b, _) = try await two(engine: "0.9.2")
        await b.library.forget("glow")
        // (a setting it does not know, but nobody used it)
        try await a.library.edit(1, ["ev": 1, "glow": 0])
        try await a.sync.send(); try await a.sync.tell()
        try await b.sync.poll()
        try await b.library.edit(7, ["ev": 5])
        try await b.sync.send(); try await b.sync.tell()
        try await a.sync.poll()
        let there = await a.library.settings(1)
        XCTAssertEqual(there, ["ev": 5])
    }

    func testACopyAndItsEndTravel() async throws {
        let (a, b, _) = try await two()
        await a.library.add(SyncEntry(id: 20, copyOf: 1, copyName: "Black and White"))
        try await a.library.edit(20, ["mono": true])
        try await a.library.give(20, ["rating": 2, "texts": [:]])
        try await a.sync.send(); try await a.sync.tell()
        try await b.sync.poll()
        let copies = await b.library.photos().filter { $0.copyOf == 7 }
        XCTAssertEqual(copies.map(\.copyName), ["Black and White"])
        let settings = await b.library.settings(copies[0].id)
        XCTAssertEqual(settings, ["mono": true])
        try await b.sync.poll(everything: true)
        let still = await b.library.photos().count
        XCTAssertEqual(still, 2, "not a second time")

        await b.library.remove(copies[0].id)
        try await b.sync.send(); try await b.sync.tell()
        try await a.sync.poll()
        let left = await a.library.photos().filter { $0.copyOf != nil }
        XCTAssertEqual(left, [])
    }

    func testALostConnectionSendsLaterAndNothingTwice() async throws {
        let (a, b, _) = try await two()
        try await a.library.edit(1, ["ev": 1])
        server.fail("PUT /assets/", .hangUp)
        do { try await a.sync.send(); XCTFail("must fail") } catch let error as ImmichError { XCTAssertTrue(error.passes, "\(error)") }
        let n = try await a.sync.send()
        XCTAssertEqual(n, 1)
        try await a.sync.tell()
        try await b.sync.poll()
        let (settings, versions) = (await b.library.settings(7), await b.library.versions(7))
        XCTAssertEqual(settings, ["ev": 1])
        XCTAssertEqual(versions, [])
    }

    func testAfterMoreChangesThanTheBoardHoldsEveryPhotoIsLookedAt() async throws {
        var links: [UInt64: String] = [:]
        for i in 1...4 { links[UInt64(i)] = try await immich.uploadNow(Data("p\(i)".utf8), name: "\(i).dng") }
        let a = try await device("A", PlainLibrary(photos: Array(links.keys)), linked: links)
        let b = try await device("B", PlainLibrary(photos: Array(links.keys)), linked: links)
        try await b.sync.poll()
        try await a.library.edit(1, ["ev": 1])
        try await a.sync.send(); try await a.sync.tell()
        // the board has forgotten that change
        let board = server.read { $0.named("LightCraft-sync.png")[0].id }
        server.change {
            let key = SyncRecord.prefix + "device.A"
            var note = $0.assets[board]!.metadata[key] as! [String: Any]
            (note["changes"], note["complete"], note["count"]) = ([:], 400, 400)
            $0.assets[board]!.metadata[key] = note
        }
        try await b.sync.poll()
        let settings = await b.library.settings(1)
        XCTAssertEqual(settings, ["ev": 1])
    }

    func testABoardThatSomebodyDeletedIsMadeAgainAndTheListOfPhotosIsShared() async throws {
        let (a, b, asset) = try await two()
        try await a.sync.poll()
        try await a.sync.list()
        let known = try await b.sync.listed()
        XCTAssertEqual(known, [asset])
        XCTAssertEqual(server.read { $0.named("LightCraft-sync.png").first?.asset.visibility }, "archive")
        server.change { state in for id in state.named("LightCraft-sync.png").map(\.id) { state.assets[id] = nil } }
        try await a.library.edit(1, ["ev": 1])
        try await a.sync.send(); try await a.sync.tell()
        try await b.sync.poll()
        let settings = await b.library.settings(7)
        XCTAssertEqual(settings, ["ev": 1])
    }

    func testOnePhotoThatFailsDoesNotHoldUpTheOthers() async throws {
        var links: [UInt64: String] = [:]
        for i in 1...4 { links[UInt64(i)] = try await immich.uploadNow(Data("p\(i)".utf8), name: "\(i).dng") }
        let a = try await device("A", PlainLibrary(photos: Array(links.keys)), linked: links), b = try await device("B", PlainLibrary(photos: Array(links.keys)), linked: links)
        try await b.sync.poll()
        for i in 1...4 { try await a.library.edit(UInt64(i), ["ev": 1]) }
        server.fail("PUT /assets/\(links[1]!)/metadata", .status(500, "no"))
        try await a.sync.send(); try await a.sync.tell()
        let troubles = await a.sync.troubles
        XCTAssertEqual(Array(troubles.keys), [links[1]!])
        server.fail("GET /assets/\(links[2]!)/metadata", .status(500, "no"))
        try await b.sync.poll()
        for i in [3, 4] as [UInt64] { let settings = await b.library.settings(i); XCTAssertEqual(settings, ["ev": 1]) }

        // both come later, also after the app was closed in between
        await a.sync.retry()
        try await a.sync.send([]); try await a.sync.tell()
        let again = EditSync(library: b.library, store: b.store, me: .init(id: "B", name: "B", kind: "iPad"), server: immich)
        try await again.poll()
        for i in [1, 2] as [UInt64] { let settings = await b.library.settings(i); XCTAssertEqual(settings, ["ev": 1]) }
        let left = await a.sync.troubles
        XCTAssertTrue(left.isEmpty)
    }

    func testAnEditThatWaitedForAFingerOutlivesTheApp() async throws {
        let (a, b, _) = try await two()
        try await b.sync.poll()
        try await a.library.edit(1, ["ev": 1])
        try await a.sync.send(); try await a.sync.tell()
        await b.library.drag(true)
        try await b.sync.poll()
        await b.library.drag(false)
        let again = EditSync(library: b.library, store: b.store, me: .init(id: "B", name: "B", kind: "iPad"), server: immich)
        try await again.poll()
        let settings = await b.library.settings(7)
        XCTAssertEqual(settings, ["ev": 1])
    }

    func testTwoThatReadTheSamePhotoMakeItsCopyOnce() async throws {
        let (a, b, asset) = try await two()
        await a.library.add(SyncEntry(id: 3, copyOf: 1, copyName: "Warm"))
        try await a.sync.send(); try await a.sync.tell()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<4 { group.addTask { try await b.sync.fetch([asset]) } }
            group.addTask { try await b.sync.poll() }
            try await group.waitForAll()
        }
        let copies = await b.library.photos().count { $0.copyOf == 7 }
        XCTAssertEqual(copies, 1)
    }

    func testAPhotoDeletedHereTakesItsCopiesWithItOnlyHere() async throws {
        let (a, b, asset) = try await two()
        await a.library.add(SyncEntry(id: 3, copyOf: 1, copyName: "Warm"))
        try await a.sync.send(); try await a.sync.tell()
        try await b.sync.poll()
        // deleted with its copy, then got again: another number, the same copy
        for photo in await b.library.photos() { await b.library.remove(photo.id) }
        try await b.sync.deletedHere(7)
        try await b.sync.send(); try await b.sync.tell(); try await a.sync.poll()
        let onA = await a.library.photos().count { $0.copyOf == 1 }
        XCTAssertEqual(onA, 1)
        await b.library.add(SyncEntry(id: 20))
        try await b.sync.link(20, to: asset)
        try await b.sync.fetch([asset])
        let onB = await b.library.photos().filter { $0.copyOf == 20 }.map(\.copyName)
        XCTAssertEqual(onB, ["Warm"])
    }

    func testALargeAccountIsReadInWholeAndTheListsSayWhatIsAnExport() async throws {
        server.change { state in for i in 0..<2500 { state.assets["id-\(i)"] = .init(name: "\(i).jpg", data: Data("\(i)".utf8), isTrashed: i == 7) } }
        let all = try await immich.all()
        XCTAssertEqual(all.count, 2500)
        XCTAssertEqual(all.filter(\.isTrashed).map(\.id), ["id-7"])
        XCTAssertEqual(all.first { $0.id == "id-1" }?.sha1, Data("1".utf8).sha1)
        let (a, b, asset) = try await two(), export = UUID().uuidString.lowercased()
        try await a.sync.list(exports: [export])
        var index = try await b.sync.index()
        XCTAssertEqual(index.photos, [asset]); XCTAssertEqual(index.exports, [export])
        // somebody deletes that picture: the device writes it again
        server.change { state in for id in state.named("LightCraft-index.png").map(\.id) { state.assets[id] = nil } }
        _ = try await a.sync.index()
        try await a.sync.list(exports: [export])
        index = try await b.sync.index()
        XCTAssertEqual(index.photos, [asset])
    }

    // MARK: Values and files

    func testALargeEditIsSplitAndAHalfWrittenOneIsNotRead() throws {
        let noise = (0..<20_000).map { _ in String(UInt32.random(in: 0...UInt32.max), radix: 36) }.joined()
        let record = SyncRecord(id: "A:5", from: ["A:4"], device: "x", time: Date(timeIntervalSince1970: 1000), engine: "1", payload: noise)
        let items = try record.items("k", largest: 10_000)
        XCTAssertGreaterThan(items.count, 3)
        let all = Dictionary(uniqueKeysWithValues: items.map { ($0.key, $0.value) })
        XCTAssertEqual(SyncRecord("k", in: all), record)
        // the next state, cut off before its last value: the one before still counts
        var next = record
        (next.id, next.payload) = ("A:6", String(noise.reversed()))
        let mixed = try all.merging(next.items("k", largest: 10_000).dropLast().map { ($0.key, $0.value) }) { $1 }
        XCTAssertEqual(SyncRecord("k", in: mixed), record)
        XCTAssertNil(SyncRecord("k", in: all.filter { !$0.key.hasSuffix(".1") }))
    }

    func testAnUploadArrivesWithItsSidecarAndTheServersAnswersAreTold() async throws {
        let file = folder.appending(path: "p.dng"), data = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: file)
        let upload = try immich.upload(file, name: "p \"1\".dng", sha1: try file.sha1(), taken: .now, sidecar: Data("<x/>".utf8), body: folder.appending(path: "body"))
        let (answer, response) = try await URLSession.shared.upload(for: upload.request, fromFile: upload.body)
        let id = try Immich.uploaded(answer, (response as! HTTPURLResponse).statusCode)
        XCTAssertEqual(server.read { $0.assets[id]?.data }, data)
        XCTAssertEqual(server.read { $0.assets[id]?.sidecar }, Data("<x/>".utf8))
        let known = try await immich.known([("a", data.sha1), ("b", Data("no".utf8).sha1)])
        XCTAssertEqual(known, ["a": .init(id: id, isTrashed: false)])
        let back = folder.appending(path: "back.dng")
        try await immich.download(id, to: back)
        XCTAssertEqual(try Data(contentsOf: back), data)

        server.change { $0.rights = ["asset.read"] }
        do { _ = try await immich.uploadNow(Data("z".utf8), name: "z"); XCTFail("must fail") } catch { XCTAssertEqual(error as? ImmichError, .missingRight("asset.upload")) }
        let missing = try await immich.missingRights(["asset.read", "asset.copy"])
        XCTAssertEqual(missing, ["asset.copy"])
        do { _ = try await Immich(address: server.address, key: "old")!.albums(); XCTFail("must fail") } catch { XCTAssertEqual(error as? ImmichError, .keyRejected) }
    }

    // MARK: Signing in

    private var signIn: ImmichSignIn { ImmichSignIn(server: Immich(address: server.address, key: "")!) }

    /// What the sign-in page sends the person back to.
    private func answer(_ visit: ImmichSignIn.Visit) async throws -> URL {
        let page = String(decoding: try await URLSession.shared.data(from: visit.page).0, as: UTF8.self)
        return try XCTUnwrap(URL(string: String(page.split(separator: "'").first { $0.hasPrefix("app.immich:") } ?? "")))
    }

    func testASignInMakesAKeyWithFewRightsAndEnds() async throws {
        let ways = try await signIn.ways()
        XCTAssertEqual(ways, .init(browser: true, password: true))
        let kept = Box()
        func once(_ old: String?) async throws -> ImmichSignIn.Made {
            let visit = try await signIn.visit(), session = try await signIn.finish(visit, answer(visit))
            return try await signIn.makeKey(session, name: ImmichSignIn.name("Test"), rights: Immich.linkRights, replacing: old) { kept.text = $0 }
        }
        let first = try await once(nil), firstKey = kept.text
        XCTAssertFalse(first.isLeftOpen)
        XCTAssertEqual(server.read { $0.sessions }, [], "signed out")
        XCTAssertEqual(server.read { $0.keys[firstKey]?.rights }, Immich.linkRights)
        let own = Immich(address: server.address, key: firstKey)!
        let missing = try await own.missingRights(Immich.rights)
        XCTAssertFalse(missing.isEmpty, "it can do no more than was asked")
        do { _ = try await own.makeAlbum("No"); XCTFail("must fail") } catch { XCTAssertEqual(error as? ImmichError, .missingRight("album.create")) }

        let second = try await once(first.id)
        XCTAssertEqual(server.read { $0.keys.values.map(\.id) }, [second.id], "the new key takes the place of the old one")
        XCTAssertNotEqual(kept.text, firstKey)
    }

    func testASignInThatGoesWrongLeavesNothingBehind() async throws {
        // an answer to another visit, and one that says no
        let visit = try await signIn.visit(), other = try await signIn.visit(), wrong = try await answer(other)
        do { _ = try await signIn.finish(visit, wrong); XCTFail("must fail") } catch { XCTAssertEqual(error as? ImmichSignIn.Problem, .strangeAnswer) }
        let no = try XCTUnwrap(URL(string: "app.immich:///oauth-callback?error=access_denied&error_description=Not%20you&state=\(visit.state)"))
        do { _ = try await signIn.finish(visit, no); XCTFail("must fail") } catch { XCTAssertEqual(error as? ImmichSignIn.Problem, .refused("Not you")) }
        do { _ = try await signIn.logIn(email: "anna@example.com", password: "wrong"); XCTFail("must fail") } catch { XCTAssertEqual(error as? ImmichSignIn.Problem, .wrongPassword) }

        // the key can't be kept: it goes again, the one from before stays
        let keep = Box()
        let first = try await signIn.makeKey(signIn.logIn(email: "anna@example.com ", password: "right"), name: "a", rights: ["asset.read"], replacing: nil) { keep.text = $0 }
        do {
            _ = try await signIn.makeKey(signIn.logIn(email: "anna@example.com", password: "right"), name: "b", rights: ["asset.read"], replacing: first.id) { _ in throw CocoaError(.fileWriteUnknown) }
            XCTFail("must fail")
        } catch { XCTAssertEqual((error as? CocoaError)?.code, .fileWriteUnknown) }
        XCTAssertEqual(server.read { $0.keys.values.map(\.id) }, [first.id])

        // no key is made
        server.fail("POST /api-keys", .status(500, "Broken"), times: 1)
        do { _ = try await signIn.makeKey(signIn.logIn(email: "anna@example.com", password: "right"), name: "c", rights: ["asset.read"], replacing: first.id) { _ in XCTFail("no key") }; XCTFail("must fail") } catch {}
        XCTAssertEqual(server.read { $0.keys.values.map(\.id) }, [first.id])
        XCTAssertEqual(server.read { $0.sessions }, [], "signed out each time")

        // the server is gone when it comes to signing out: the key is good, and it is said
        server.fail("POST /auth/logout", .hangUp, times: 9)
        let last = try await signIn.makeKey(signIn.logIn(email: "anna@example.com", password: "right"), name: "d", rights: ["asset.read"], replacing: first.id) { _ in }
        XCTAssertTrue(last.isLeftOpen)
        XCTAssertEqual(server.read { $0.keys.values.map(\.id) }, [last.id])
    }

    func testAnAddressIsFoundHoweverItIsTyped() async throws {
        let bare = server.address.replacing("http://", with: "")
        for typed in [server.address, bare, " \(bare)/ ", "\(server.address)/api/"] {
            let found = try await ImmichSignIn.find(typed)
            XCTAssertEqual(found, server.address, typed)
        }
        do { _ = try await ImmichSignIn.find("  "); XCTFail("must fail") } catch {}
    }

    func testTheStoreKeepsWhatWasSetAndNothingOfAFailedChange() throws {
        let file = folder.appending(path: "s.db")
        do {
            let store = try SyncStore(file)
            try store.set("a", "1", ["x": 1.5])
            try? store.together {
                try store.set("a", "2", ["x": 2.5])
                throw CocoaError(.fileWriteOutOfSpace)
            }
        }
        let store = try SyncStore(file)
        XCTAssertEqual(store.all("a", as: [String: Double].self), ["1": ["x": 1.5]])
        try store.remove("a", "1")
        XCTAssertNil(store.get("a", "1", as: [String: Double].self))
    }
}
