import AppKit
import Observation
import OSLog

/// Keeps the library in LightCraft on this Mac the same as the iPad's, and shows live what is edited there.
@Observable
final class LinkModel {
    struct Settings: Codable, Equatable {
        var address = ""
        var away: String?
        /// Shows the photo the iPad has open.
        var follows = true
        /// Gets every photo that is in Immich, not only those that are opened.
        var getsAll = false
        /// With ``getsAll``: also those other apps put there. (What came later is optional, so that older settings can still be read.)
        var getsForeign: Bool?
        /// Sends the photos of this Mac to Immich, not only their edits.
        var sendsAll: Bool?
        var folder = URL.picturesDirectory.appending(path: "LightCraft Link").path(percentEncoded: false)
        var name = Host.current().localizedName ?? "Mac"
        /// The iPhone may be the remote control of LightCraft here. `nil`, from an earlier version: yes.
        var isControllable: Bool?
    }

    var settings: Settings { didSet { if settings != oldValue { save(); if settings.address != oldValue.address { edits = nil }; (lookedAt, stuck) = (.distantPast, [:]); wake() } } }
    private(set) var problem: String? { didSet { if let problem, problem != oldValue { Self.log.error("\(problem, privacy: .public)") } } }
    private static let log = Logger(subsystem: "io.github.xrtce.LightCraftLink", category: "sync")
    private(set) var devices: [SyncDevice] = []
    private(set) var near: Set<String> = []
    /// Connected directly, on this network, at this moment.
    var connected: [SyncDevice] { devices.filter { near.contains($0.id) } }
    private(set) var linked = 0
    private(set) var missing: [String] = []
    private(set) var isFetching = false
    /// Photos of this Mac that Immich does not have.
    private(set) var unsent = 0
    /// Photos that could not be got or sent, and why.
    private(set) var stuck: [String: String] = [:]
    private(set) var troubles: [String: String] = [:]
    private(set) var lastSync: Date?
    private(set) var note: String?

    @ObservationIgnored let app: AppDriver
    @ObservationIgnored private let id: String
    @ObservationIgnored private let home: URL
    @ObservationIgnored private let link: DirectLink
    @ObservationIgnored private var store: SyncStore?
    @ObservationIgnored private var edits: EditSync?
    @ObservationIgnored private var immich: Immich?
    @ObservationIgnored private var links: [String: UInt64] = [:]
    @ObservationIgnored private var key: String?
    /// What the live preview wrote: nothing the person did here.
    @ObservationIgnored private var active: (id: UInt64, stamps: [SyncPart: UInt64])?
    @ObservationIgnored private var lastSweep = Date.distantPast
    @ObservationIgnored private var due: Set<UInt64> = []

    /// `home`: where the list of what is what is kept.
    init(app: AppDriver = AppDriver(), home: URL = .applicationSupportDirectory.appending(path: "LightCraft Link"), settings: Settings? = nil, key: String? = nil, id: String? = nil) {
        (self.app, self.home, self.key) = (app, home, key)
        self.settings = settings ?? UserDefaults.standard.data(forKey: "settings").flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
        isTest = settings != nil
        self.id = id ?? {
            if let known = UserDefaults.standard.string(forKey: "device") { return known }
            let new = String(UUID().uuidString.prefix(8)).lowercased()
            UserDefaults.standard.set(new, forKey: "device")
            return new
        }()
        link = DirectLink(me: self.id)
        remote = MacRemote(app: app)
        link.changed = { [weak self] in
            guard let self else { return }
            near = link.connected
            remote.keep(near)
        }
        link.received = { [weak self] id, message in
            guard let self else { return }
            if let asks = message.asks { control(asks, from: id) } else { follow(message, from: id) }
        }
        remote.send = { [weak self] state, picture, ids in
            guard let self else { return }
            for id in ids { link.send(LinkMessage(place: told, isMoving: false, remote: state, picture: picture), to: id) }
        }
    }
    /// LightCraft here in the hand of someone with an iPhone.
    @ObservationIgnored let remote: MacRemote
    func control(_ asks: [LinkAsk], from id: String) {
        remote.isAllowed = settings.isControllable ?? true
        remote.take(asks, from: id)
    }
    private let isTest: Bool
    private static let isUnitTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    private func save() { if !isTest { UserDefaults.standard.set(try? JSONEncoder().encode(settings), forKey: "settings") } }

