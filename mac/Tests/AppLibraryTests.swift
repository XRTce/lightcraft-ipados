import AppKit
import Testing
@testable import LightCraftLink

final class Bench {
    nonisolated static let app: URL? = {
        let url = URL(filePath: ProcessInfo.processInfo.environment["LIGHTCRAFT_APP"] ?? "/Applications/LightCraft.app")
        return FileManager.default.fileExists(atPath: url.appending(path: "Contents/MacOS/lightcraft-cli").path(percentEncoded: false)) ? url : nil
    }()
    let home = URL.temporaryDirectory.appending(path: "Link \(UUID().uuidString)")
    let process = Process(), port = Int.random(in: 20_000..<40_000), driver: AppDriver, server: StandInImmich

    init() async throws {
        for name in ["Library", "Config", "Photos", "Got"] { try FileManager.default.createDirectory(at: home.appending(path: name), withIntermediateDirectories: true) }
        server = try StandInImmich()
        let app = try #require(Self.app)
        process.executableURL = app.appending(path: "Contents/MacOS/LightCraft")
        process.arguments = ["--library", home.appending(path: "Library").path(percentEncoded: false), "--no-demo", "--no-update-check", "--control", "\(port)"]
        process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("DYLD") && !$0.key.hasPrefix("XC") }
            .merging(["LIGHTCRAFT_CONFIG_DIR": home.appending(path: "Config").path(percentEncoded: false)]) { $1 }
        (process.standardOutput, process.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice)
        try process.run()
        driver = AppDriver(app: app, port: port)
        for _ in 0..<100 { if (try? await driver.run("library.state")) != nil { return }; try await Task.sleep(for: .milliseconds(200)) }
        throw AppDriver.Failure.closed
    }

    func end() {
        driver.close()
        process.terminate()
        server.stop()
        try? FileManager.default.removeItem(at: home)
    }

    func photo(_ name: String, hue: Double) throws -> URL {
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 400, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        NSColor(hue: hue, saturation: 0.6, brightness: 0.8, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 600, height: 400).fill()
        let file = home.appending(path: "Photos/\(name).jpg")
        try image.representation(using: .jpeg, properties: [:])!.write(to: file)
        return file
    }

    func add(_ file: URL) async throws -> UInt64 {
        let done = try await driver.run("library.import", ["paths": [.string(file.path(percentEncoded: false))], "mode": "add"])
        return UInt64(try #require(done["imported"].array.first?.double))
    }

    func model() -> LinkModel {
        var settings = LinkModel.Settings()
        (settings.address, settings.folder, settings.name) = (server.address, home.appending(path: "Got").path(percentEncoded: false), "Mac")
        return LinkModel(app: driver, home: home.appending(path: "Lists"), settings: settings, key: "test-key", id: "mac")
    }

    /// Another device, whose library is a few lines of JSON.
    func pad(_ photos: [UInt64: String]) async throws -> (Pad, EditSync) {
        let pad = Pad(photos: Array(photos.keys))
        let sync = EditSync(library: pad, store: try SyncStore(home.appending(path: "pad.db")), me: .init(id: "pad", name: "iPad", kind: "iPad"), server: try #require(Immich(address: server.address, key: "test-key")))
        for (id, asset) in photos { try await sync.link(id, to: asset) }
        return (pad, sync)
    }
}

actor Pad: SyncLibrary {
    nonisolated let engineVersion = "99.0.0"
    let ids: [UInt64]
    var texts: [String: String] = [:]
    init(photos: [UInt64]) { ids = photos }
    func set(_ id: UInt64, _ part: SyncPart, _ value: JSON) { texts["\(id).\(part.rawValue)"] = value.text }
    func value(_ id: UInt64, _ part: SyncPart) -> JSON { texts["\(id).\(part.rawValue)"].flatMap { try? JSONDecoder().decode(JSON.self, from: Data($0.utf8)) } ?? .null }
    func photos() -> [SyncEntry] { ids.map { SyncEntry(id: $0) } }
    func stamps(_ photos: [UInt64]) -> [UInt64: [SyncPart: UInt64]] {
        Dictionary(uniqueKeysWithValues: photos.map { id in (id, Dictionary(uniqueKeysWithValues: SyncPart.allCases.map { ($0, texts["\(id).\($0.rawValue)"] == nil ? 0 : AppLibrary.stamp(value(id, $0))) })) })
    }
    func payload(_ photo: UInt64, _ part: SyncPart) -> String? { texts["\(photo).\(part.rawValue)"] ?? (part == .develop ? #"{"settings":{},"versions":[]}"# : #"{"texts":{}}"#) }
    private var defaults: String?
    func start(_ settings: JSON) throws { defaults = String(decoding: try JSONEncoder().encode(settings), as: UTF8.self) }
    func defaults(for photo: UInt64) -> String? { defaults }
    func edited(_ photo: UInt64) -> Date? { nil }
    func take(_ payload: String, _ part: SyncPart, for photo: UInt64, label: String) -> Bool { texts["\(photo).\(part.rawValue)"] = payload; return true }
    func makeCopy(of photo: UInt64, name: String) -> UInt64 { 0 }
    func deleteCopy(_ photo: UInt64) {}

    // Presets, albums and brackets, as the iPad's library gives and takes them.
    var presets: [JSON] = [], albums: [JSON] = [], brackets: JSON = ["sets": [], "out": []]
    private var last = 100
    func shelf() -> JSON { ["presets": .array(presets), "albums": .array(albums), "brackets": brackets] }
    func setShelf(presets: [JSON], albums: [JSON], brackets: JSON) { (self.presets, self.albums, self.brackets) = (presets, albums, brackets) }
    func album(_ name: String) -> JSON { albums.first { $0["name"].string == name } ?? .null }
    func take(_ changes: [JSON], label: String) -> (made: [JSON], shelf: JSON) {
        func put(_ list: inout [JSON], _ change: JSON, _ new: JSON, keeps: [String]) -> JSON {
            guard case .object(var one) = change else { return .null }
            one["op"] = nil
            let at = list.firstIndex { $0["id"] == change["id"] }
            if let at { for key in keeps { one[key] = list[at][key] }; list[at] = .object(one) } else { one["id"] = new; for key in keeps { one[key] = [] }; list.append(.object(one)) }
            return one["id"]!
        }
        let made = changes.map { change -> JSON in
            last += 1
            switch change["op"].string {
            case "preset": return put(&presets, change, .string("pad-\(last)"), keeps: [])
            case "album": return put(&albums, change, JSON(last), keeps: ["photos", "order"])
            case "noPreset": presets.removeAll { $0["id"] == change["id"] }
            case "noAlbum": albums.removeAll { $0["id"] == change["id"] }
            case "brackets": brackets = change["edits"]
            case "members":
                guard let at = albums.firstIndex(where: { $0["id"] == change["id"] }), case .object(var one) = albums[at] else { return .null }
                one["photos"] = .array(one["photos"]!.array.filter { !change["remove"].array.contains($0) } + change["add"].array)
                albums[at] = .object(one)
            default: break
            }
            return change["id"]
        }
        return (made, shelf())
    }
}

/// With the real LightCraft for the Mac, on a library and settings made for the test, and a server in memory. Nothing of the person's
/// is touched. Without the app (`LIGHTCRAFT_APP`) there is nothing to test against.
@Suite(.serialized, .enabled(if: Bench.app != nil))
struct AppLibraryTests {
    @Test func theRemoteControlsTheAppOnTheMac() async throws {
        let bench = try await Bench()
        defer { bench.end() }
        let driver = bench.driver
        for i in 0..<3 { _ = try await bench.add(try bench.photo("p\(i)", hue: Double(i) / 5)) }
        try await driver.run("library.select", ["ids": []])
        let remote = MacRemote(app: driver)
        var state: LinkRemote?, pictures: [Data] = []
        remote.send = { new, picture, _ in state = new; if let picture { pictures.append(picture) } }
        func ask(_ asks: LinkAsk...) async { remote.take(asks, from: "phone"); await remote.settle() }
        func size(_ picture: Data?) -> Int { picture.flatMap(NSBitmapImageRep.init(data:)).map { max($0.pixelsWide, $0.pixelsHigh) } ?? 0 }

        await ask(LinkAsk(LinkAsk.rate, nil, 3))
        #expect(state == nil, "someone who does not watch")
        await ask(LinkAsk(LinkAsk.watch, nil, 300))
        #expect(state != nil && state?.name == nil && pictures.isEmpty)
        await ask(LinkAsk(LinkAsk.open))
        let first = try #require(state?.name)
        #expect((1...300).contains(size(pictures.last)))
        #expect(state?.sliders.contains { $0.id == "light.exposure" && $0.value == 0 } == true)
        #expect(state?.sliders.contains { $0.id == "wb.tempRel" && $0.value == 0 } == true, "not a raw")

        await ask(LinkAsk(LinkAsk.rate, nil, 3), LinkAsk(LinkAsk.flag, "pick"), LinkAsk(LinkAsk.label, "blue"))
        #expect(state?.rating == 3 && state?.flag == "pick" && state?.label == "blue")

        // a slider that is held is one step to undo, and what it does is seen
        let before = pictures.last
        await ask(LinkAsk(LinkAsk.hold), LinkAsk(LinkAsk.set, "light.exposure", 0.5))
        await ask(LinkAsk(LinkAsk.set, "light.exposure", 1), LinkAsk(LinkAsk.set, "light.exposure", 1.5))
        await ask(LinkAsk(LinkAsk.letGo))
        func value(_ id: String) -> Double? { state?.sliders.first { $0.id == id }?.value }
        #expect(value("light.exposure") == 1.5 && state?.canUndo == true)
        #expect(pictures.last != before)
        await ask(LinkAsk(LinkAsk.undo))
        #expect(value("light.exposure") == 0 && state?.canRedo == true)
        await ask(LinkAsk(LinkAsk.set, "wb.tempRel", 40))
        #expect(value("wb.tempRel") == 40)
        await ask(LinkAsk(LinkAsk.reset, "wb.tempRel"))
        #expect(value("wb.tempRel") == 0)

        await ask(LinkAsk(LinkAsk.step, nil, 1))
        #expect(state?.name != first)
        await ask(LinkAsk(LinkAsk.step, nil, -1))
        #expect(state?.name == first && state?.rating == 3)

        remote.isAllowed = false
        await ask(LinkAsk(LinkAsk.rate, nil, 5))
        #expect(state?.rating == 3 && state?.isAllowed == false)
        remote.keep([])
        #expect(remote.watchers.isEmpty)
    }

    @Test func presetsAndAlbumsGoBothWays() async throws {
        let bench = try await Bench()
        defer { bench.end() }
        let immich = try #require(Immich(address: bench.server.address, key: "test-key")), driver = bench.driver
        var ids: [UInt64] = [], pads: [UInt64: String] = [:]
        for i in 0..<3 {
            let file = try bench.photo("p\(i)", hue: Double(i) / 5)
            ids.append(try await bench.add(file))
            pads[UInt64(i + 1)] = try await immich.uploadNow(try Data(contentsOf: file), name: "p\(i).jpg")
        }
        func own(_ index: Int) -> JSON { JSON(Int(ids[index])) }
        let model = bench.model(), (pad, sync) = try await bench.pad(pads)
        func hear() async throws { try await sync.poll(); try await sync.syncShelf(isChanged: true); try await sync.tell() }

        // here: a preset, and an album in a folder
        try await driver.run("library.select", ["ids": [own(0)]])
        try await driver.run("develop.set", ["control": "light.exposure", "value": 0.7])
        let preset = try await driver.run("preset.create", ["name": "Warm", "group": "Mine", "groups": ["light"]])["id"]
        try await driver.run("album.toggleTarget", ["ids": [own(2)]])
        let folder = try await driver.run("album.create", ["name": "2026", "folder": true])["id"], sea = try await driver.run("album.create", ["name": "Sea", "parent": folder, "ids": [own(0), own(1)]])["id"]
        try await model.round()
        try await hear()
        let there = await pad.presets.first ?? .null
        #expect(there["name"].string == "Warm" && there["group"].string == "Mine" && there["settings"]["light"]["exposure"].double == 0.7)
        #expect(await pad.albums.compactMap { $0["name"].string }.sorted() == ["2026", "Sea"], "not the Quick Collection")
        #expect(await pad.album("Sea")["photos"] == [1, 2])
        #expect(await pad.album("Sea")["parent"] == pad.album("2026")["id"])

        // there: all of it changed, with an order and a bracket that this Mac has no place for
        guard case .object(var changed) = there, case .object(var album) = await pad.album("Sea"), case .object(var light) = there["settings"]["light"], case .object(var settings) = there["settings"] else { throw AppDriver.Failure.closed }
        light["exposure"] = -0.4
        settings["light"] = .object(light)
        (changed["name"], changed["settings"], changed["favorite"]) = ("Golden", .object(settings), true)
        (album["name"], album["parent"], album["photos"], album["order"], album["place"]) = ("Coast", .null, [3, 2], [3, 2], 7)
        let smart: JSON = ["id": 50, "name": "Best", "folder": false, "parent": .null, "photos": [], "rules": ["ruleSet": ["match": "all", "rules": [["field": "album", "op": "is", "value": album["id"]!]]]]]
        await pad.setShelf(presets: [.object(changed)], albums: [.object(album), smart], brackets: ["sets": [[1, 2]], "out": []])
        try await hear()
        try await driver.run("library.select", ["ids": []])
        try await model.round()
        let presets = try await driver.run("presets.list").array.filter { $0["builtin"].bool != true }
        #expect(presets.count == 1 && presets.first?["name"].string == "Golden" && presets.first?["favorite"].bool == true && presets.first?["id"] == preset)
        let library = AppLibrary(app: driver, store: try SyncStore(bench.home.appending(path: "look.db"))), shelf = try await library.shelf()
        #expect(shelf["presets"].array.first?["settings"]["light"]["exposure"].double == -0.4)
        func here(_ name: String, _ shelf: JSON) -> JSON { shelf["albums"].array.first { $0["name"].string == name } ?? .null }
        #expect(shelf["albums"].array.compactMap { $0["name"].string }.sorted() == ["Best", "Coast"])
        #expect(here("Coast", shelf)["id"] == sea && here("Coast", shelf)["photos"].array.compactMap(\.double).sorted() == [Double(ids[1]), Double(ids[2])])
        #expect(here("Best", shelf)["rules"]["ruleSet"]["rules"].array.first?["value"] == sea)
        #expect(try await driver.run("library.state")["selection"]["ids"].array.isEmpty)

        // a change here keeps what this Mac can't show
        try await driver.run("album.rename", ["id": sea, "name": "Shore"])
        try await driver.run("preset.delete", ["id": preset])
        try await model.round()
        try await hear()
        #expect(await pad.album("Shore")["place"].double == 7)
        #expect(await pad.brackets["sets"] == [[1, 2]])
        #expect(await pad.presets.isEmpty)
        let before = bench.server.read { $0.assets.count }
        for _ in 0..<2 { try await model.round(); try await hear() }
        #expect(await pad.albums.count == 2)
        #expect(bench.server.read { $0.assets.count } == before)
    }

    @Test func aPortThatAnswersIsFound() throws {
        let port = try AppDriver.freePort()
        #expect(port > 1024 && !AppDriver.answers(port), "nobody is there yet")
    }

    @Test func editsVersionsAndTextsGoBothWays() async throws {
        let bench = try await Bench()
        defer { bench.end() }
        let file = try bench.photo("one", hue: 0.1), other = try await bench.add(try bench.photo("other", hue: 0.5)), id = try await bench.add(file)
        try await bench.driver.run("library.select", ["ids": [JSON(Int(other))]])
        let immich = try #require(Immich(address: bench.server.address, key: "test-key"))
        let asset = try await immich.uploadNow(try Data(contentsOf: file), name: "one.jpg")
        let model = bench.model(), (pad, sync) = try await bench.pad([5: asset])
        try await model.round()
        #expect(model.linked == 1, "found by its checksum")

        // from the iPad, by a newer LightCraft
        let full = try await bench.driver.run("develop.get", ["id": JSON(Int(id))])
        // (an iPad says which settings an edit uses: LightCraft 0.24 does not list all it has)
        try await pad.start(full)
        func edited(_ exposure: Double) -> JSON {
            guard case .object(var all) = full, case .object(var light) = full["light"] else { return .null }
            light["exposure"] = .number(exposure)
            all["light"] = .object(light)
            return .object(all)
        }
        await pad.set(5, .develop, ["settings": edited(1.5), "versions": [["name": "Dark", "created": "2026-01-01T10:00:00", "settings": edited(-2)]]])
        await pad.set(5, .info, ["rating": 4, "flag": "pick", "label": "red", "texts": ["title": "Lake", "keywords": ["water"], "gps": [47.5, 11.25], "country_code": "DE"]])
        try await sync.send()
        try await sync.tell()
        try await model.round()
        let now = try await bench.driver.run("photo.inspect", ["id": JSON(Int(id))])
        #expect(now["develop"]["light"]["exposure"].double == 1.5 && now["rating"].double == 4 && now["label"].string == "red" && now["meta"]["title"].string == "Lake")
        #expect(now["versions"].array.first?["settings"]["light"]["exposure"].double == -2)
        #expect(try await bench.driver.run("library.state")["selection"]["active"].double == Double(other), "the person's selection stays")

        // nothing comes back by itself
        let before = try await immich.metadata(asset)
        try await model.round()
        #expect(try await immich.metadata(asset) == before)

        // and back: this Mac shows all of it, so it may write although its LightCraft is older
        // (chosen and edited at once, between two looks)
        try await bench.driver.run("library.select", ["ids": [JSON(Int(id))]])
        try await bench.driver.run("develop.set", ["control": "light.contrast", "value": 30])
        try await bench.driver.run("photo.rate", ["ids": [JSON(Int(id))], "rating": 2])
        try await model.round()
        try await sync.poll()
        let there = await pad.value(5, .develop), info = await pad.value(5, .info)
        #expect(there["settings"]["light"]["contrast"].double == 30 && there["settings"]["light"]["exposure"].double == 1.5)
        #expect(there["versions"].array.first?["created"].string == "2026-01-01T10:00:00")
        #expect(info["rating"].double == 2 && info["texts"]["country_code"].string == "DE" && info["texts"]["title"].string == "Lake")
    }

    @Test func theMacGoesAlongFromPhotoToPhoto() async throws {
        let bench = try await Bench()
        defer { bench.end() }
        let immich = try #require(Immich(address: bench.server.address, key: "test-key"))
        var here: [UInt64] = [], assets: [String] = []
        for n in 0..<3 {
            let file = try bench.photo("p\(n)", hue: Double(n) / 4)
            here.append(try await bench.add(file))
            assets.append(try await immich.uploadNow(try Data(contentsOf: file), name: "p\(n).jpg"))
        }
        let model = bench.model()
        try await model.round()
        func active() async throws -> UInt64? { try await bench.driver.run("library.state")["selection"]["active"].double.map(UInt64.init) }
        for (n, pause) in [(0, 0.0), (1, 0.3), (2, 2.5), (1, 2.5)] {
            try await Task.sleep(for: .seconds(pause))
            model.follow(LinkMessage(place: SyncPlace(asset: assets[n], name: "p\(n).jpg", tool: "adjust"), develop: #"{"settings":{},"versions":[]}"#))
            await model.settle()
            #expect(try await active() == here[n])
        }

        // one that is not here yet and takes long to come does not hold up the next
        let late = try await immich.uploadNow(try Data(contentsOf: try bench.photo("late", hue: 0.9)), name: "late.jpg")
        bench.server.change { $0.slowAsset = late }
        model.follow(LinkMessage(place: SyncPlace(asset: late, name: "late.jpg"), develop: #"{"settings":{},"versions":[]}"#))
        for _ in 0..<100 where !bench.server.read({ $0.requests.contains("GET /assets/\(late)/original") }) { try await Task.sleep(for: .milliseconds(50)) }
        let start = ContinuousClock.now
        model.follow(LinkMessage(place: SyncPlace(asset: assets[0], name: "p0.jpg"), develop: #"{"settings":{},"versions":[]}"#))
        await model.settle()
        #expect(try await active() == here[0])
        #expect(ContinuousClock.now - start < .seconds(15), "not only after the other one")
        #expect(model.problem == nil)
    }

    @Test func theMacShowsWhatTheiPadEditsAndDoesNotTakeItForItsOwn() async throws {
        let bench = try await Bench()
        defer { bench.end() }
        let immich = try #require(Immich(address: bench.server.address, key: "test-key"))
        let asset = try await immich.uploadNow(try Data(contentsOf: try bench.photo("two", hue: 0.7)), name: "two.jpg")
        _ = try await bench.add(try bench.photo("other", hue: 0.5))
        let model = bench.model(), (pad, sync) = try await bench.pad([5: asset])
        try await sync.list()
        try await model.round()
        #expect(model.missing == [asset])

        // one that is here under another name, and that Immich said nothing about yet, is not fetched
        let own = try bench.photo("own", hue: 0.3), here = try await bench.add(own)
        bench.server.fail("POST /assets/bulk-upload-check", .status(503, "Busy"))
        try? await model.round()
        let same = try await immich.uploadNow(try Data(contentsOf: own), name: "renamed.jpg")
        #expect(try await model.fetch(same) == here)

        var place = SyncPlace(asset: asset, name: "two.jpg")
        for step in 0...20 { model.follow(LinkMessage(place: place, develop: #"{"settings":{"light":{"exposure":\#(Double(step) / 10)}}}"#, isMoving: step < 20)) }
        await model.settle()
        #expect(model.problem == nil)
        let id = try #require(try await bench.driver.run("library.state")["selection"]["active"].double)
        let now = try await bench.driver.run("photo.inspect", ["id": JSON(Int(id))])
        #expect(now["file_name"].string == "two.jpg" && now["develop"]["light"]["exposure"].double == 2)
        // (LightCraft 0.24 also lists where the photo started)
        #expect(now["history"].array.filter { $0.string != "Import" }.count == 1, "one step, however long the drag")

        (place.x, place.y, place.width, place.height) = (0.5, 0.5, 0.25, 0.25)
        model.follow(LinkMessage(place: place))
        await model.settle()
        let ui = try await bench.driver.tool("ui_inspect")
        #expect(ui["ui"]["view"].string == "detail" && ui["ui"]["zoom"]["percent"].double ?? 0 > 0 && abs((ui["ui"]["pan"].array.first?.double ?? 0) - 0.625) < 0.01)

        try await Task.sleep(for: .seconds(2.1))
        try await model.round()
        let metadata = try await immich.metadata(asset)
        #expect(!metadata.keys.contains { $0.hasSuffix(".develop") }, "the iPad sends its edit itself")
        // (it comes, with a setting this LightCraft does not have: no version for what was one edit, and nothing goes back)
        guard case .object(var settings) = now["develop"] else { return }
        settings["new"] = 1
        try await pad.start(JSON.object(settings))
        await pad.set(5, .develop, ["settings": .object(settings), "versions": []])
        try await sync.send()
        try await sync.tell()
        try await model.round()
        let key = SyncRecord.key(.develop)
        #expect(try await bench.driver.run("photo.inspect", ["id": JSON(Int(id))])["versions"].array.isEmpty)
        #expect(SyncRecord(key, in: try await immich.metadata(asset))?.device == "iPad")

        try await bench.driver.run("develop.set", ["control": "light.contrast", "value": 10])
        try await model.round()
        #expect(SyncRecord(key, in: try await immich.metadata(asset))?.device != "iPad")
    }

    @Test func aSignInGivesTheMacAKeyThatIsEnough() async throws {
        let bench = try await Bench()
        defer { bench.end() }
        let model = LinkModel(app: bench.driver, home: bench.home.appending(path: "Lists"), settings: bench.model().settings, key: nil, id: "mac")
        let signIn = ImmichSignIn(server: try #require(Immich(address: bench.server.address, key: "")))
        for _ in 0..<2 {
            _ = try await model.makeKey(signIn, signIn.logIn(email: "anna@example.com", password: "right"), address: bench.server.address, away: "")
        }
        #expect(bench.server.read { $0.keys.values.map(\.rights) } == [Immich.linkRights], "one key, with few rights")
        #expect(bench.server.read { $0.sessions.isEmpty })
        // everything the helper does works with it
        let photo = try await bench.add(bench.photo("one", hue: 0.3))
        let asset = try await #require(Immich(address: bench.server.address, key: "test-key")).uploadNow(Data(contentsOf: bench.home.appending(path: "Photos/one.jpg")), name: "one.jpg")
        try await model.round()
        try await bench.driver.run("library.select", ["ids": [JSON(Int(photo))]])
        try await bench.driver.run("develop.set", ["control": "light.exposure", "value": 1])
        try await model.round()
        #expect(bench.server.read { $0.assets[asset]?.metadata.keys.contains { $0.hasSuffix(".develop") } } == true)
        #expect(model.problem == nil)
    }

    @Test func wholeLibrariesGoBothWaysWithoutTheOnesThatWereDeleted() async throws {
        let bench = try await Bench()
        defer { bench.end() }
        let immich = try #require(Immich(address: bench.server.address, key: "test-key"))
        let own = try await bench.add(bench.photo("mine", hue: 0.1)), model = bench.model()
        func there(_ name: String, _ hue: Double) async throws -> String { try await immich.uploadNow(Data(contentsOf: bench.photo(name, hue: hue)), name: "\(name).jpg") }
        let phone = try await there("phone", 0.4), trashed = try await there("trashed", 0.5), pad = try await there("pad", 0.6)
        bench.server.change { $0.assets[trashed]?.isTrashed = true }
        let (_, sync) = try await bench.pad([5: pad, 6: UUID().uuidString.lowercased()])
        try await sync.list()

        // (nothing but edits unless it is asked for)
        try await model.round()
        #expect(model.missing == [pad] && model.unsent == 1)
        #expect(bench.server.read { $0.named("mine.jpg").isEmpty })
        (model.settings.getsAll, model.settings.getsForeign, model.settings.sendsAll) = (true, true, true)
        try await model.round()
        try await model.round()
        let names = try await bench.driver.tool("query_photos", ["filter": [:], "limit": 100, "offset": 0])["photos"].array.compactMap { $0["path"].string.map { URL(filePath: $0).lastPathComponent } }.sorted()
        #expect(names == ["mine.jpg", "pad.jpg", "phone.jpg"], "neither the trash, nor what is gone, nor the sync's own pictures")
        #expect(bench.server.read { $0.named("mine.jpg").count } == 1 && model.unsent == 0 && model.missing.isEmpty && model.stuck.isEmpty)

        // deleted on this Mac: it stays there, and does not come back
        let id = try #require(try await AppLibrary(app: bench.driver, store: try SyncStore(bench.home.appending(path: "look.db"))).all().first { $0.path.hasSuffix("phone.jpg") }?.entry.id)
        try await bench.driver.run("photo.delete", ["ids": [JSON(Int(id))]])
        try await model.round()
        try await model.round()
        #expect(model.missing.isEmpty && bench.server.read { $0.assets[phone]?.isTrashed } == false)
        #expect(try await AppLibrary(app: bench.driver, store: try SyncStore(bench.home.appending(path: "look.db"))).all().contains { $0.entry.id == own })
    }

    @Test func aClosedAppIsToldAndFoundAgain() async throws {
        let driver = AppDriver(app: try #require(Bench.app), port: 9)
        defer { driver.close() }
        await #expect(throws: AppDriver.Failure.closed) { try await driver.run("library.state") }
        await #expect(throws: AppDriver.Failure.noApp) { try await AppDriver(app: URL(filePath: "/nowhere")).run("library.state") }
    }
}
