import Foundation
import LightCraftBridge
import Observation
import OSLog
import UIKit

/// What the person chose for the sync. On this iPad only.
nonisolated struct SyncSettings: Codable, Equatable, Sendable {
    enum Originals: String, Codable, CaseIterable, Identifiable, Sendable { case all, albums, none; var id: Self { self } }
    /// Address of the server. `nil`: no sync.
    var server: String?
    var originals = Originals.all
    /// Names of the albums whose photos go there.
    var albums: Set<String> = []
    var onlyWiFi = true
    var isPaused = false
    /// The albums photos are in here are made in Immich too.
    var makesAlbums = false
    /// Originals go into Immich's archive, so that its timeline shows finished pictures only.
    var archives = false
    /// Devices on the same network talk to each other.
    var isLinked = true
    /// One of the person's own devices on the same network may be the remote control of this one. `nil`, from an earlier version: yes.
    var isControllable: Bool?
}

/// Where the original of a photo is besides here.
nonisolated struct SyncedPhoto: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case waiting, sending, there, failed
        /// In Immich's trash, or deleted there. It stays here.
        case trashed, gone
        /// The person did not want the photos sent that were here before.
        case left
    }
    var state: State
    var name: String
    var bytes: UInt64
    var sha1: Data?
    var asset: String?
    var reason: String?
    /// How often sending it was begun.
    var tries: Int?
    /// Only a small copy is here; the original is in Immich.
    var isFreed: Bool?
    /// The albums in Immich it was put into.
    var albums: Set<String>?
}

/// Originals and edits between this library and Immich, and the exports on their way there.
@Observable
final class SyncModel {
    let library: LibraryModel
    let servers: ServerModel
    let outbox: Outbox
    @ObservationIgnored let uploads: Uploads

    var settings: SyncSettings {
        didSet {
            guard settings != oldValue else { return }
            if test == nil { UserDefaults.standard.set(try? JSONEncoder().encode(settings), forKey: Self.key) }
            if settings.server != oldValue.server { open() }
            if !settings.isLinked || settings.server == nil { live.stop() }
            if settings.isPaused || settings.onlyWiFi != oldValue.onlyWiFi { stopOriginals() }
            isLibraryNew = true
            go()
        }
    }
    private static let key = "sync"

    private(set) var photos: [UInt64: SyncedPhoto] = [:]
    /// Why nothing moves at the moment.
    private(set) var problem: String?
    /// The server does not take the key any more.
    private(set) var needsKey = false
    private(set) var devices: [SyncDevice] = []
    private(set) var lastSync: Date?
    /// Photos edited by a newer LightCraft than this one.
    private(set) var needsUpdate: String?
    /// Rights the key lacks.
    private(set) var missingRights: [String] = []

    @ObservationIgnored private var place: SyncPlace?
    @ObservationIgnored private(set) var store: SyncStore?
    @ObservationIgnored private(set) var edits: EditSync?
    @ObservationIgnored private var isInFront = true
    @ObservationIgnored private var isLibraryNew = true
    /// Photos whose edits changed, since when.
    @ObservationIgnored private var changed: [UInt64: Date] = [:]
    @ObservationIgnored private var changedAll = true
    @ObservationIgnored private var asksForEverything = false

    static let prefix = "o:"
    @ObservationIgnored private(set) lazy var live = LiveLink(me: me.id)
    /// Originals went, or came back.
    @ObservationIgnored var filesChanged: () async -> Void = {}

