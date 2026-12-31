import Foundation
import Observation

/// Where in Immich an export goes, and how.
nonisolated struct ImmichTarget: Codable, Equatable, Hashable, Sendable {
    /// Which server.
    var server: String
    /// Empty: into no album.
    var album = ""
    /// `nil`: an album of that name is made, unless there is one.
    var albumID: String?
    /// Exports of the same photo made before are replaced.
    var replaces = true
}

/// Finished exports until Immich has them. They are rendered once, and kept on this iPad until the server has the same bytes;
/// every step after that can be repeated without a second copy.
@Observable
final class Outbox {
    nonisolated struct Parcel: Codable, Identifiable, Sendable, Equatable {
        let id: String
        var target: ImmichTarget
        var made = Date.now
        var total: Int
        /// The person was told that all of it is there.
        var isTold = false
        var notes: [String] = []
    }

    nonisolated struct Item: Codable, Identifiable, Sendable, Equatable {
        enum Step: String, Codable { case waiting, sending, sent, failed }
        let id: String
        let parcel: String
        /// Below the outbox.
        let file: String
        let name: String
        let bytes: Int
        let photo: UInt64
        let preset: String?
        /// For the server's timeline, when the file does not say.
        var taken: Date?
        var step = Step.waiting
        var sha1: Data?
        var asset: String?
        var reason: String?
        /// Sent at least once: when the server has these bytes, they may be from here.
        var tries = 0
        /// They were there before.
        var wasThere = false
    }

    /// An export that is in Immich: a later one of the same photo can take its place.
    nonisolated struct Exported: Codable, Sendable, Equatable { let asset: String; let preset: String?; let name: String; var time = Date.now; var album: String? }

    let folder: URL

    private(set) var parcels: [Parcel] = []
    private(set) var items: [Item] = []
    /// Why nothing moves at the moment.
    private(set) var pause: String?
    /// A parcel that has just arrived whole, until the person has seen it.
    var arrived: Parcel?

    @ObservationIgnored private let store: SyncStore?
    @ObservationIgnored private let uploads: Uploads
    @ObservationIgnored private let servers: ServerModel
    /// The photo's original on a server, once it is there.
    @ObservationIgnored var original: (UInt64, _ server: String) -> String? = { _, _ in nil }
    @ObservationIgnored var isInFront = true

    static let prefix = "x:"

    private static let standard: URL = {
        #if DEBUG
        // (a test's exports lie with its library, and go with the demo's)
        if UserDefaults.standard.string(forKey: "testLibrary") != nil || Engine.libraryFolder == nil {
            return (Engine.libraryFolder ?? .temporaryDirectory.appending(path: UUID().uuidString)).appending(path: "Outbox", directoryHint: .isDirectory)
        }
        #endif
        return .applicationSupportDirectory.appending(path: "Outbox", directoryHint: .isDirectory)
    }()

    init(uploads: Uploads, servers: ServerModel, folder: URL = Outbox.standard) {
        (self.uploads, self.servers, self.folder) = (uploads, servers, folder)
        var folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // (what is in it is on its way elsewhere)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        store = try? SyncStore(folder.appending(path: "outbox.db"))
        parcels = (store?.all("parcel", as: Parcel.self).values).map { $0.sorted { $0.made > $1.made } } ?? []
        items = (store?.all("item", as: Item.self).values).map { $0.sorted { $0.id < $1.id } } ?? []
    }

    private func url(_ item: Item) -> URL { folder.appending(path: item.file) }
    func items(of parcel: Parcel) -> [Item] { items.filter { $0.parcel == parcel.id } }
    var waiting: Int { items.count { $0.step != .failed } }
    var failed: Int { items.count { $0.step == .failed } }

    /// 0 to 1, of all that is on its way.
    var progress: Double {
        let open = Set(items.map(\.parcel)), all = parcels.filter { open.contains($0.id) }.reduce(0) { $0 + $1.total }
        guard all > 0 else { return 1 }
        let left = items.reduce(0.0) { $0 + ($1.step == .sent ? 0.05 : 1 - 0.95 * (uploads.parts[Self.prefix + $1.id] ?? 0)) }
        return max(0, 1 - left / Double(all))
    }

    // MARK: In