    // MARK: The server

    /// Checks the server and keeps its key in the Keychain.
    func connect(address: String, away: String, key: String) async throws {
        guard var server = Immich(address: address, key: key) else { throw ImmichError.notFound }
        if let other = Immich(address: away, key: key), await !server.answers(within: 3) { server = other }
        _ = try await server.missingRights([])
        try Keychain.set(key, for: address)
        self.key = key
        settings.address = address
        settings.away = away.isEmpty ? nil : away
        problem = nil
        wake()
    }

    /// Makes a key that can do what syncing needs and no more, in place of the one this Mac made before.
    func makeKey(_ signIn: ImmichSignIn, _ session: ImmichSignIn.Session, address: String, away: String) async throws -> ImmichSignIn.Made {
        let new = try await signIn.makeKey(session, name: ImmichSignIn.name("LightCraft Link, Mac sync"), rights: Immich.linkRights, replacing: made[address]) { key in
            try await self.connect(address: address, away: away, key: key)
        }
        made[address] = new.id
        return new
    }

    /// The keys this Mac made, by server. Only their ids, which open nothing.
    @ObservationIgnored private var madeInTest: [String: String] = [:]
    private var made: [String: String] {
        get { isTest ? madeInTest : UserDefaults.standard.dictionary(forKey: "madeKeys") as? [String: String] ?? [:] }
        set { if isTest { madeInTest = newValue } else { UserDefaults.standard.set(newValue, forKey: "madeKeys") } }
    }

    func disconnect() {
        try? Keychain.remove(settings.address)
        link.stop()
        (settings.address, key, edits, immich, devices, links, linked, missing, problem) = ("", nil, nil, nil, [], [:], 0, [], nil)
    }

    /// After an update: see ``Keychain``.
    private enum Missing: LocalizedError {
        case key
        var errorDescription: String? { String(localized: "This version does not have the server's key yet. Sign in once in the settings.") }
    }

    private func server() async throws -> Immich {
        if key == nil { key = try Keychain.value(for: settings.address) }
        guard let key else { throw Missing.key }
        guard let home = Immich(address: settings.address, key: key) else { throw ImmichError.notFound }
        guard let away = settings.away.flatMap({ Immich(address: $0, key: key) }) else { return home }
        if let immich, await immich.answers(within: 3) { return immich }
        return await home.answers(within: 3) ? home : away
    }

    /// LightCraft can't be talked to until it is opened with ``openApp()``.
    private(set) var isAppClosed = false
    private(set) var isOpening = false
    func openApp() {
        guard !isOpening else { return }
        isOpening = true
        Task {
            do { try await app.openForSyncing(); isAppClosed = false } catch { problem = error.localizedDescription }
            isOpening = false
            wake()
        }
    }