    /// `test`: beside the app's own, with settings that are not kept.
    init(library: LibraryModel, servers: ServerModel, test: Test? = nil) {
        (self.library, self.servers, self.test) = (library, servers, test)
        let uploads = Uploads(name: test.map { "\($0.name).\($0.start)" } ?? "uploads")
        self.uploads = uploads
        outbox = if let test { Outbox(uploads: uploads, servers: servers, folder: test.folder.appending(path: "Outbox")) } else { Outbox(uploads: uploads, servers: servers) }
        settings = test != nil ? SyncSettings() : UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(SyncSettings.self, from: $0) } ?? SyncSettings()
        #if DEBUG
        if test == nil { Self.useTestServer(servers) { settings.server = $0 } }
        #endif
        uploads.ended = { [weak self] id, result in
            if id.hasPrefix(Outbox.prefix) { self?.outbox.ended(id, result) } else { self?.ended(id, result) }
        }
        uploads.settled = { [weak self] in
            self?.go()
            await self?.work?.value
            await self?.outbox.settle()
        }
        outbox.original = { [weak self] photo, server in
            guard let self, settings.server == server, let synced = photos[present[photo]?.copyOf ?? photo], synced.state == .there else { return nil }
            return synced.asset
        }
        servers.networkChanged = { [weak self] in
            self?.outbox.go()
            self?.go()
        }
        servers.keyChanged = { [weak self] in
            guard let self else { return }
            (problem, needsKey) = (nil, false)
            Task {
                if let server = self.server, let immich = try? await servers.immich(server) { self.missingRights = await (try? immich.missingRights(Immich.rights)) ?? [] }
                self.outbox.retry()
                self.retryAll()
                self.go()
            }
        }
        library.follower = { [weak self] in self?.follow($0) }
        library.restored = { [weak self] in self?.libraryRestored() }
        open()
        Task {
            let running = await uploads.resume()
            outbox.resume(running)
            for (id, photo) in photos where photo.state == .sending && !running.contains("\(Self.prefix)\(id)") { change(id) { $0.state = .waiting } }
            isReady = true
            go()
        }
    }

    @ObservationIgnored private var isReady = false

    var isOn: Bool { settings.server != nil }
    var server: SavedServer? { servers.server(settings.server) }

    // MARK: This device

    /// Made once for this app on this iPad.
    static let device: String = {
        if let known = UserDefaults.standard.string(forKey: "syncDevice") { return known }
        let new = String(UUID().uuidString.prefix(8)).lowercased()
        UserDefaults.standard.set(new, forKey: "syncDevice")
        return new
    }()

    /// How other devices call it. iPadOS tells apps only that it is an iPad.
    static var deviceName: String {
        get { UserDefaults.standard.string(forKey: "syncDeviceName") ?? UIDevice.current.name }
        set {
            let name = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            UserDefaults.standard.set(name.isEmpty ? nil : name, forKey: "syncDeviceName")
        }
    }

    /// For tests, which stand for several devices at once.
    struct Test { let name: String; let folder: URL; var start = 0 }
    private let test: Test?

    var me: EditSync.Me { .init(id: test?.name ?? Self.device, name: test?.name ?? Self.deviceName, kind: Device.kind, publicKey: LinkKey.own.publicKey) }

    /// The list of what is there and what is to be sent lies in the library, as photo ids belong to it. One for each server.
    private func open() {
        (store, edits, photos, devices, problem, lastSync) = (nil, nil, [:], [], nil, nil)
        guard let address = settings.server, let folder = library.folder ?? demoFolder else { return }
        do {
            let store = try SyncStore(folder.appending(path: "Sync/\(Data(address.utf8).sha1.prefix(6).map { String(format: "%02x", $0) }.joined()).db"))
            self.store = store
            photos = Dictionary(store.all("photo", as: SyncedPhoto.self).compactMap { id, photo in UInt64(id).map { ($0, photo) } }) { $1 }
            (changedAll, isLibraryNew) = (true, true)
        } catch { problem = text(of: error) }
    }

    @ObservationIgnored private lazy var demoFolder: URL? = ProcessInfo.processInfo.arguments.contains("-demo") ? .temporaryDirectory.appending(path: UUID().uuidString) : nil

    // MARK: Turning it on

    /// Photos that are here already and could be sent.
    func countOfPresent() async -> (photos: Int, bytes: UInt64) {
        let all = (try? await library.engine?.syncPhotos()) ?? []
        let own = all.filter { $0.copyOf == nil }
        return (own.count, own.reduce(0) { $0 + $1.bytes })
    }

    /// `present`: also what is in the library now, not only what is imported from here on.
    func turnOn(_ server: SavedServer, present: Bool) async throws {
        let immich = try await servers.immich(server)
        missingRights = try await immich.missingRights(Immich.rights)
        if missingRights.contains("asset.upload") { throw ImmichError.missingRight("asset.upload") }
        settings.server = server.address
        if !present, let store, let engine = library.engine {
            let all = try await engine.syncPhotos().filter { $0.copyOf == nil }
            try store.together {
                for photo in all where photos[photo.id] == nil {
                    let left = SyncedPhoto(state: .left, name: photo.name, bytes: photo.bytes)
                    try store.set("photo", "\(photo.id)", left)
                    photos[photo.id] = left
                }
            }
        }
        go()
    }

    /// Everything stays, here and there.
    func turnOff() {
        stopOriginals()
        settings.server = nil
    }

    /// A backup was put back into the library.
    func libraryRestored() {
        Task {
            try? await edits?.forgetStates()
            // (a photo that came after the backup may have the number of another one now)
            for id in photos.keys where photos[id]?.asset != nil { try? await forget(id) }
            outbox.libraryReplaced()
            (isLibraryNew, changedAll, asksForEverything) = (true, true, true)
            go()
        }
    }

    // MARK: Following the library

    private func follow(_ changes: Changes) {
        guard isOn else { return }
        if changes.grid || changes.allPhotos || changes.history { isLibraryNew = true }
        if changes.allPhotos { changedAll = true }
        for photo in changes.photos { changed[photo] = .now }
        if !changes.photos.isEmpty || changes.allPhotos { wake(after: 2) }
    }

    @ObservationIgnored private var waking: Task<Void, Never>?
    private func wake(after seconds: Double) {
        waking?.cancel()
        waking = Task {
            try? await Task.sleep(for: .seconds(seconds))
            while library.isDragging, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(300)) }
            if !Task.isCancelled { go() }
        }
    }

    // MARK: The round

    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var isAskedAgain = false

    /// Do what can be done now.
    func go() {
        guard isReady, isOn, library.engine != nil else { return }
        guard work == nil else { isAskedAgain = true; return }
        work = Task {
            repeat {
                isAskedAgain = false
                await round()
            } while isAskedAgain
            work = nil
        }
    }

    /// While the app is in front: what other devices did comes in within seconds.
    func watch() async {
        isInFront = true
        outbox.isInFront = true
        outbox.go()
        while !Task.isCancelled {
            go()
            // (often only while another device is in use too)
            let isShared = devices.contains { $0.time > .now - 15 * 60 }
            try? await Task.sleep(for: .seconds(problem != nil ? 20 : isShared ? 4 : 15))
        }
    }

    /// The app leaves the front: what changed goes out now, and iPadOS gets more uploads at once, as it wakes the app seldom.
    func enterBackground() async {
        isInFront = false
        live.stop()
        outbox.isInFront = false
        guard isOn else { return outbox.go() }
        let time = UIApplication.shared.beginBackgroundTask(withName: "Sync")
        waking?.cancel()
        outbox.go()
        go()
        await work?.value
        await outbox.settle()
        if time != .invalid { UIApplication.shared.endBackgroundTask(time) }
    }

    private func round() async {
        guard let engine = library.engine, let store, let address = settings.server else { return }
        guard let server = servers.server(address) else { settings.server = nil; return }
        do {
            let immich = try await servers.immich(server)
            let edits: EditSync
            if let known = self.edits { edits = known; await known.use(immich) } else {
                edits = EditSync(library: EngineLibrary(engine: engine), store: store, me: me, server: immich)
                self.edits = edits
            }
            if isLibraryNew {
                isLibraryNew = false
                try await compare(engine, store)
            }
            if !settings.isPaused { try await sendOriginals(engine, edits, immich) }
            try await syncEdits(edits)
            (problem, needsKey, lastSync) = (nil, false, .now)
        } catch is CancellationError {
        } catch {
            if (error as? ImmichError)?.passes == true { servers.forgetWay(to: server) }
            (problem, needsKey) = (text(of: error), error as? ImmichError == .keyRejected)
            Self.log.error("\(String(describing: error), privacy: .public)")
        }
    }
    private static let log = Logger(subsystem: "io.github.xrtce.lightcraft", category: "sync")

    /// The engine's number for the presets, albums and brackets that were compared last.
    @ObservationIgnored private var shelfStamp: UInt64?

    private func syncEdits(_ edits: EditSync) async throws {
        let due = changedAll ? nil : Array(changed.keys), before = changed
        if due?.isEmpty != true, !library.isDragging {
            try await edits.send(due)
            changedAll = false
            // (what changed again meanwhile is sent again)
            changed = changed.filter { before[$0.key] != $0.value }
        }
        try await lookForDeleted(edits)
        if let place, place.time < .now - 2 { try await edits.setOpen(place) }
        let all = asksForEverything
        try await edits.poll(everything: all)
        if all { asksForEverything = false }
        if let engine = library.engine {
            let stamp = try await engine.shelfStamp()
            if try await edits.syncShelf(isChanged: stamp != shelfStamp) { library.shelfTaken += 1 }
            shelfStamp = stamp
            try await edits.tell()
        }
        try await edits.list()
        devices = await edits.devices
        if settings.isLinked, isInFront, test == nil { live.use(devices) }
        for news in await edits.takeNews() {
            switch news {
            case .took: break
            case .keptBoth(_, let version): library.notice = String(localized: "Edited on two devices. The older edit is the version “\(version)”.")
            case .needsUpdate(_, let version): needsUpdate = version
            }
        }
    }

    /// Deleted in Immich: nothing is deleted here.
    private func lookForDeleted(_ edits: EditSync) async throws {
        guard let store else { return }
        let gone = store.all("gone", as: Bool.self)
        if gone.isEmpty { return }
        for (id, photo) in photos where photo.state == .there && gone[photo.asset ?? ""] != nil {
            try await edits.unlink(id)
            change(id) { ($0.state, $0.asset) = (.gone, nil) }
        }
        try store.removeAll("gone")
    }

    // MARK: Originals

    private func change(_ id: UInt64, _ work: (inout SyncedPhoto) -> Void) {
        guard var photo = photos[id] else { return }
        work(&photo)
        if photo == photos[id] { return }
        photos[id] = photo
        try? store?.set("photo", "\(id)", photo)
    }

    private func isWanted(_ photo: SyncPhoto) -> Bool {
        switch settings.originals {
        case .all: true
        case .albums: photo.albums.contains(where: settings.albums.contains)
        case .none: false
        }
    }

    @ObservationIgnored private var present: [UInt64: SyncPhoto] = [:]

    /// New photos are to be sent, and files that are others now.
    private func compare(_ engine: Engine, _ store: SyncStore) async throws {
        let all = try await engine.syncPhotos()
        present = Dictionary(all.map { ($0.id, $0) }) { $1 }
        for photo in all where photo.copyOf == nil {
            guard let known = photos[photo.id] else {
                if isWanted(photo) { add(photo) }
                continue
            }
            if known.state == .left, settings.originals == .albums, isWanted(photo) { add(photo) }
            // (converted, or replaced: another file is another photo to Immich)
            if known.isFreed != true, photo.bytes > 0, known.bytes != photo.bytes, known.state != .left { try await forget(photo.id) }
            if known.name != photo.name || known.bytes != photo.bytes { change(photo.id) { ($0.name, $0.bytes) = (photo.name, known.isFreed == true ? known.bytes : photo.bytes) } }
        }
        for id in photos.keys where present[id] == nil {
            // (deleted here: nothing is deleted there)
            photos[id] = nil
            try store.remove("photo", "\(id)")
        }
    }

    /// Look again which photo in Immich it is.
    private func forget(_ id: UInt64) async throws {
        try await edits?.unlink(id)
        change(id) { ($0.state, $0.sha1, $0.asset, $0.reason, $0.albums) = (.waiting, nil, nil, nil, nil) }
    }

    private func add(_ photo: SyncPhoto) {
        photos[photo.id] = SyncedPhoto(state: .waiting, name: photo.name, bytes: photo.bytes)
        try? store?.set("photo", "\(photo.id)", photos[photo.id])
    }

    /// Send these now, whatever is chosen for new photos. Failed ones are tried again.
    func sendNow(_ ids: [UInt64]) {
        for id in ids {
            if photos[id] == nil { if let photo = present[id], photo.copyOf == nil { add(photo) } } else {
                change(id) { if [.left, .failed, .gone].contains($0.state) { ($0.state, $0.reason, $0.asset, $0.tries) = (.waiting, nil, nil, nil) } }
            }
        }
        go()
    }

    func retryAll() { sendNow(photos.filter { $0.value.state == .failed }.map(\.key)) }

    /// The photo is in Immich's trash: take it out there.
    func restoreInImmich(_ id: UInt64) {
        guard let asset = photos[id]?.asset, let server else { return }
        Task {
            await library.report {
                try await servers.immich(server).restore([asset])
                change(id) { $0.state = .there }
                try await edits?.link(id, to: asset)
                changed[id] = .now
                go()
            }
        }
    }

    private func stopOriginals() {
        uploads.cancel { $0.hasPrefix(Self.prefix) }
        for (id, photo) in photos where photo.state == .sending { change(id) { $0.state = .waiting } }
    }

    private func sendOriginals(_ engine: Engine, _ edits: EditSync, _ immich: Immich) async throws {
        // (without sending, only what the server may have already is of interest, and that once)
        let mayNotSend = settings.onlyWiFi && servers.isCostly
        var seen: Set<UInt64> = []
        while !settings.isPaused {
            let room = (isInFront ? 3 : 12) - uploads.count
            let next = photos.filter { $0.value.state == .waiting && !seen.contains($0.key) && !(mayNotSend && $0.value.sha1 != nil) }.keys.sorted().prefix(20)
            seen.formUnion(next)
            if room <= 0 || next.isEmpty { break }
            var sums: [(id: String, sha1: Data)] = []
            for id in next {
                guard let path = present[id]?.path else { continue }
                do {
                    let sum = if let known = photos[id]?.sha1 { known } else { try await Task.detached(priority: .utility) { try URL(filePath: path).sha1() }.value }
                    change(id) { $0.sha1 = sum }
                    sums.append(("\(id)", sum))
                } catch { change(id) { $0.state = .failed; $0.reason = String(localized: "The original can't be read. It may be on a drive that isn't connected.") } }
            }
            let known = try await immich.known(sums)
            var sent = 0
            for (name, sum) in sums {
                guard let id = UInt64(name), let photo = photos[id], photo.state == .waiting else { continue }
                if let there = known[name] {
                    if there.isTrashed { change(id) { $0.state = .trashed; $0.asset = there.id } } else { try await arrived(id, there.id, edits, immich) }
                } else if sent < room, !mayNotSend {
                    do {
                        let upload = Self.prefix + name, body = uploads.body(for: upload), path = present[id]?.path ?? ""
                        try uploads.folder.checkRoom(for: Int(clamping: photo.bytes))
                        let sidecar = try await engine.sidecar(of: id), taken = present[id]?.captured.flatMap(EngineLibrary.date)
                        let made = try await Task.detached(priority: .utility) {
                            try immich.upload(URL(filePath: path), name: photo.name, sha1: sum, taken: taken, sidecar: sidecar.map { Data($0.utf8) }, body: body)
                        }.value
                        change(id) { $0.state = .sending; $0.tries = ($0.tries ?? 0) + 1 }
                        uploads.send(upload, made, onlyWiFi: settings.onlyWiFi)
                        sent += 1
                    } catch { change(id) { $0.state = .failed; $0.reason = text(of: error) } }
                }
            }
        }
        // those that arrived while nobody was looking
        for (id, photo) in photos where photo.state == .there && photo.asset != nil && store?.get("asset", "\(id)", as: String.self) != photo.asset {
            try await arrived(id, photo.asset ?? "", edits, immich)
        }
        if settings.makesAlbums { try await fillAlbums(immich) }
    }

    private func arrived(_ id: UInt64, _ asset: String, _ edits: EditSync, _ immich: Immich) async throws {
        try await edits.link(id, to: asset)
        if settings.archives { try? await immich.set(asset, ["visibility": "archive"]) }
        change(id) { ($0.state, $0.asset, $0.reason) = (.there, asset, nil) }
        // (another device may have edits of it, and this one had some before it was sent)
        try await edits.fetch([asset])
        changed[id] = .now
        outbox.go()
    }

    private func ended(_ name: String, _ result: Result<String, any Error>) {
        guard let id = UInt64(name.dropFirst(Self.prefix.count)) else { return }
        switch result {
        case .success(let asset): change(id) { ($0.state, $0.asset, $0.reason) = (.there, asset, nil) }
        case .failure(let error):
            // (after a new sign-in, what was on its way still has the old key)
            let passes = ((error as? ImmichError)?.passes == true || error as? ImmichError == .keyRejected) && (photos[id]?.tries ?? 0) < 6
            change(id) { $0.state = passes ? .waiting : .failed; $0.reason = passes ? nil : text(of: error) }
            if passes { problem = text(of: error); return }
        }
        go()
    }

    /// The person's albums in Immich, by name. Photos are only added there, never taken out.
    private func fillAlbums(_ immich: Immich) async throws {
        var wanted: [String: [(UInt64, String)]] = [:]
        for (id, photo) in photos where photo.state == .there {
            guard let asset = photo.asset, let own = present[id]?.albums else { continue }
            for album in own where photo.albums?.contains(album) != true { wanted[album, default: []].append((id, asset)) }
        }
        if wanted.isEmpty { return }
        let there = Dictionary(try await immich.albums().map { ($0.name, $0.id) }) { first, _ in first }
        for (name, members) in wanted {
            let album = if let known = there[name] { known } else { try await immich.makeAlbum(name).id }
            try await immich.add(members.map(\.1), to: album)
            for (id, _) in members { change(id) { $0.albums = ($0.albums ?? []).union([name]) } }
        }
    }

    #if DEBUG
    /// As when the app is closed.
    func close() {
        isReady = false
        outbox.isClosed = true
        library.follower = nil
        uploads.close()
    }
    #endif

    // MARK: For Elsewhere.swift

    func keep(_ id: UInt64, _ photo: SyncedPhoto, in store: SyncStore) throws {
        try store.set("photo", "\(id)", photo)
        photos[id] = photo
    }

    func setFreed(_ id: UInt64, _ isFreed: Bool) throws {
        guard var photo = photos[id], let store else { return }
        photo.isFreed = isFreed ? true : nil
        try keep(id, photo, in: store)
    }

    /// Where the person is in the editor. The devices near hear of it at once, the others by the server.
    func opened(_ editor: EditorModel) {
        guard isOn, let photo = editor.photo else { return }
        guard let asset = photos[photo]?.asset else { return live.tell(nil, isMoving: false) { nil } }
        let part = editor.visiblePart, name = photos[photo]?.name ?? ""
        let now = SyncPlace(asset: asset, name: name, x: part?.x, y: part?.y, width: part?.width, height: part?.height, tool: editor.tool.rawValue)
        if (place.map { $0.asset != asset || $0.tool != now.tool || $0.x != now.x || $0.width != now.width || $0.y != now.y }) ?? true {
            place = now
            wake(after: 3)
        }
        live.tell(now, isMoving: library.isDragging) { [library] in (try? await library.engine?.syncDevelop(photo)) ?? nil }
    }

    /// The other device opens what is open here, with everything that was done to it.
    func handOver(to device: SyncDevice) async {
        go()
        await work?.value
        live.handOver(to: device.id)
    }

    // MARK: Told to the person

    /// For the grid, as symbols: what is on its way, was refused, or is only in Immich.
    var marks: [UInt64: String] {
        isOn ? photos.compactMapValues { $0.isFreed == true ? "icloud" : [.waiting, .sending, .failed].contains($0.state) ? SyncText.symbol($0.state) : nil } : [:]
    }

    func count(_ state: SyncedPhoto.State) -> Int { photos.values.count { $0.state == state } }
    /// Bytes still to send, and how much of the running uploads is through.
    var remaining: UInt64 {
        photos.reduce(0) { sum, item in
            guard [.waiting, .sending].contains(item.value.state) else { return sum }
            return sum + UInt64(Double(item.value.bytes) * (1 - (uploads.parts["\(Self.prefix)\(item.key)"] ?? 0)))
        }
    }
    var isMoving: Bool { uploads.count > 0 }
    /// Lines for the list of what runs.
    var running: Int { (outbox.waiting > 0 ? 1 : 0) + (isMoving && count(.sending) > 0 ? 1 : 0) }

    #if DEBUG
    /// UI tests: `-testServer http://127.0.0.1:1234` is there from the start, with the key `test-key`; `-testSync YES` uses it for the sync.
    private static func useTestServer(_ servers: ServerModel, _ use: (String) -> Void) {
        guard let address = UserDefaults.standard.string(forKey: "testServer") else { return }
        // (or a folder with the files `address` and `key`, for a real server)
        if address.hasPrefix("/") {
            func text(_ name: String) -> String { ((try? String(contentsOf: URL(filePath: address).appending(path: name), encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
            servers.addForTests(text("address"), key: text("key"))
            if UserDefaults.standard.bool(forKey: "testSync") { use(text("address")) }
            return
        }
        servers.addForTests(address)
        if UserDefaults.standard.bool(forKey: "testSync") { use(address) }
    }
    #endif

    nonisolated deinit {}
}
