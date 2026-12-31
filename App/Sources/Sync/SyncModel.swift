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
    /// Originals go into Immich's archive, so that its timeline shows finished pictures only.
    var archives = false
    /// Devices on the same network talk to each other.
    var isLinked = true

    // (what came later is optional, so that settings of an older version can still be read)

    /// Which photos in Immich come here by themselves. `nil`: only those the person chooses.
    enum Gets: String, Codable, Sendable { case devices, everything }
    var gets: Gets?
    /// With their originals. Else a small copy to edit stays here.
    var getsOriginals: Bool?
    /// The albums here are in Immich too, with the same photos. `nil`: yes.
    var keepsAlbums: Bool?
    /// The original of a photo comes back when it is opened. `nil`: yes.
    var loadsOpened: Bool?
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
    /// ``State/left``, but only because of what is chosen for sending: it goes when that changes.
    var isUnchosen: Bool?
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
            if settings.gets != oldValue.gets { lastLook = .distantPast }
            if settings.gets == nil || settings.isPaused { stopGetting() }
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
    /// Rights the key lacks for what is turned on.
    var missingRights: [String] { lacking.filter(neededRights.contains) }
    private var lacking: [String] = []
    @ObservationIgnored private var knowsRights = false
    private static let rights = Immich.rights + [Immich.rightToReplace]
    private var neededRights: [String] { Immich.rights + (waitsForTrash ? [Immich.rightToReplace] : []) }
    /// Something is to be deleted there.
    private(set) var waitsForTrash = false
    func isMissing(_ right: String) -> Bool { lacking.contains(right) }
    /// What a key may not do is told, and all else goes on.
    private func ifAllowed(_ work: () async throws -> Void) async throws {
        do { try await work() } catch ImmichError.missingRight(let right) { if !lacking.contains(right) { lacking.append(right) } }
    }

    /// Photos whose edits can't be sent or read, and why.
    private(set) var troubles: [String: String] = [:]
    /// Photos in Immich that are to come here still, and those that can't.
    private(set) var toGet = 0
    private(set) var refused: [String: String] = [:]
    /// Why no photos come at the moment.
    private(set) var getProblem: String?
    /// How many are still to be compared with what is in Immich.
    var toCompare: Int { photos.count { $0.value.state == .left && $0.value.sha1 == nil && !unreadable.contains($0.key) } }

    @ObservationIgnored private var place: SyncPlace?
    /// What the person looks at, or looked at last.
    @ObservationIgnored private var openPhoto: UInt64?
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
        if test == nil {
            // (each UI test begins with the settings of a new installation, whatever the one before it chose)
            if UserDefaults.standard.string(forKey: "testServer")?.hasPrefix("http") == true {
                settings = SyncSettings()
                UserDefaults.standard.removeObject(forKey: "immichEverything")
            }
            Self.useTestServer(servers) { settings.server = $0 }
        }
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
                (self.knowsRights, self.albumsDue) = (false, true)
                self.outbox.retry()
                self.retryAll()
                self.go()
            }
        }
        library.asksWhere = { [weak self] in if let self { await askWhere($0) } else { {} } }
        library.follower = { [weak self] in self?.follow($0) }
        library.restoring = { [weak self] in await self?.libraryRestoring() }
        library.restored = { [weak self] in self?.libraryRestored() }
        open()
        Task {
            let running = await uploads.resume()
            outbox.resume(running)
            // (an original on a drive that was away may be there now)
            for (id, photo) in photos where photo.state == .failed && photo.sha1 == nil { change(id) { ($0.state, $0.reason) = (.waiting, nil) } }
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
        stopGetting()
        (store, edits, photos, devices, problem, lastSync) = (nil, nil, [:], [], nil, nil)
        (troubles, refused, toGet, getProblem, alive, lastLook, unreadable) = ([:], [:], 0, nil, nil, .distantPast, [])
        guard let file = storeFile else { return }
        do {
            let store = try SyncStore(file)
            self.store = store
            refused = store.all("refused")
            photos = Dictionary(store.all("photo", as: SyncedPhoto.self).compactMap { id, photo in UInt64(id).map { ($0, photo) } }) { $1 }
            (changedAll, isLibraryNew) = (true, true)
        } catch { problem = text(of: error) }
    }

    private var storeFile: URL? {
        guard let address = settings.server, let folder = library.folder ?? demoFolder else { return nil }
        return folder.appending(path: "Sync/\(Data(address.utf8).sha1.prefix(6).map { String(format: "%02x", $0) }.joined()).db")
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
        lacking = try await immich.missingRights(Self.rights)
        if missingRights.contains("asset.upload") { throw ImmichError.missingRight("asset.upload") }
        // (no round before it is clear what is not to be sent)
        isReady = false
        defer { isReady = true; go() }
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
        // (they were left out when the sync was on before)
        if present { sendNow(photos.filter { $0.value.state == .left && $0.value.isUnchosen != true }.map(\.key)) }
    }

    /// Everything stays, here and there.
    func turnOff() {
        stopOriginals()
        settings.server = nil
    }

    /// A backup is about to be put back. Nothing may be compared while the library changes: what the backup lacks would count as deleted.
    func libraryRestoring() async {
        isReady = false
        stopGetting()
        await work?.value
    }

    /// A backup was put back into the library, or could not be.
    func libraryRestored() {
        isReady = false
        Task {
            await work?.value
            stopGetting()
            // (the restored library is another folder. The list of what is in Immich came with it, unless the backup is older than the sync)
            if let store, let file = storeFile, !FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                await library.report {
                    try store.copy(to: file)
                    let new = try SyncStore(file)
                    for kind in ["was", "unwanted", "toTrash", "toRestore", "trashed", "dropped"] { try new.removeAll(kind) }
                }
            }
            open()
            if let store {
                await library.report {
                    try store.set("sync", "isRestored", true)
                    let now = Dictionary((try await library.engine?.syncPhotos() ?? []).map { ($0.id, $0) }) { $1 }
                    for (id, photo) in photos {
                        // (a photo that came after the backup may have the number of another one now)
                        let isSame = now[id].map { $0.name == photo.name && (photo.isFreed == true || $0.bytes == photo.bytes) } == true
                        // (its original is only in Immich: that must not be forgotten)
                        if isSame, photo.isFreed == true, let path = now[id]?.path, !FileManager.default.fileExists(atPath: path) { continue }
                        if isSame, photo.asset == nil { continue }
                        try store.remove("asset", "\(id)")
                        if isSame { change(id) { ($0.state, $0.sha1, $0.asset, $0.reason, $0.albums, $0.isFreed) = (.waiting, nil, nil, nil, nil, nil) } } else {
                            photos[id] = nil
                            try store.remove("photo", "\(id)")
                        }
                    }
                }
            }
            outbox.libraryReplaced()
            (isLibraryNew, changedAll, asksForEverything, lastLook, isReady) = (true, true, true, .distantPast, true)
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
            let isShared = hasMore || devices.contains { $0.time > .now - 15 * 60 }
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
            if store.get("sync", "isRestored", as: Bool.self) == true {
                try await edits.forgetStates()
                try store.remove("sync", "isRestored")
            }
            if isLibraryNew {
                isLibraryNew = false
                try await compare(engine, store)
            }
            // (an app update may need more, and an older key does not have it)
            if !knowsRights { (lacking, knowsRights) = (try await immich.missingRights(Self.rights), true) }
            waitsForTrash = !["toTrash", "toRestore"].allSatisfy { store.all($0, as: UInt64.self).isEmpty }
            try await ifAllowed { try await self.mirrorDeleted(immich, edits) }
            if lastLook < .now - max(settings.gets == .everything ? 300 : 3600, lookTook * 30) { try await lookAtAll(engine, store, edits, immich) }
            hasMoreToSend = settings.isPaused ? false : try await sendOriginals(engine, edits, immich)
            if albumsDue, settings.keepsAlbums != false { try await ifAllowed { try await self.matchAlbums(immich) } }
            try await syncEdits(edits)
            hasMore = try await compareLeft(edits, immich)
            if await edits.hasMore { hasMore = true }
            // (in between, what is edited here goes out)
            if hasMore, isInFront { isAskedAgain = true }
            // (when the app is left, as many as iPadOS gives time for)
            if hasMoreToSend, UIApplication.shared.backgroundTimeRemaining > 6 { isAskedAgain = true }
            (problem, needsKey, lastSync) = (nil, false, .now)
            if toSend == 0, sentCount > 0 { sentCount = 0 }
            get(edits)
        } catch is CancellationError {
        } catch {
            if (error as? ImmichError)?.passes == true { servers.forgetWay(to: server) }
            (problem, needsKey, hasMore) = (text(of: error), error as? ImmichError == .keyRejected, false)
            Self.log.error("\(String(describing: error), privacy: .public)")
        }
    }
    static let log = Logger(subsystem: "io.github.xrtce.lightcraft", category: "sync")

    /// The engine's number for the presets, albums and brackets that were compared last.
    @ObservationIgnored private var shelfStamp: UInt64?

    private func syncEdits(_ edits: EditSync) async throws {
        let due = changedAll ? nil : Array(changed.keys), before = changed
        let isDue = if due?.isEmpty != true { true } else { await edits.hasUnsent }
        if isDue, !library.isDragging {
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
        try await edits.list(exports: outbox.exported(on: settings.server ?? ""))
        troubles = await edits.troubles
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
        for (id, asset) in try await edits.takeGone() where photos[id]?.asset == asset { change(id) { ($0.state, $0.asset) = (.gone, nil) } }
    }

    // MARK: Comparing with all of Immich

    /// Everything in the account, the newest first, as it was at the last look.
    @ObservationIgnored private(set) var alive: [Immich.Listed]?
    @ObservationIgnored private(set) var lastLook = Date.distantPast
    @ObservationIgnored private var lookTook = 0.0
    @ObservationIgnored private var hasMore = false
    /// Originals that could not be read since the start, as on a drive that is not connected.
    private var unreadable: Set<UInt64> = []

    /// Other apps and people change things in Immich without a word: photos appear, go to the trash and come back.
    private func lookAtAll(_ engine: Engine, _ store: SyncStore, _ edits: EditSync, _ immich: Immich) async throws {
        let before = photos, start = Date.now, all = try await immich.all()
        (alive, lastLook, lookTook) = (all, .now, Date.now.timeIntervalSince(start))
        let byID = Dictionary(all.map { ($0.id, $0) }) { first, _ in first }
        let bySum = Dictionary(all.compactMap { one in one.sha1.map { ($0, one) } }) { $0.isTrashed ? $1 : $0 }
        for (id, photo) in before where photos[id] == photo && present[id] != nil {
            switch photo.state {
            case .there, .trashed:
                guard let asset = photo.asset else { continue }
                if let there = byID[asset] {
                    if there.isTrashed != (photo.state == .trashed) { change(id) { $0.state = there.isTrashed ? .trashed : .there } }
                } else if let sum = photo.sha1, let other = bySum[sum], !other.isTrashed {
                    // (deleted, and sent there again by somebody)
                    try await link(id, to: other.id, edits)
                } else {
                    // (the list may miss one that moved while it was read)
                    do { _ = try await immich.details(asset) } catch ImmichError.notFound {
                        try await edits.unlink(id)
                        change(id) { ($0.state, $0.asset) = (.gone, nil) }
                    }
                }
            case .left, .gone, .failed:
                if let sum = photo.sha1, let there = bySum[sum], !there.isTrashed { try await link(id, to: there.id, edits) }
            case .waiting, .sending: break
            }
        }
        try await adopt(all, engine, immich, edits)
    }

    private func link(_ id: UInt64, to asset: String, _ edits: EditSync) async throws {
        try await edits.link(id, to: asset)
        change(id) { ($0.state, $0.asset, $0.reason) = (.there, asset, nil) }
        try await edits.fetch([asset])
        changed[id] = .now
    }

    /// Photos of a library that was put back, as from a backup on a new iPad, whose originals were only in Immich: nothing here says so.
    private func adopt(_ all: [Immich.Listed], _ engine: Engine, _ immich: Immich, _ edits: EditSync) async throws {
        guard let home = library.folder?.deletingLastPathComponent().standardizedFileURL.path(percentEncoded: false) else { return }
        let names = Dictionary(grouping: all.filter { !$0.isTrashed && $0.sha1 != nil }, by: \.name)
        for (id, photo) in present where photo.copyOf == nil && photos[id]?.isFreed != true && photos[id]?.state != .there {
            guard URL(filePath: photo.path).standardizedFileURL.path(percentEncoded: false).hasPrefix(home), !FileManager.default.fileExists(atPath: photo.path) else { continue }
            var same: [Immich.Listed] = []
            for one in names[photo.name] ?? [] where try await immich.details(one.id).bytes == Int(clamping: photo.bytes) { same.append(one) }
            guard same.count == 1, let one = same.first, let store else { continue }
            try keep(id, SyncedPhoto(state: .there, name: photo.name, bytes: photo.bytes, sha1: one.sha1, asset: one.id, isFreed: true), in: store)
            try await link(id, to: one.id, edits)
        }
    }

    /// Photos that are not to be sent may be in Immich already, from a phone or another device. Then they are the same photo, and
    /// their edits travel. Some at a time; `true`: there are more.
    private func compareLeft(_ edits: EditSync, _ immich: Immich) async throws -> Bool {
        if settings.isPaused { return false }
        let some = photos.filter { $0.value.state == .left && $0.value.sha1 == nil && !unreadable.contains($0.key) }.keys.sorted()
        var sums: [(id: String, sha1: Data)] = []
        let start = Date.now
        var tried = 0
        for id in some.prefix(200) {
            tried += 1
            guard let path = present[id]?.path, let sum = try? await Task.detached(priority: .utility, operation: { try URL(filePath: path).sha1() }).value else { unreadable.insert(id); continue }
            sums.append(("\(id)", sum))
            if start < .now - 5 { break }
        }
        let known = try await immich.known(sums)
        for (name, sum) in sums {
            guard let id = UInt64(name), photos[id]?.state == .left else { continue }
            if let there = known[name], !there.isTrashed { try await link(id, to: there.id, edits) }
            change(id) { $0.sha1 = sum }
        }
        return some.count > tried
    }

    // MARK: Originals

    func change(_ id: UInt64, _ work: (inout SyncedPhoto) -> Void) {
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

    @ObservationIgnored private(set) var present: [UInt64: SyncPhoto] = [:]
    @ObservationIgnored private(set) var ownAlbums: [UInt64: String] = [:]
    /// Something changed that albums in Immich may have to follow.
    @ObservationIgnored var albumsDue = true
    @ObservationIgnored private var hasMoreToSend = false

    /// New photos are to be sent, and files that are others now.
    private func compare(_ engine: Engine, _ store: SyncStore) async throws {
        let all = try await engine.syncPhotos()
        present = Dictionary(all.map { ($0.id, $0) }) { $1 }
        ownAlbums = Dictionary(try await engine.syncAlbums().map { ($0.id, $0.name) }) { $1 }
        albumsDue = true
        for photo in all where photo.copyOf == nil {
            guard let known = photos[photo.id] else {
                // (back from Recently Deleted: what was known of it still holds)
                if var was: SyncedPhoto = store.get("was", "\(photo.id)"), was.name == photo.name, was.isFreed == true || was.bytes == photo.bytes {
                    if was.state == .sending { was.state = .waiting }
                    if let asset = was.asset {
                        try store.remove("toTrash", asset)
                        // (it went to Immich's trash with the one here, and comes back with it)
                        if store.get("trashed", asset, as: Bool.self) == true { try store.set("toRestore", asset, photo.id) }
                    }
                    try keep(photo.id, was, in: store)
                    if was.state != .trashed, let asset = was.asset { try await edits?.link(photo.id, to: asset); changed[photo.id] = .now }
                } else { add(photo, isWanted: isWanted(photo)) }
                try store.remove("was", "\(photo.id)")
                try store.remove("dropped", "\(photo.id)")
                continue
            }
            if known.state == .left, settings.originals == .albums || known.isUnchosen == true, isWanted(photo) { add(photo) }
            // (converted, or replaced: another file is another photo to Immich)
            if known.isFreed != true, photo.bytes > 0, known.bytes != photo.bytes, known.state != .left { try await forget(photo.id) }
            if known.name != photo.name || known.bytes != photo.bytes { change(photo.id) { ($0.name, $0.bytes) = (photo.name, known.isFreed == true ? known.bytes : photo.bytes) } }
        }
        for id in photos.keys where present[id] == nil {
            // (it may come back, and its original may be only there)
            uploads.cancel { $0 == "\(Self.prefix)\(id)" }
            try store.set("was", "\(id)", photos[id])
            try await edits?.deletedHere(id)
            photos[id] = nil
            try store.remove("photo", "\(id)")
        }
    }

    /// Look again which photo in Immich it is.
    func forget(_ id: UInt64) async throws {
        try await edits?.unlink(id)
        change(id) { ($0.state, $0.sha1, $0.asset, $0.reason, $0.albums) = (.waiting, nil, nil, nil, nil) }
    }

    private func add(_ photo: SyncPhoto, isWanted: Bool = true) {
        photos[photo.id] = SyncedPhoto(state: isWanted ? .waiting : .left, name: photo.name, bytes: photo.bytes, sha1: photos[photo.id]?.sha1, isUnchosen: isWanted ? nil : true)
        try? store?.set("photo", "\(photo.id)", photos[photo.id])
    }

    /// Send these now, whatever is chosen for new photos. Failed ones are tried again.
    func sendNow(_ ids: [UInt64]) {
        let all = originals(ids)
        func mark() {
            for id in all {
                if photos[id] == nil { if let photo = present[id] { add(photo) } } else {
                    change(id) { if Self.unsent.contains($0.state) { ($0.state, $0.reason, $0.asset, $0.tries, $0.isUnchosen) = (.waiting, nil, nil, nil, nil) } }
                }
            }
        }
        // (one write for thousands of photos)
        if let store { try? store.together(mark) } else { mark() }
        go()
    }

    private static let unsent: Set<SyncedPhoto.State> = [.left, .failed, .gone]

    /// Whether ``sendNow(_:)`` has anything to do for these.
    func canSend(_ ids: [UInt64]) -> Bool {
        isOn && ids.contains { photos[present[$0]?.copyOf ?? $0].map { Self.unsent.contains($0.state) } == true }
    }

    /// A copy has the file of its original.
    private func originals(_ ids: [UInt64]) -> Set<UInt64> { Set(ids.map { present[$0]?.copyOf ?? $0 }) }

    /// Those that were here before the sync, or were not chosen for it. What somebody deleted in Immich is not among them.
    var left: [UInt64] { photos.filter { $0.value.state == .left }.map(\.key) }

    func retryAll() {
        Task { await edits?.retry(); go() }
        sendNow(photos.filter { $0.value.state == .failed }.map(\.key))
    }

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

    /// Bytes that lie ready for iPadOS to send.
    private var queued: UInt64 { photos.values.reduce(0) { $0 + ($1.state == .sending ? $1.bytes : 0) } }

    /// Hands originals to iPadOS, many ahead: it sends them by itself, also while the app is closed, but wakes the app seldom for more. Each
    /// needs a copy of its file until it is sent, so storage sets the limit. `true`: there is more to do at once.
    private func sendOriginals(_ engine: Engine, _ edits: EditSync, _ immich: Immich) async throws -> Bool {
        // (without sending, only what the server may have already is of interest, and that once)
        let mayNotSend = settings.onlyWiFi && servers.isCostly
        var seen: Set<UInt64> = [], ready = queued, handed = 0, isFull = false
        while !settings.isPaused, !isFull, handed < 20 {
            let first = openPhoto.flatMap { photos[$0]?.state == .waiting && !seen.contains($0) ? $0 : nil }
            let room = max(Self.ahead - uploads.count(Self.prefix), first == nil ? 0 : 1)
            let next = photos.filter { $0.value.state == .waiting && !seen.contains($0.key) && !(mayNotSend && $0.value.sha1 != nil) }.keys.sorted { ($0 != first ? 1 : 0, $0) < ($1 != first ? 1 : 0, $1) }.prefix(20)
            seen.formUnion(next)
            if room <= 0 || next.isEmpty { break }
            var sums: [(id: String, sha1: Data)] = []
            for id in next {
                guard let path = present[id]?.path else { continue }
                do {
                    let sum = if let known = photos[id]?.sha1 { known } else { try await Task.detached(priority: .utility) { try URL(filePath: path).sha1() }.value }
                    change(id) { $0.sha1 = sum }
                    sums.append(("\(id)", sum))
                } catch {
                    // (it may have been got from Immich and freed at this moment)
                    if photos[id]?.state == .waiting { change(id) { $0.state = .failed; $0.reason = String(localized: "The original can't be read. It may be on a drive that isn't connected.") } }
                }
            }
            let known = try await immich.known(sums)
            var sent = 0
            for (name, sum) in sums {
                guard let id = UInt64(name), let photo = photos[id], photo.state == .waiting else { continue }
                if let there = known[name] {
                    if there.isTrashed { change(id) { $0.state = .trashed; $0.asset = there.id } } else { try await arrived(id, there.id, edits, immich) }
                } else if photo.isFreed == true {
                    // (it was only there, and is not any more)
                    change(id) { ($0.state, $0.asset) = (.gone, nil) }
                } else if sent < room, !mayNotSend, !isFull {
                    if uploads.count(Self.prefix) >= 3, ready + photo.bytes > 20_000_000_000 || (try? uploads.folder.checkRoom(for: Int(clamping: photo.bytes) + 5_000_000_000)) == nil {
                        isFull = true
                        continue
                    }
                    do {
                        let upload = Self.prefix + name, body = uploads.body(for: upload), path = present[id]?.path ?? ""
                        try uploads.folder.checkRoom(for: Int(clamping: photo.bytes))
                        let sidecar = try await engine.sidecar(of: id), taken = present[id]?.captured.flatMap(EngineLibrary.date)
                        let made = try await Task.detached(priority: .utility) {
                            try immich.upload(URL(filePath: path), name: photo.name, sha1: sum, taken: taken, sidecar: sidecar.map { Data($0.utf8) }, body: body)
                        }.value
                        change(id) { $0.state = .sending; $0.tries = ($0.tries ?? 0) + 1 }
                        uploads.send(upload, made, onlyWiFi: settings.onlyWiFi, isFirst: id == openPhoto)
                        sent += 1
                        handed += 1
                        ready += photo.bytes
                    } catch { change(id) { $0.state = .failed; $0.reason = text(of: error) } }
                }
            }
        }
        // those that arrived while nobody was looking
        for (id, photo) in photos where photo.state == .there && photo.asset != nil && store?.get("asset", "\(id)", as: String.self) != photo.asset {
            try await arrived(id, photo.asset ?? "", edits, immich)
        }
        return handed >= 20 && !isFull
    }
    /// So many uploads are handed to iPadOS at most.
    private static let ahead = 500

    private func arrived(_ id: UInt64, _ asset: String, _ edits: EditSync, _ immich: Immich) async throws {
        try await edits.link(id, to: asset)
        // (a photo that was there already stays where the person sees it)
        if settings.archives, photos[id]?.tries ?? 0 > 0 { try? await immich.set(asset, ["visibility": "archive"]) }
        if photos[id]?.state != .there { sentCount += 1 }
        change(id) { ($0.state, $0.asset, $0.reason) = (.there, asset, nil) }
        albumsDue = true
        // (another device may have edits of it, and this one had some before it was sent)
        try await edits.fetch([asset])
        changed[id] = .now
        outbox.go()
    }

    private func ended(_ name: String, _ result: Result<String, any Error>) {
        guard let id = UInt64(name.dropFirst(Self.prefix.count)) else { return }
        switch result {
        case .success(let asset):
            if photos[id] != nil {
                sentCount += 1
                change(id) { ($0.state, $0.asset, $0.reason) = (.there, asset, nil) }
            } else if let store, var was: SyncedPhoto = store.get("was", "\(id)") {
                // (deleted here in the moment it arrived)
                (was.state, was.asset) = (.there, asset)
                try? store.set("was", "\(id)", was)
                if store.get("dropped", "\(id)", as: Bool.self) == true { try? store.set("toTrash", asset, id) }
            }
        case .failure(let error):
            // (after a new sign-in, what was on its way still has the old key)
            let passes = ((error as? ImmichError)?.passes == true || error as? ImmichError == .keyRejected) && (photos[id]?.tries ?? 0) < 6
            change(id) { $0.state = passes ? .waiting : .failed; $0.reason = passes ? nil : text(of: error) }
            if passes { problem = text(of: error); return }
        }
        go()
    }

    #if DEBUG
    /// As when the app is closed.
    func close() {
        isReady = false
        outbox.isClosed = true
        library.follower = nil
        stopGetting()
        uploads.close()
    }
    #endif

    // MARK: Getting photos by themselves

    @ObservationIgnored private var getting: Task<Void, Never>?
    @ObservationIgnored private var lastGet = Date.distantPast
    private func stopGetting() {
        getting?.cancel()
        (getting, lastGet) = (nil, .distantPast)
        (toGet, getProblem) = (0, nil)
    }

    /// Get what is in Immich and not here, one photo after another, beside everything else.
    private func get(_ edits: EditSync) {
        guard let gets = settings.gets, !settings.isPaused, getting == nil, lastGet < .now - 60, !(settings.onlyWiFi && servers.isCostly) else { return }
        getting = Task {
            defer { if !Task.isCancelled { (getting, lastGet) = (nil, .now) } }
            do {
                let wanted = try await elsewhere(gets == .everything).filter { refused[$0] == nil }, unwanted = await edits.unwanted
                let all = wanted.filter { !unwanted.contains($0) }
                (toGet, getProblem) = (all.count, nil)
                for asset in all {
                    if settings.onlyWiFi && servers.isCostly { return }
                    // (one import at a time: the person's own goes first)
                    while library.tasks.contains(where: { $0.kind == "import" }) || library.isDragging { try await Task.sleep(for: .seconds(1)) }
                    try Task.checkCancellation()
                    do { try await fetch(asset, small: settings.getsOriginals != true, quiet: true) } catch {
                        if error is CancellationError || error is NoRoom || (error as? ImmichError)?.stopsAll == true { throw error }
                        // (gone there meanwhile: the next look tells)
                        if error as? ImmichError != .notFound {
                            try store?.set("refused", asset, text(of: error))
                            refused[asset] = text(of: error)
                        }
                    }
                    toGet = max(0, toGet - 1)
                }
            } catch is CancellationError {} catch { getProblem = text(of: error) }
        }
    }

    /// Photos that could not be got: once more.
    func getRefused() {
        refused = [:]
        try? store?.removeAll("refused")
        lastGet = .distantPast
        go()
    }

    // MARK: For Elsewhere.swift

    @ObservationIgnored var fetching: [String: Task<UInt64, any Error>] = [:]
    /// Photos a device told of that the last look did not find.
    @ObservationIgnored var missed: Set<String> = []

    /// Look at the whole account now.
    func look() async throws {
        guard let engine = library.engine, let store, let edits else { return }
        try await lookAtAll(engine, store, edits, immich())
    }

    /// Changed here: it is to be sent.
    func edited(_ id: UInt64) {
        changed[id] = .now
        wake(after: 2)
    }

    /// Originals that are only in Immich, and there in the trash or gone.
    var atRisk: [UInt64] { photos.filter { $0.value.isFreed == true && [.trashed, .gone].contains($0.value.state) }.map(\.key) }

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
    func opened(_ photo: UInt64, part: Part? = nil, tool: EditTool = .adjust) {
        guard isOn else { return }
        let isNew = openPhoto != photo
        openPhoto = photo
        guard let asset = photos[photo]?.asset else {
            // (the others can show it as soon as it is there, so it goes before the many that wait)
            if isNew { uploads.hurry("\(Self.prefix)\(photo)"); if photos[photo]?.state == .waiting { go() } }
            return live.tell(nil, isMoving: false) { nil }
        }
        let name = photos[photo]?.name ?? ""
        let now = SyncPlace(asset: asset, name: name, x: part?.x, y: part?.y, width: part?.width, height: part?.height, tool: tool.rawValue)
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

    /// For the grid, as symbols: where the original is. On both, only here, only in Immich, or on its way.
    var marks: [UInt64: String] {
        isOn ? photos.mapValues { $0.isFreed == true ? "icloud.fill" : [.trashed, .gone].contains($0.state) ? SyncText.symbol(nil) : SyncText.symbol($0.state) } : [:]
    }
    /// Originals that are on their way back.
    var loading: Set<UInt64> = []
    @ObservationIgnored var isFreeing = false

    func count(_ state: SyncedPhoto.State) -> Int { photos.values.count { $0.state == state } }
    /// How many arrived since there was nothing to send last.
    private(set) var sentCount = 0
    var sentPart: Double {
        // (one that is through still waits for the server to say so)
        let part = uploads.parts.reduce(0) { $1.key.hasPrefix(Self.prefix) ? $0 + 0.8 * $1.value : $0 }
        return min((Double(sentCount) + part) / Double(max(sentCount + toSend, 1)), 1)
    }
    var toSend: Int { count(.waiting) + count(.sending) }
    /// Those iPadOS sends at the moment, and how much of each is through.
    var underWay: [(id: UInt64, name: String, part: Double)] {
        uploads.parts.compactMap { key, part in
            guard part > 0, key.hasPrefix(Self.prefix), let id = UInt64(key.dropFirst(Self.prefix.count)), let photo = photos[id] else { return nil }
            return (id, photo.name, part)
        }.sorted { $0.id < $1.id }
    }
    /// Bytes still to send, and how much of the running uploads is through.
    var remaining: UInt64 {
        photos.reduce(0) { sum, item in
            guard [.waiting, .sending].contains(item.value.state) else { return sum }
            return sum + UInt64(Double(item.value.bytes) * (1 - (uploads.parts["\(Self.prefix)\(item.key)"] ?? 0)))
        }
    }
    var isMoving: Bool { uploads.count > 0 }
    /// Lines for the list of what runs.
    var running: Int { (outbox.waiting > 0 ? 1 : 0) + (count(.sending) > 0 ? 1 : 0) }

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