    /// A folder to export into. Without ``add(_:from:to:)`` it is taken away at the next start.
    func newFolder() throws -> URL {
        let folder = folder.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func add(_ report: ExportReport, from folder: URL, to target: ImmichTarget, taken: [UInt64: Date] = [:]) throws {
        guard let store else { throw Problem(String(localized: "The outbox can't be written.")) }
        let id = folder.lastPathComponent, base = self.folder.standardizedFileURL.path(percentEncoded: false)
        let files = report.files.filter { $0.pathExtension.lowercased() != "xmp" }
        guard !files.isEmpty else { return }
        let new = files.enumerated().map { i, file in
            let path = file.standardizedFileURL.path(percentEncoded: false), origin = report.origins[file]
            return Item(
                id: "\(id)-\(String(format: "%05d", i))", parcel: id, file: String(path.dropFirst(base.count)).trimmingCharacters(in: ["/"]), name: file.lastPathComponent,
                bytes: (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0, photo: origin?.photo ?? 0, preset: origin?.preset, taken: origin.flatMap { taken[$0.photo] })
        }
        let parcel = Parcel(id: id, target: target, total: new.count)
        try store.together {
            try store.set("parcel", id, parcel)
            for item in new { try store.set("item", item.id, item) }
        }
        parcels.insert(parcel, at: 0)
        items += new
        go()
    }

    /// Give up what has not arrived. The photos and their edits stay.
    func discard(_ parcel: Parcel) {
        let gone = Set(items(of: parcel).map { Self.prefix + $0.id })
        uploads.cancel { gone.contains($0) }
        for item in items(of: parcel) { drop(item) }
        parcels.removeAll { $0.id == parcel.id }
        try? store?.remove("parcel", parcel.id)
        try? FileManager.default.removeItem(at: folder.appending(path: parcel.id))
    }

    func retry(_ parcel: Parcel? = nil) {
        for item in items where item.step == .failed && (parcel == nil || item.parcel == parcel?.id) { change(item.id) { $0.step = $0.asset == nil ? .waiting : .sent; $0.reason = nil; $0.tries = min($0.tries, 1) } }
        go()
    }

    // MARK: Out

    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var isAskedAgain = false
    @ObservationIgnored private var tries = 0
    @ObservationIgnored var isClosed = false

    /// After a start: what iPadOS did not go on with is sent again. `running`: the uploads it has.
    func resume(_ running: Set<String>) {
        for item in items where item.step == .sending && !running.contains(Self.prefix + item.id) { change(item.id) { $0.step = .waiting } }
        let known = Set(parcels.map(\.id))
        for folder in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            if UUID(uuidString: folder.lastPathComponent) != nil, !known.contains(folder.lastPathComponent) { try? FileManager.default.removeItem(at: folder) }
        }
        go()
    }

    /// Do what can be done now. Comes back by itself while something waits.
    func go() {
        guard !isClosed, work == nil else { isAskedAgain = true; return }
        guard items.contains(where: { $0.step == .waiting || $0.step == .sent }) || !later.isEmpty else { return }
        work = Task {
            repeat {
                isAskedAgain = false
                await round()
            } while isAskedAgain
            work = nil
            if pause != nil { goLater() } else { tries = 0 }
        }
    }

    @ObservationIgnored private var pausing: Task<Void, Never>?

    private func goLater() {
        guard pausing == nil else { return }
        let wait = waits[min(tries, waits.count - 1)]
        tries += 1
        pausing = Task {
            try? await Task.sleep(for: wait)
            pausing = nil
            go()
        }
    }
    @ObservationIgnored var waits: [Duration] = [.seconds(5), .seconds(15), .seconds(60), .seconds(300)]

    /// Returns when nothing is left to do but wait for uploads.
    func settle() async { await work?.value }

    func ended(_ id: String, _ result: Result<String, any Error>) {
        let id = String(id.dropFirst(Self.prefix.count))
        switch result {
        case .success(let asset): change(id) { $0.step = .sent; $0.asset = asset }
        case .failure(let error):
            // (what breaks off again and again will not get through by itself)
            // (after a new sign-in, what was on its way still has the old key)
            let passes = ((error as? ImmichError)?.passes == true || error as? ImmichError == .keyRejected) && (items.first { $0.id == id }?.tries ?? 0) < 6
            change(id) { $0.step = passes ? .waiting : .failed; $0.reason = passes ? nil : text(of: error) }
            if passes {
                pause = text(of: error)
                return goLater()
            }
        }
        go()
    }

    private func change(_ id: String, _ work: (inout Item) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        work(&items[i])
        try? store?.set("item", id, items[i])
    }

    private func drop(_ item: Item) {
        try? store?.remove("item", item.id)
        items.removeAll { $0.id == item.id }
        try? FileManager.default.removeItem(at: url(item))
    }

    private func round() async {
        var problem: String?
        for address in Set(parcels.map(\.target.server)) {
            let mine = Set(parcels.filter { $0.target.server == address }.map(\.id))
            guard items.contains(where: { mine.contains($0.parcel) && ($0.step == .waiting || $0.step == .sent) }) || later.contains(where: { $0.value.server == address }) else { continue }
            guard let server = servers.server(address) else {
                for item in items where mine.contains(item.parcel) && item.step != .failed { change(item.id) { $0.step = .failed; $0.reason = String(localized: "This server was removed from the app.") } }
                continue
            }
            do {
                let immich = try await servers.immich(server)
                try await send(mine, immich)
                try await file(mine, immich)
                try await stackLate(address, immich)
            } catch let error as ImmichError where error.passes {
                servers.forgetWay(to: server)
                problem = text(of: error)
            } catch {
                for item in items where mine.contains(item.parcel) && (item.step == .waiting || item.step == .sent) { change(item.id) { $0.step = .failed; $0.reason = text(of: error) } }
            }
        }
        pause = problem
        for parcel in parcels where !parcel.isTold && items(of: parcel).isEmpty { arrive(parcel) }
    }

    private func arrive(_ parcel: Parcel) {
        try? FileManager.default.removeItem(at: folder.appending(path: parcel.id))
        guard let i = parcels.firstIndex(of: parcel) else { return }
        parcels[i].isTold = true
        try? store?.set("parcel", parcel.id, parcels[i])
        arrived = parcels[i]
        // (the last ones stay, for a link to their album)
        for old in parcels.filter(\.isTold).dropFirst(20) {
            parcels.removeAll { $0.id == old.id }
            try? store?.remove("parcel", old.id)
        }
    }

    /// Compare with what the server has, and hand the rest to iPadOS.
    private func send(_ parcels: Set<String>, _ immich: Immich) async throws {
        while true {
            let room = (isInFront ? 3 : 12) - uploads.count(Self.prefix)
            let next = items.filter { parcels.contains($0.parcel) && $0.step == .waiting }.prefix(max(0, room))
            if next.isEmpty { return }
            var sums: [(id: String, sha1: Data)] = []
            for item in next {
                do {
                    let file = url(item)
                    let sum = if let known = item.sha1 { known } else { try await Task.detached { try file.sha1() }.value }
                    change(item.id) { $0.sha1 = sum }
                    sums.append((item.id, sum))
                } catch { change(item.id) { $0.step = .failed; $0.reason = String(localized: "The exported file can't be read. Export the photo again.") } }
            }
            let known = try await immich.known(sums)
            for (id, sum) in sums {
                if let there = known[id] {
                    if there.isTrashed { try await immich.restore([there.id]) }
                    change(id) { ($0.step, $0.asset, $0.wasThere) = (.sent, there.id, $0.tries == 0) }
                } else if let item = items.first(where: { $0.id == id }) {
                    do {
                        let name = Self.prefix + id, file = url(item), body = uploads.body(for: name)
                        try uploads.folder.checkRoom(for: item.bytes)
                        let upload = try await Task.detached { try immich.upload(file, name: item.name, sha1: sum, taken: item.taken, body: body) }.value
                        // (given up meanwhile)
                        guard items.contains(where: { $0.id == id }) else { try? FileManager.default.removeItem(at: body); continue }
                        change(id) { $0.step = .sending; $0.tries += 1 }
                        uploads.send(name, upload, onlyWiFi: false, isFirst: true)
                    } catch { change(id) { $0.step = .failed; $0.reason = text(of: error) } }
                }
            }
        }
    }

    /// What has arrived goes into its album and onto its original. Only then the file here is given up.
    private func file(_ mine: Set<String>, _ immich: Immich) async throws {
        for item in items where mine.contains(item.parcel) && item.step == .sent {
            guard let asset = item.asset, let parcel = parcels.first(where: { $0.id == item.parcel }) else { continue }
            do {
                try await add(asset, for: parcel, immich)
                let address = parcel.target.server
                let old = exports(of: item.photo, on: address).last { $0.preset == item.preset && $0.asset != asset }
                // (never the person's own photo)
                let raw = original(item.photo, address)
                if parcel.target.replaces, let old, old.asset != raw {
                    try await replace(old.asset, by: asset, in: parcel, immich)
                } else if item.photo > 0 {
                    if let raw { try await stack(asset, on: raw, immich) } else { try await stackLater(asset, item.photo, address) }
                }
                let isOurs = asset != raw && (!item.wasThere || exports(of: item.photo, on: address).contains { $0.asset == asset })
                if isOurs { try remember(Exported(asset: asset, preset: item.preset, name: item.name, album: parcel.target.album.isEmpty ? nil : parcel.target.album), of: item.photo, on: address, instead: parcel.target.replaces ? old?.asset : nil) }
                drop(item)
            } catch let error as ImmichError where !error.passes {
                change(item.id) { $0.step = .failed; $0.reason = text(of: error) }
            }
        }
    }

    private func add(_ asset: String, for parcel: Parcel, _ immich: Immich) async throws {
        guard let album = try await album(of: parcel, immich) else { return }
        do { try await immich.add([asset], to: album) } catch ImmichError.notFound {
            // (the album was deleted there meanwhile)
            guard let i = parcels.firstIndex(where: { $0.id == parcel.id }) else { return }
            parcels[i].target.albumID = nil
            if let again = try await self.album(of: parcels[i], immich) { try await immich.add([asset], to: again) }
        }
    }

    private func album(of parcel: Parcel, _ immich: Immich) async throws -> String? {
        if parcel.target.album.isEmpty { return nil }
        if let known = parcel.target.albumID { return known }
        let name = parcel.target.album
        let album: Immich.Album
        if let there = try await immich.albums().first(where: { $0.name == name }) { album = there } else { album = try await immich.makeAlbum(name) }
        if let i = parcels.firstIndex(where: { $0.id == parcel.id }) {
            parcels[i].target.albumID = album.id
            try store?.set("parcel", parcel.id, parcels[i])
        }
        return album.id
    }

    private func replace(_ old: String, by new: String, in parcel: Parcel, _ immich: Immich) async throws {
        do { try await immich.carryOver(from: old, to: new) } catch ImmichError.notFound { return }
        if let stack = try await immich.details(new).stack {
            try await immich.putOnTop(new, of: stack)
            try? await immich.take(old, outOf: stack)
        }
        do { try await immich.trash([old]) } catch ImmichError.missingRight(let right) {
            note(String(localized: "The earlier export is still in Immich: the API key lacks the right “\(right)”."), in: parcel)
        }
    }

    private func note(_ text: String, in parcel: Parcel) {
        guard let i = parcels.firstIndex(where: { $0.id == parcel.id }), !parcels[i].notes.contains(text) else { return }
        parcels[i].notes.append(text)
        try? store?.set("parcel", parcel.id, parcels[i])
    }

    /// The export is what the timeline shows, its original lies below.
    private func stack(_ export: String, on original: String, _ immich: Immich) async throws {
        guard export != original else { return }
        do { try await immich.stack([export, original]) } catch ImmichError.notFound {}
    }

    private struct Late: Codable { let photo: UInt64; let server: String }
    /// Exports whose original is not in Immich yet.
    private var later: [String: Late] { store?.all("later") ?? [:] }

    private func stackLater(_ asset: String, _ photo: UInt64, _ server: String) async throws { try store?.set("later", asset, Late(photo: photo, server: server)) }

    private func stackLate(_ address: String, _ immich: Immich) async throws {
        for (asset, late) in later where late.server == address {
            guard let raw = original(late.photo, address) else { continue }
            try await stack(asset, on: raw, immich)
            try store?.remove("later", asset)
        }
    }

    // MARK: Exported before

    func exports(of photo: UInt64, on server: String) -> [Exported] { photo == 0 ? [] : store?.get("exported", "\(server) \(photo)") ?? [] }

    /// Finished pictures of this device on `server`.
    func exported(on server: String) -> Set<String> {
        Set((store?.all("exported", as: [Exported].self) ?? [:]).filter { $0.key.hasPrefix(server + " ") }.values.flatMap { $0.map(\.asset) })
    }

    private func remember(_ export: Exported, of photo: UInt64, on server: String, instead old: String?) throws {
        guard photo > 0 else { return }
        var all = exports(of: photo, on: server).filter { $0.asset != export.asset && $0.asset != old }
        all.append(export)
        try store?.set("exported", "\(server) \(photo)", all)
    }

    /// Photo ids mean nothing in another library.
    func libraryReplaced() {
        try? store?.removeAll("exported")
        try? store?.removeAll("later")
    }

    nonisolated deinit {}
}

nonisolated extension URL {
    /// Room for a file and its copy on the way, and some left for everything else.
    func checkRoom(for bytes: Int) throws { try deletingLastPathComponent().checkSpace(for: UInt64(max(0, bytes)) + 300_000_000) }
}