    // MARK: The round

    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var pause: Task<Void, any Error>?
    private func wake() { pause?.cancel() }

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if !settings.address.isEmpty {
                    do {
                        try await round()
                        (problem, lastSync, isAppClosed) = (nil, .now, false)
                    } catch is CancellationError {} catch { problem = error.localizedDescription; isAppClosed = error as? AppDriver.Failure == .closed; if (error as? ImmichError)?.passes == true { immich = nil } }
                }
                pause = Task { try await Task.sleep(for: .seconds(problem == nil ? 3 : 15)) }
                _ = await pause?.result
            }
        }
        watching = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let isWatched = !near.isEmpty && !isFollowing
                if isWatched { await tell() }
                remote.isAllowed = settings.isControllable ?? true
                remote.go()
                try? await Task.sleep(for: .milliseconds(isWatched ? 200 : 1000))
            }
        }
    }
    @ObservationIgnored private var watching: Task<Void, Never>?

    func stop() {
        loop?.cancel()
        watching?.cancel()
        link.stop()
        app.close()
    }

    /// One look at everything. Also called by tests.
    func round() async throws {
        // (another library is another list)
        let library = try await app.run("library.info")["path"].string ?? "", name = Data("\(library) \(settings.address)".utf8).sha1.prefix(8).map { String(format: "%02x", $0) }.joined()
        let server = try await server()
        immich = server
        if store == nil || edits == nil || name != open {
            let store = try SyncStore(home.appending(path: "\(name).db"))
            self.store = store
            edits = EditSync(library: AppLibrary(app: app, store: store), store: store, me: .init(id: id, name: settings.name, kind: "Mac", publicKey: LinkKey.own.publicKey), server: server)
            (open, links, active, lastSweep, shelfStamp, lookedAt, alive, stuck) = (name, [:], nil, .distantPast, nil, .distantPast, nil, [:])
        }
        guard let edits, let store else { return }
        await edits.use(server)
        // (an album or a stack there says nothing about this; a photo that is gone does)
        for (_, asset) in try await edits.takeGone() { links[asset] = nil }
        try await match(edits, store, server)
        try await look(server, edits)
        try await send(edits, store)
        // (what is followed directly comes by the server a moment later: first the one, then the other)
        if !isFollowing, following == nil { try await edits.poll() }
        try await edits.list()
        devices = await edits.devices
        if !Self.isUnitTest { link.use(Dictionary(devices.compactMap { device in device.publicKey.map { (device.id, $0) } }) { $1 }) }
        if !isFollowing, following == nil {
            let stamp = try await AppLibrary(app: app, store: store).shelfStamp()
            try await edits.syncShelf(isChanged: stamp != shelfStamp)
            shelfStamp = stamp
            try await edits.tell()
        }
        links = Dictionary(await edits.links().map { ($0.value, $0.key) }) { $1 }
        linked = links.count
        missing = try await wanted(edits)
        troubles = await edits.troubles
        for case .keptBoth(_, let version) in await edits.takeNews() { note = String(localized: "Edited on two devices. The older edit is the version “\(version)”.") }
        try await getAndSend(store, server)
        if await edits.hasMore { wake() }
    }

    // MARK: Whole libraries

    /// Everything in the account, the newest first, as it was at the last look.
    @ObservationIgnored private var alive: [Immich.Listed]?
    @ObservationIgnored private var lookedAt = Date.distantPast
    @ObservationIgnored private var lookTook = 0.0

    /// Photos appear in Immich, go to its trash and are deleted without a word.
    private func look(_ server: Immich, _ edits: EditSync) async throws {
        guard lookedAt < .now - max(300, lookTook * 30) else { return }
        let start = Date.now, all = try await server.all(), known = Set(all.map(\.id))
        (alive, lookedAt, lookTook) = (all, .now, Date.now.timeIntervalSince(start))
        for (photo, asset) in await edits.links() where !known.contains(asset) {
            // (the list may miss one that moved while it was read)
            do { _ = try await server.details(asset) } catch ImmichError.notFound { try await edits.unlink(photo); lastAsked = .distantPast }
        }
    }

    /// Photos in Immich that are to come here: not those in its trash, deleted there, or deleted on this Mac by the person.
    private func wanted(_ edits: EditSync) async throws -> [String] {
        let index = try await edits.index(), unwanted = await edits.unwanted, here = Set(links.keys)
        var all = alive ?? []
        let known = Set(all.map(\.id))
        // (sent by another device since the last look)
        let new = index.photos.subtracting(known).subtracting(here).subtracting(unwanted)
        if !new.isEmpty, new != missed, let immich { missed = new; all = try await immich.all(); (alive, lookedAt) = (all, .now) }
        return all.filter { one in
            !one.isTrashed && !here.contains(one.id) && !unwanted.contains(one.id)
                && (index.photos.contains(one.id) || settings.getsForeign == true && !index.exports.contains(one.id) && !index.boards.contains(one.id))
        }.map(\.id)
    }
    @ObservationIgnored private var missed: Set<String> = []

    /// Some photos each way, for as long as nothing else has to wait for it.
    private func getAndSend(_ store: SyncStore, _ server: Immich) async throws {
        guard let edits else { return }
        let start = Date.now
        func isOver() -> Bool { start < .now - 10 || isFollowing || Task.isCancelled }
        if settings.getsAll {
            for asset in missing where stuck[asset] == nil {
                if isOver() { return wake() }
                do { _ = try await fetch(asset); missing.removeAll { $0 == asset } } catch { try stuck(asset, error) }
            }
        }
        let photos = try await AppLibrary(app: app, store: store).all().filter { $0.entry.copyOf == nil }, here = Set(await edits.links().keys)
        // (only what was compared with Immich, and is not there)
        let files = store.all("file", as: Known.self)
        let own = photos.filter { !here.contains($0.entry.id) && files["\($0.entry.id)"]?.isAsked == true }
        unsent = photos.count { !here.contains($0.entry.id) }
        guard settings.sendsAll == true else { return }
        for photo in own {
            let name = "\(photo.entry.id)"
            guard stuck[name] == nil, let known = files[name], known.path == photo.path else { continue }
            if isOver() { return wake() }
            do {
                // (the trash is asked too: what the person deleted there is not sent again)
                if let there = try await server.known([(name, known.sha1)])[name] {
                    if there.isTrashed { stuck[name] = String(localized: "In Immich's trash") } else { _ = try await link(photo.entry.id, to: there.id, edits) }
                    continue
                }
                let file = URL(filePath: photo.path), body = URL.temporaryDirectory.appending(path: "Link \(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: body) }
                let upload = try await Task.detached(priority: .utility) { try server.upload(file, name: file.lastPathComponent, sha1: known.sha1, taken: nil, body: body) }.value
                let asset = try await server.sendNow(upload)
                _ = try await link(photo.entry.id, to: asset, edits)
                due.insert(photo.entry.id)
                unsent -= 1
            } catch { try stuck(name, error) }
        }
    }

    /// One photo that can't be got or sent must not hold up the others.
    private func stuck(_ name: String, _ error: any Error) throws {
        if error is CancellationError || (error as? ImmichError)?.stopsAll == true || error as? AppDriver.Failure == .closed { throw error }
        stuck[name] = error.localizedDescription
    }
    func retry() {
        (stuck, lookedAt) = ([:], .distantPast)
        Task { await edits?.retry(); wake() }
    }
    @ObservationIgnored private var open = ""
    /// The presets and albums that were compared last.
    @ObservationIgnored private var shelfStamp: UInt64?

    private nonisolated struct Known: Codable { let path: String; let bytes: Int; let time: Date; let sha1: Data; var isAsked = false }

    /// Which photos of the library are in Immich: by their checksum, as names say nothing.
    private func match(_ edits: EditSync, _ store: SyncStore, _ server: Immich) async throws {
        let photos = try await AppLibrary(app: app, store: store).all().filter { $0.entry.copyOf == nil }
        let there = Set(photos.map(\.entry.id)), known = store.all("file", as: Known.self), old = await edits.links()
        for id in old.keys where !there.contains(id) { try await edits.deletedHere(id) }
        var new: [(id: String, sha1: Data)] = []
        // (Immich may get a photo later than this Mac: those without a match are asked for again now and then)
        let again = Date.now.timeIntervalSince(lastAsked) > 60, hashed = Date.now
        for photo in photos where old[photo.entry.id] == nil || known["\(photo.entry.id)"]?.path != photo.path {
            let file = URL(filePath: photo.path), name = "\(photo.entry.id)"
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]), let bytes = values.fileSize, let time = values.contentModificationDate else { continue }
            if let known = known[name], known.path == photo.path, known.bytes == bytes, abs(known.time.timeIntervalSince(time)) < 1 {
                if again || !known.isAsked { new.append((name, known.sha1)) }
            } else if hashed < .now - 10 { wake(); break } else if let sum = try? await Task.detached(priority: .utility, operation: { try file.sha1() }).value {
                try store.set("file", name, Known(path: photo.path, bytes: bytes, time: time, sha1: sum))
                new.append((name, sum))
            }
            // (what was compared before costs nothing: all of it is asked for again, but only a few files are read at a time)
        }
        if again { lastAsked = .now }
        if new.isEmpty { return }
        var found: [String: Immich.Asset] = [:]
        for start in stride(from: 0, to: new.count, by: 1000) { found.merge(try await server.known(Array(new[start..<min(start + 1000, new.count)]))) { $1 } }
        for (name, _) in new { if var one: Known = store.get("file", name) { one.isAsked = true; try store.set("file", name, one) } }
        var assets: Set<String> = []
        for (name, asset) in found where !asset.isTrashed {
            guard let id = UInt64(name) else { continue }
            try await edits.link(id, to: asset.id)
            assets.insert(asset.id)
            due.insert(id)
        }
        try await edits.fetch(assets)
    }
    @ObservationIgnored private var lastAsked = Date.distantPast

    /// Send what the person changed here. The photo in use is looked at each time, all others now and then.
    private func send(_ edits: EditSync, _ store: SyncStore) async throws {
        let library = AppLibrary(app: app, store: store)
        let now = try await app.run("library.state")["selection"]["active"].double.map(UInt64.init)
        if let before = active?.id, before != now { due.insert(before) }
        if let now, let stamps = try await library.stamps([now])[now] {
            // (one that was just chosen may have been edited already)
            if active?.id != now || active?.stamps != stamps { due.insert(now) }
            active = (now, stamps)
        }
        let isSweep = Date.now.timeIntervalSince(lastSweep) > 300
        var photos = isSweep ? Set(await edits.links().keys) : due
        if isFollowing { return }
        // (a copy is another photo with the same file)
        if isSweep { photos.formUnion(try await library.photos().filter { $0.copyOf != nil }.map(\.id)) }
        if !photos.isEmpty { try await edits.send(photos.sorted()) }
        due = []
        if isSweep { lastSweep = .now }
    }

    /// Get a photo from Immich into the library.
    @discardableResult
    func fetch(_ asset: String, isFollowed: Bool = false) async throws -> UInt64 {
        if let id = links[asset] { return id }
        guard let edits, let store, let immich else { throw AppDriver.Failure.closed }
        isFetching = true
        defer { isFetching = false }
        let details = try await immich.details(asset), name = details.name.replacing("/", with: "-")
        // (it may be here already, under any name; the list of what is where is made every few seconds only)
        let all = try await AppLibrary(app: app, store: store).all().filter { $0.entry.copyOf == nil }
        if let here = all.first(where: { (store.get("file", "\($0.entry.id)") as Known?).map { $0.sha1 == details.sha1 } == true }) {
            return try await link(here.entry.id, to: asset, edits)
        }
        let file = URL(filePath: settings.folder).appending(path: String(asset.prefix(8))).appending(path: name.isEmpty || name.hasPrefix(".") ? "\(asset).jpg" : name)
        if (try? await Task.detached(operation: { try file.sha1() }).value) != details.sha1 {
            try? FileManager.default.removeItem(at: file)
            let work = Task { try await immich.download(asset, to: file) }
            if isFollowed { loading = (asset, work) }
            defer { if isFollowed { loading = nil } }
            try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        }
        let selection = try await app.run("library.state")["selection"]
        let done = try await app.run("library.import", ["paths": [.string(file.path(percentEncoded: false))], "mode": "add"])
        let photo: UInt64
        if let id = done["imported"].array.first?.double { photo = UInt64(id) } else if let here = try await AppLibrary(app: app, store: store).all().first(where: { $0.path == file.path(percentEncoded: false) }) {
            photo = here.entry.id
        } else { throw AppDriver.Failure.refused(String(localized: "LightCraft did not import “\(name)”.")) }
        if !selection["ids"].array.isEmpty { try await app.run("library.select", ["ids": selection["ids"], "active": selection["active"]]) }
        return try await link(photo, to: asset, edits)
    }

    private func link(_ photo: UInt64, to asset: String, _ edits: EditSync) async throws -> UInt64 {
        try await edits.link(photo, to: asset)
        links[asset] = photo
        try await edits.fetch([asset])
        return photo
    }

    // MARK: Live

    @ObservationIgnored private var next: LinkMessage?
    @ObservationIgnored private var following: Task<Void, Never>?
    /// The original that has to come before the photo open there can be shown.
    @ObservationIgnored private var loading: (asset: String, work: Task<Void, any Error>)?
    /// The photo a drag on the iPad is being shown on.
    @ObservationIgnored private var dragged: UInt64?
    /// What kind of device is followed.
    @ObservationIgnored private var teacher = "iPad"
    @ObservationIgnored private var shown: SyncPlace?
    @ObservationIgnored private var lastLook = Date.distantPast
    @ObservationIgnored private var lastWord = Date.distantPast
    private var isFollowing: Bool { Date.now.timeIntervalSince(lastWord) < 2 }

    /// The photo that is followed, and whether nothing but what came from there was done to it. Asked again after a pause.
    @ObservationIgnored private var theirs: (photo: UInt64, isClean: Bool)?
    private func following(_ photo: UInt64) -> Bool? { theirs.flatMap { $0.photo == photo ? $0.isClean : nil } }

    func follow(_ message: LinkMessage, from id: String? = nil) {
        guard settings.follows || message.goesOn, message.place != nil else { return }
        if !isFollowing, dragged == nil { theirs = nil }
        lastWord = .now
        teacher = devices.first { $0.id == id }?.kind ?? "iPad"
        var message = message
        // (settings that were not shown yet still count)
        if message.develop == nil, let next, next.place?.asset == message.place?.asset { message.develop = next.develop }
        message.goesOn = message.goesOn || next?.goesOn == true
        next = message
        // (they went on to another photo: the one before no longer keeps this Mac from showing it)
        if let loading, loading.asset != message.place?.asset { loading.work.cancel() }
        guard following == nil else { return }
        following = Task {
            while let now = next {
                next = nil
                do { try await show(now) } catch {
                    // (left behind, see above)
                    if let next, next.place?.asset != now.place?.asset { continue }
                    problem = error.localizedDescription
                }
            }
            following = nil
        }
    }
    /// For tests.
    func settle() async { await following?.value }

    private func show(_ message: LinkMessage) async throws {
        guard let place = message.place, let store else { return }
        let photo = try await fetch(place.asset, isFollowed: true), id = JSON(Int(photo))
        if shown?.asset != place.asset {
            if dragged != nil { try await app.run("develop.endInteraction"); dragged = nil }
            try await app.run("library.select", ["ids": [id]])
            try await app.run("view.detail")
        }
        if shown?.asset != place.asset || shown?.x != place.x || shown?.y != place.y || shown?.width != place.width { try await zoom(to: place, photo) }
        shown = place
        if let develop = message.develop {
            // (an edit made here that nobody has yet stays one, and is kept as a version when the other arrives)
            if following(photo) == nil { theirs = (photo, try await edits?.isUnsent(photo) == false) }
            let settings = try JSONDecoder().decode(JSON.self, from: Data(develop.utf8))["settings"]
            let label = JSON.string(String(localized: "Edited on \(teacher)"))
            // (the person may have chosen another photo here meanwhile; the app answers once a frame, so not asked at every step)
            var steps: [(String, JSON)] = []
            if !message.isMoving || Date.now.timeIntervalSince(lastLook) > 1 {
                if try await app.run("library.state")["selection"]["active"].double != Double(photo) { steps.append(("library.select", ["ids": [id]])) }
                lastLook = .now
            }
            if message.isMoving, dragged == nil { steps.append(("develop.beginInteraction", ["label": label])); dragged = photo }
            steps.append(("develop.merge", ["settings": settings, "label": label]))
            if !message.isMoving, dragged != nil { steps.append(("develop.endInteraction", [:])); dragged = nil }
            _ = try await app.batch(steps)
        } else if !message.isMoving, dragged != nil {
            try await app.run("develop.endInteraction")
            dragged = nil
        }
        if !message.isMoving, message.develop != nil, following(photo) == true { try await edits?.followed(photo) }
        if message.goesOn, !isTest { NSWorkspace.shared.open(app.app) }
    }

    /// As large as the part on the iPad, in the middle of the window here.
    private func zoom(to place: SyncPlace, _ photo: UInt64) async throws {
        guard let width = place.width, let height = place.height, width > 0, height > 0 else {
            _ = try await app.tool("set_ui", ["state": ["zoom": "fit"]])
            return
        }
        let ui = try await app.tool("ui_inspect"), canvas = ui["canvasRect"].array.compactMap(\.double), scale = ui["pixelsPerPoint"].double ?? 2
        guard canvas.count == 4, let now = try await AppLibrary(app: app, store: store!).inspect([photo])[photo] else { return }
        let rect = now["develop"]["crop"]["geometry"]["rect"], isTurned = ["Transpose", "Rotate90", "Transverse", "Rotate270"].contains(now["develop"]["orientation"].string ?? "")
        let (w, h) = (now["width"].double ?? 1, now["height"].double ?? 1)
        let full = isTurned ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
        let pixels = CGSize(width: full.width * ((rect["x1"].double ?? 1) - (rect["x0"].double ?? 0)), height: full.height * ((rect["y1"].double ?? 1) - (rect["y0"].double ?? 0)))
        let percent = min(canvas[2] * scale / (width * pixels.width), canvas[3] * scale / (height * pixels.height)) * 100
        _ = try await app.tool("set_ui", ["state": [
            "zoom": ["percent": .number(min(max(percent, 5), 800))], "pan": [.number((place.x ?? 0) + width / 2), .number((place.y ?? 0) + height / 2)],
        ]])
    }

    /// The other way: the photo in use here, for a device that shows it.
    private func tell() async {
        guard let state = try? await app.run("library.state"), let id = state["selection"]["active"].double.map(UInt64.init), let asset = links.first(where: { $0.value == id })?.key,
            let store, let develop = try? await AppLibrary(app: app, store: store).payload(id, .develop)
        else { return }
        if namedPhoto?.id != id { namedPhoto = (id, (try? await AppLibrary(app: app, store: store).inspect([id])[id]?["file_name"].string) ?? "") }
        let place = SyncPlace(asset: asset, name: namedPhoto?.name ?? "", time: told?.asset == asset ? told?.time ?? .now : .now)
        guard place != told || develop != toldSettings else { return }
        let isNew = place != told
        (told, toldSettings) = (place, develop)
        link.send(LinkMessage(place: place, develop: develop))
        if isNew { try? await edits?.setOpen(place) }
    }
    @ObservationIgnored private var told: SyncPlace?
    @ObservationIgnored private var toldSettings: String?
    @ObservationIgnored private var namedPhoto: (id: UInt64, name: String)?

    // MARK: Handover

    var openElsewhere: [(device: SyncDevice, place: SyncPlace)] {
        devices.compactMap { device in device.open.flatMap { $0.time > .now - 24 * 3600 ? (device, $0) : nil } }
    }

    /// Open here what is open there.
    func goOn(_ place: SyncPlace) {
        Task {
            do {
                try await edits?.fetch([place.asset])
                try await show(LinkMessage(place: place, goesOn: true))
                if isTest == false { NSWorkspace.shared.open(app.app) }
            } catch { problem = error.localizedDescription }
        }
    }

    /// The other device shows what is open here.
    func handOver(to device: String) {
        guard told != nil else { return }
        Task {
            // (its edits first, so that it finds them in Immich too)
            await tell()
            if let told, let photo = links[told.asset] {
                try? await edits?.send([photo])
                try? await edits?.tell()
            }
            sendAll(to: device)
        }
    }
    private func sendAll(to device: String) {
        guard let told else { return }
        link.send(LinkMessage(place: told, develop: toldSettings, goesOn: true), to: device)
    }
    var canHandOver: Bool { told != nil }

    nonisolated deinit {}
}
