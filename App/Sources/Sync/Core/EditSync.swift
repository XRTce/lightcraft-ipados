import Foundation

/// The library on this device, as the sync needs it: the iPad's own engine, or LightCraft on the Mac.
nonisolated protocol SyncLibrary: Sendable {
    /// The version of LightCraft that reads the settings.
    var engineVersion: String { get }
    /// Every photo, and which one it is a copy of.
    func photos() async throws -> [SyncEntry]
    /// Photos that are gone are left out.
    func stamps(_ photos: [UInt64]) async throws -> [UInt64: [SyncPart: UInt64]]
    func payload(_ photo: UInt64, _ part: SyncPart) async throws -> String?
    /// The settings of a photo nobody edited, as `payload` writes them. `nil`: not known.
    func defaults(for photo: UInt64) async throws -> String?
    func edited(_ photo: UInt64) async throws -> Date?
    /// `false`: not now, the person is dragging a slider of it.
    func take(_ payload: String, _ part: SyncPart, for photo: UInt64, label: String) async throws -> Bool
    func makeCopy(of photo: UInt64, name: String) async throws -> UInt64
    func deleteCopy(_ photo: UInt64) async throws
    /// Presets, albums and changed brackets, as `Core.shelf` gives them. `null`: this library does not share them.
    func shelf() async throws -> JSON
    /// Make these changes, as `Core.take_shelf` takes them. Gives an id for each, and the shelf as it is then.
    func take(_ changes: [JSON], label: String) async throws -> (made: [JSON], shelf: JSON)
}

nonisolated extension SyncLibrary {
    func shelf() async throws -> JSON { .null }
    func take(_ changes: [JSON], label: String) async throws -> (made: [JSON], shelf: JSON) { ([], .null) }
}

nonisolated struct SyncEntry: Sendable, Equatable {
    let id: UInt64
    var copyOf: UInt64?
    var copyName: String?
}

/// Another device that uses the same server.
nonisolated struct SyncDevice: Codable, Equatable, Identifiable, Sendable {
    let id: String
    var name: String
    var kind: String
    /// For the direct link: the public half of a key that never leaves the device.
    var publicKey: Data?
    /// When it was last heard of.
    var time: Date
    /// The photo it has open, and where on it.
    var open: SyncPlace?
    /// Its picture in lists.
    var symbol: String { switch kind { case "Mac": "macbook"; case "iPhone": "iphone"; default: "ipad" } }
}

/// Which photo is open on a device, and where in it the person is.
nonisolated struct SyncPlace: Codable, Equatable, Sendable {
    /// The photo in Immich.
    var asset: String
    var name = ""
    /// The part on screen, from 0 to 1 of the photo. `nil`: all of it.
    var x: Double?, y: Double?, width: Double?, height: Double?
    var tool: String?
    var mask: Int?
    var time = Date.now
}

/// Keeps the edits of photos that are in Immich the same on every device. What lies where: docs/sync.md.
actor EditSync {
    struct Me: Sendable { let id: String; let name: String; let kind: String; var publicKey: Data? }

    /// Something the person should hear of.
    enum News: Sendable, Equatable {
        case took(photo: UInt64, from: String)
        case keptBoth(photo: UInt64, version: String)
        case needsUpdate(photo: UInt64, version: String)
    }

    private struct Board: Codable {
        var picture: String?, index: String?
        /// Counts what this device changed; each photo with the count of its last change.
        var count = 0
        var changes: [String: Int] = [:]
        /// All changes after this one are in `changes`.
        var complete = 0
        /// Up to where the other devices' changes are taken in.
        var read: [String: Int] = [:]
        var open: SyncPlace?
        /// The picture with the presets and albums, how often this device wrote there, and what it read of the others.
        var shelf: String?, shelfCount: Int?, shelfRead: [String: Int]?
        /// Not on the server yet.
        var isDirty = true
    }

    private static let mostChanges = 300
    static let boardPicture = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAAAAACPAi4CAAAAHXRFWHRDb21tZW50AExpZ2h0Q3JhZnQgc3luYyBib2FyZHASvsIAAAAqSURBVHja7cxBEQAADAIgo9k/lSH220EA0qMIBAKBQCAQCAQCgUAg+B4M988APS6uZBYAAAAASUVORK5CYII=")!
    static let indexPicture = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAAAAACPAi4CAAAAHXRFWHRDb21tZW50AExpZ2h0Q3JhZnQgc3luYyBpbmRleKg38oQAAAAqSURBVHja7cxBEQAADAIgo9k/lSH220EA0qMIBAKBQCAQCAQCgUAg+B4M988APS6uZBYAAAAASUVORK5CYII=")!

    static let shelfPicture = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAAAAACPAi4CAAAAHXRFWHRDb21tZW50AExpZ2h0Q3JhZnQgc3luYyBzaGVsZo0DzmYAAAAqSURBVHja7cxBEQAADAIgS9q/iiH220EA0qMIBAKBQCAQCAQCgUAg+B4Ml9RQTELjQggAAAAASUVORK5CYII=")!

    private let library: any SyncLibrary
    private let store: SyncStore
    private let me: Me
    private var server: Immich
    private var board: Board
    private(set) var devices: [SyncDevice] = []
    private var news: [News] = []
    /// Photos to look at still: told of by another device, being dragged, or their pieces were on their way. On disk too: the app may
    /// be ended before all are read, and nobody tells of them twice.
    private var again: Set<String>
    /// Photos whose edits could not be sent or read, by their id in Immich, and when to try next. One of them must not hold up the others.
    private(set) var troubles: [String: String] = [:]
    private var pausedUntil: [String: Date] = [:], unsent: Set<UInt64> = [], lastSent = Date.distantPast
    /// At most so many are read in one go, so that what is edited here is sent in between.
    private static let atOnce = 120
    /// The others' counts of their shelves as last heard, and whether to look there. After a start always, once.
    private var shelfHeard: [String: Int] = [:], isShelfNew = true, shelfPhotos = -1
    /// Photos where both had changed: what came of it is sent.
    private var merged: Set<UInt64> = []

    /// `store` belongs to the library: photo ids mean nothing in another one.
    init(library: any SyncLibrary, store: SyncStore, me: Me, server: Immich) {
        (self.library, self.store, self.me, self.server) = (library, store, me, server)
        board = store.get("sync", "board") ?? Board()
        again = Set(store.all("again", as: Bool.self).keys)
    }

    // MARK: One after another

    private var isBusy = false, queue: [CheckedContinuation<Void, Never>] = []

    /// The app asks from several places at once, and every step here waits for the server in between: two that read the same
    /// photo would make its copies twice.
    private func alone<T: Sendable>(_ work: () async throws -> T) async throws -> T {
        if isBusy { await withCheckedContinuation { queue.append($0) } } else { isBusy = true }
        defer { if queue.isEmpty { isBusy = false } else { queue.removeFirst().resume() } }
        try Task.checkCancellation()
        return try await work()
    }

    /// Whether the others can go on without this photo. If not, the error is thrown.
    private func skip(_ asset: String, _ error: any Error) throws {
        if error is CancellationError { throw error }
        if let error = error as? ImmichError, error.stopsAll { throw error }
        troubles[asset] = error.localizedDescription
        pausedUntil[asset] = .now + 10 * 60
    }

    private func isPaused(_ asset: String) -> Bool { pausedUntil[asset].map { $0 > .now } ?? false }
    private func isFine(_ asset: String) { (troubles[asset], pausedUntil[asset]) = (nil, nil) }

    /// Try now what did not work before.
    func retry() { (pausedUntil, lastSent) = ([:], .distantPast) }

    private func look(at assets: some Sequence<String>) throws {
        let new = Set(assets).subtracting(again)
        if new.isEmpty { return }
        try store.together { for asset in new { try store.set("again", asset, true) } }
        again.formUnion(new)
    }

    private func isRead(_ asset: String) throws { if again.remove(asset) != nil { try store.remove("again", asset) } }

    /// Something of this device could not be sent, and can be tried again.
    var hasUnsent: Bool { !unsent.isEmpty && lastSent < .now - 60 }

    /// Edits of other devices are still to be read, and can be.
    var hasMore: Bool { again.contains { !isPaused($0) && !held.contains($0) } }
    /// Those of ``again`` that wait for something here, like a finger on a slider.
    private var held: Set<String> = []

    func use(_ server: Immich) { self.server = server }

    func takeNews() -> [News] {
        defer { news = [] }
        return news
    }

    // MARK: Which photo is which

    /// `photo` is `asset` in Immich.
    func link(_ photo: UInt64, to asset: String) throws {
        try store.set("asset", "\(photo)", asset)
        try store.set("listed", asset, true)
        try store.remove("unwanted", asset)
        try store.remove("gone", asset)
    }

    func unlink(_ photo: UInt64) throws { try store.remove("asset", "\(photo)") }

    func links() -> [UInt64: String] { Dictionary(store.all("asset", as: String.self).compactMap { k, v in UInt64(k).map { ($0, v) } }) { $1 } }

    /// The person deleted the photo here. In Immich it stays, and does not come back by itself.
    func deletedHere(_ photo: UInt64) throws {
        if let asset = store.get("asset", "\(photo)", as: String.self) { try store.set("unwanted", asset, true) }
        try unlink(photo)
    }

    var unwanted: Set<String> { Set(store.all("unwanted", as: Bool.self).keys) }

    /// Photos that are no longer in Immich, found on the way.
    func takeGone() throws -> [(photo: UInt64, asset: String)] {
        let gone = store.all("gone", as: Bool.self)
        if gone.isEmpty { return [] }
        let found = links().filter { gone[$0.value] != nil }
        try store.together {
            for (photo, _) in found { try unlink(photo) }
            for asset in gone.keys { try store.remove("listed", asset) }
            try store.removeAll("gone")
        }
        return found.map { ($0.key, $0.value) }
    }

    /// A backup was restored: what the library holds now was not made from what lies in Immich. Differences are then kept as versions.
    func forgetStates() async throws {
        let copies = Dictionary(try await library.photos().compactMap { entry in entry.copyOf.map { (entry.id, $0) } }) { $1 }
        try store.removeAll("mark")
        // (a copy made after the backup was not deleted by the person: it comes again, and is not taken from the other devices)
        for (id, copy) in store.all("copy", as: Copy.self) where copies[UInt64(id) ?? 0] != copy.of { try store.remove("copy", id) }
        // (what is not in the backup was not deleted by the person: both are put together again)
        for kind in ["shelfId", "shelfHere"] { try store.removeAll(kind) }
        isShelfNew = true
        board.read = [:]
        try save()
    }

    // MARK: Sending

    /// Send what changed of these photos; all of them when `nil`. Returns how many were sent.
    @discardableResult
    func send(_ photos: [UInt64]? = nil) async throws -> Int { try await alone { try await sendNow(photos) } }

    private func sendNow(_ photos: [UInt64]?) async throws -> Int {
        let photos = photos.map { $0 + unsent }
        lastSent = .now
        let entries = try await library.photos(), links = links()
        let present = Set(entries.map(\.id)), wanted = photos.map(Set.init)
        let some = entries.filter { wanted?.contains($0.id) ?? true && links[$0.copyOf ?? $0.id] != nil }
        var sent: Set<String> = []
        defer { try? note(sent) }
        for start in stride(from: 0, to: some.count, by: 200) {
            try Task.checkCancellation()
            let chunk = some[start..<min(start + 200, some.count)]
            let stamps = try await library.stamps(chunk.map(\.id))
            for entry in chunk {
                guard let asset = links[entry.copyOf ?? entry.id], let now = stamps[entry.id] else { continue }
                let changed = SyncPart.allCases.filter { part in
                    let stamp = now[part] ?? 0, mark = mark(entry.id, part)
                    return mark == nil ? stamp != 0 || entry.copyOf != nil && part == .info : mark?.stamp != stamp && mark?.needs == nil
                }
                if changed.isEmpty { continue }
                do {
                    if isPaused(asset) { unsent.insert(entry.id); continue }
                    unsent.remove(entry.id)
                    if try await send(entry, changed, to: asset) { sent.insert(asset) }
                    isFine(asset)
                } catch ImmichError.notFound {
                    // (deleted in Immich: it stays here, and whoever looks after the originals finds out)
                    try store.set("gone", asset, true)
                } catch {
                    unsent.insert(entry.id)
                    try skip(asset, error)
                }
            }
        }
        // copies that were deleted here
        for (photo, uid) in store.all("copy", as: Copy.self) where !present.contains(UInt64(photo) ?? 0) {
            // (its photo was deleted too: both may come back from Recently Deleted)
            guard present.contains(uid.of) else { continue }
            guard links[uid.of] == uid.asset else { try store.remove("copy", photo); continue }
            if isPaused(uid.asset) { continue }
            let key = SyncRecord.key(.info, copy: uid.uid)
            do {
                let old = SyncRecord(key, in: try await server.metadata(uid.asset))
                if let old, !old.payload.isEmpty { try await write("", key, to: uid.asset, over: old, from: []) }
                try store.remove("copy", photo)
                sent.insert(uid.asset)
            } catch ImmichError.notFound { try store.set("gone", uid.asset, true) } catch { try skip(uid.asset, error) }
        }
        return sent.count
    }

    private struct Copy: Codable { let uid: String; let of: UInt64; let asset: String }

    private func send(_ entry: SyncEntry, _ parts: [SyncPart], to asset: String) async throws -> Bool {
        var copy: String?
        if let of = entry.copyOf {
            let known: Copy = store.get("copy", "\(entry.id)") ?? Copy(uid: String(UUID().uuidString.prefix(13)).lowercased(), of: of, asset: asset)
            try store.set("copy", "\(entry.id)", known)
            copy = known.uid
        }
        // (first what others did meanwhile, so that it is not written over)
        let metadata = try await server.metadata(asset)
        var sent = false
        for part in parts {
            let key = SyncRecord.key(part, copy: copy), there = SyncRecord(key, in: metadata)
            if there == nil, metadata[key] != nil { try look(at: [asset]); unsent.insert(entry.id); continue }
            if let there { guard try await take(there, part, for: entry.id) else { try look(at: [asset]); unsent.insert(entry.id); continue } }
            guard let stamp = try await library.stamps([entry.id])[entry.id]?[part], var payload = try await library.payload(entry.id, part) else { continue }
            let before = mark(entry.id, part)
            guard before?.stamp != stamp || before?.seen == nil, before?.needs == nil else { continue }
            if copy != nil, part == .info { payload = try Self.named(payload, entry.copyName ?? "") }
            let uses = part == .develop ? try await library.defaults(for: entry.id).map { SyncMerge.uses(payload, defaults: $0) } : nil
            let written = try await write(payload, key, to: asset, over: there, from: before.map { ($0.seen.map { [$0] } ?? []) + $0.from } ?? [], uses: uses)
            try store.set("mark", "\(entry.id).\(part.rawValue)", SyncMark(seen: written.id, from: written.from, stamp: stamp))
            if part == .info, copy == nil { await rate(asset, payload) }
            sent = true
        }
        return sent
    }

    private static func named(_ payload: String, _ name: String) throws -> String {
        guard case .object(var info) = try JSONDecoder().decode(JSON.self, from: Data(payload.utf8)) else { return payload }
        info["name"] = .string(name)
        return String(decoding: try JSONEncoder().encode(JSON.object(info)), as: UTF8.self)
    }

    /// Stars also as Immich's own. Only for show there, so a refusal is no failure.
    private func rate(_ asset: String, _ payload: String) async {
        guard let info = try? JSONDecoder().decode(JSON.self, from: Data(payload.utf8)), let stars = info["rating"].double else { return }
        try? await server.set(asset, ["rating": stars > 0 ? .number(stars) : .null])
    }

    @discardableResult
    private func write(_ payload: String, _ key: String, to asset: String, over old: SyncRecord?, from: [String], uses: [String]? = nil) async throws -> SyncRecord {
        let number = max(old?.number ?? 0, from.compactMap { $0.split(separator: ":").last.flatMap { Int($0) } }.max() ?? 0) + 1
        var ancestors = from
        for id in (old.map { [$0.id] + $0.from } ?? []) where !ancestors.contains(id) { ancestors.append(id) }
        let record = SyncRecord(
            id: "\(me.id):\(number)", from: Array(ancestors.prefix(SyncRecord.ancestors)), device: me.name, time: .now, engine: library.engineVersion, payload: payload, uses: uses)
        let items = try record.items(key)
        // (one request may be no larger than one piece either)
        for item in items { try await server.setMetadata(asset, [item]) }
        return record
    }

    // MARK: Fetching

    private func mark(_ photo: UInt64, _ part: SyncPart) -> SyncMark? { store.get("mark", "\(photo).\(part.rawValue)") }

    /// Bring `photo` to a state that lies in Immich. `false`: not now.
    private func take(_ record: SyncRecord, _ part: SyncPart, for photo: UInt64) async throws -> Bool {
        let old = mark(photo, part)
        guard let now = try await library.stamps([photo])[photo]?[part] else { return true }
        var decision = SyncDecision.on(record, mark: old, now: now, me: me.id)
        if decision == .nothing || record.payload.isEmpty { return true }
        guard let own = try await library.payload(photo, part) else { return true }
        let name = "mark", key = "\(photo).\(part.rawValue)"
        // (a newer LightCraft may have settings this one does not know; whether it has shows once they are here)
        let isNewer = isNewer(record.engine, than: library.engineVersion)
        var needs: String?
        func lost(_ taken: String) async throws -> String? {
            guard isNewer, let now = try await library.payload(photo, part) else { return nil }
            if SyncMerge.same(now, taken) { return nil }
            if part == .develop, let uses = record.uses, !SyncMerge.lost(now, taken, uses: uses) { return nil }
            return record.engine
        }
        func seen(_ stamp: UInt64) throws { try store.set(name, key, SyncMark(seen: record.id, from: record.from, stamp: stamp, needs: needs)) }
        if SyncMerge.same(own, record.payload) { try seen(now); return true }

        let label = String(localized: "Edited on \(record.device)")
        if decision == .both {
            let edited = try await library.edited(photo) ?? .distantPast
            let ownIsNewer = !isNewer && edited > record.time
            let (shown, kept) = ownIsNewer ? (own, record.payload) : (record.payload, own)
            let result: String
            switch part {
            case .info: result = try SyncMerge.info(shown: shown, kept: kept)
            case .develop:
                let time = ownIsNewer ? record.time : edited == .distantPast ? .now : edited
                let version = String(localized: "Edited on \(ownIsNewer ? record.device : me.name), \(time.formatted(date: .abbreviated, time: .shortened))")
                result = try SyncMerge.develop(shown: shown, kept: kept, name: version, time: time)
                news.append(.keptBoth(photo: photo, version: version))
            }
            guard try await library.take(result, part, for: photo, label: label) else { return false }
            needs = try await lost(result)
            // (the library's number is another one than Immich's state has, so the merged state is sent next)
            let isTheirs = SyncMerge.same(result, record.payload)
            try seen(isTheirs ? try await library.stamps([photo])[photo]?[part] ?? 0 : UInt64.max)
            if !isTheirs { merged.insert(photo) }
            decision = .nothing
        } else {
            guard try await library.take(record.payload, part, for: photo, label: label) else { return false }
            needs = try await lost(record.payload)
            try seen(try await library.stamps([photo])[photo]?[part] ?? 0)
            news.append(.took(photo: photo, from: record.device))
        }
        if let needs { news.append(.needsUpdate(photo: photo, version: needs)) }
        return true
    }

    /// Whether the library has edits of this photo that Immich does not have yet.
    func isUnsent(_ photo: UInt64, _ part: SyncPart = .develop) async throws -> Bool {
        let now = try await library.stamps([photo])[photo]?[part] ?? 0
        return now != mark(photo, part)?.stamp ?? 0
    }

    /// What the library shows now came from another device directly. That one sends it, so it is no edit of this one.
    func followed(_ photo: UInt64, _ part: SyncPart = .develop) async throws {
        var mark = mark(photo, part) ?? SyncMark(seen: "-:0")
        mark.stamp = try await library.stamps([photo])[photo]?[part] ?? 0
        try store.set("mark", "\(photo).\(part.rawValue)", mark)
    }

    /// Take in what lies in Immich for these photos of it.
    func fetch(_ assets: Set<String>) async throws { try await alone { try await fetchNow(assets) } }

    private func fetchNow(_ assets: Set<String>) async throws {
        if assets.isEmpty { return }
        let here = Dictionary(grouping: links(), by: \.value).mapValues { $0.map(\.key) }
        let entries = Dictionary(try await library.photos().map { ($0.id, $0) }) { $1 }
        let wanted = assets.sorted().filter { here[$0]?.contains { entries[$0] != nil && entries[$0]?.copyOf == nil } == true }
        for asset in assets.subtracting(wanted) { try isRead(asset) }
        for start in stride(from: 0, to: wanted.count, by: 6) {
            try Task.checkCancellation()
            // (asked for together, taken over one after another)
            let some = wanted[start..<min(start + 6, wanted.count)], server = server
            let answers = await withTaskGroup(of: (String, Result<[String: JSON], any Error>).self) { group in
                for asset in some { group.addTask { do { return (asset, .success(try await server.metadata(asset))) } catch { return (asset, .failure(error)) } } }
                return await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
            }
            for asset in some {
                guard let answer = answers[asset] else { continue }
                do {
                    isFine(asset)
                    try await takeIn(asset, try answer.get(), here[asset] ?? [], entries)
                } catch ImmichError.notFound {
                    try store.set("gone", asset, true)
                    try isRead(asset)
                } catch {
                    try look(at: [asset])
                    try skip(asset, error)
                }
            }
        }
    }

    private func takeIn(_ asset: String, _ metadata: [String: JSON], _ all: [UInt64], _ entries: [UInt64: SyncEntry]) async throws {
        let photos = all.filter { entries[$0] != nil && entries[$0]?.copyOf == nil }
        var isDone = true
        for photo in photos {
            for part in SyncPart.allCases {
                let key = SyncRecord.key(part)
                if let record = SyncRecord(key, in: metadata) {
                    if try await !take(record, part, for: photo) { isDone = false }
                } else if metadata[key] != nil {
                    // (half of it is there: whoever writes the rest tells, else it is looked at now and then)
                    isDone = false
                    pausedUntil[asset] = .now + 60
                }
            }
        }
        if let photo = photos.min(), try await !fetchCopies(of: photo, asset, metadata, entries) { isDone = false }
        if isDone { held.remove(asset); try isRead(asset) } else { held.insert(asset); try look(at: [asset]) }
    }

    private func fetchCopies(of photo: UInt64, _ asset: String, _ metadata: [String: JSON], _ entries: [UInt64: SyncEntry]) async throws -> Bool {
        let known = Dictionary(store.all("copy", as: Copy.self).compactMap { id, copy in UInt64(id).map { (copy.uid, $0) } }) { $1 }
        var isDone = true
        for uid in SyncRecord.copies(in: metadata).sorted() {
            guard let info = SyncRecord(SyncRecord.key(.info, copy: uid), in: metadata) else { isDone = false; continue }
            var copy = known[uid].flatMap { entries[$0] == nil ? nil : $0 }
            // (the copy of a photo that is not here any more says nothing about this one)
            let isOfThis = known[uid].flatMap { store.get("copy", "\($0)", as: Copy.self) }?.of == photo
            if copy == nil, !isOfThis, let old = known[uid] { try store.remove("copy", "\(old)") }
            if info.payload.isEmpty {
                if let copy { try await library.deleteCopy(copy); try store.remove("copy", "\(copy)") }
                continue
            }
            // (deleted here a moment ago: that is sent next)
            if copy == nil, isOfThis { continue }
            if copy == nil {
                let name = (try? JSONDecoder().decode(JSON.self, from: Data(info.payload.utf8)))?["name"].string
                copy = try await library.makeCopy(of: photo, name: name.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Copy"))
                if let copy {
                    try store.set("copy", "\(copy)", Copy(uid: uid, of: photo, asset: asset))
                    // (it begins as its original is now: nothing the person did)
                    let stamps = try await library.stamps([copy])[copy] ?? [:]
                    for part in SyncPart.allCases { try store.set("mark", "\(copy).\(part.rawValue)", SyncMark(seen: "-:0", stamp: stamps[part] ?? 0)) }
                }
            }
            guard let copy else { continue }
            if try await !take(info, .info, for: copy) { isDone = false }
            if let develop = SyncRecord(SyncRecord.key(.develop, copy: uid), in: metadata), try await !take(develop, .develop, for: copy) { isDone = false }
        }
        return isDone
    }

    // MARK: The board

    /// Look what the other devices changed and take it in. `everything`: also ask for photos nobody told of.
    func poll(everything: Bool = false) async throws { try await alone { try await pollNow(everything) } }

    private func pollNow(_ everything: Bool) async throws {
        let notes = try await onBoard(\.picture, Self.boardPicture) { try await server.metadata($0) }
        let prefix = SyncRecord.prefix + "device."
        var found: [SyncDevice] = [], assets: Set<String> = [], reached = board.read, isGap = everything, own: JSON?
        for (key, note) in notes where key.hasPrefix(prefix) {
            let id = String(key.dropFirst(prefix.count))
            if id == me.id { own = note; continue }
            let open = try? JSONDecoder().decode(SyncPlace.self, from: JSONEncoder().encode(note["open"]))
            found.append(SyncDevice(
                id: id, name: note["name"].string ?? "", kind: note["kind"].string ?? "", publicKey: note["key"].string.flatMap { Data(base64Encoded: $0) },
                time: note["time"].string.flatMap { try? Date($0, strategy: .iso8601) } ?? .distantPast, open: open))
            if let shelf = note["shelf"].double.map({ Int($0) }) { shelfHeard[id] = shelf }
            let count = Int(note["count"].double ?? 0), last = reached[id]
            if last == count { continue }
            if last == nil || last! > count || last! < Int(note["complete"].double ?? 0) { isGap = true }
            if case .object(let changes) = note["changes"] { assets.formUnion(changes.filter { Int($0.value.double ?? 0) > last ?? 0 }.keys) }
            reached[id] = count
        }
        devices = found.sorted { $0.time > $1.time }
        for asset in assets { pausedUntil[asset] = nil }
        if isGap { assets.formUnion(links().values) }
        // (noted first: from here on nobody has to tell of them again)
        try look(at: assets)
        if reached != board.read { board.read = reached; try save() }
        held = []
        try await fetchNow(Set(again.filter { !isPaused($0) }.sorted { assets.contains($0) && !assets.contains($1) }.prefix(isGap ? Self.atOnce : max(Self.atOnce, assets.count))))
        if !merged.isEmpty {
            _ = try await sendNow(Array(merged))
            merged = []
        }
        // (a new key for the direct link or a new name: the others need it; and they see by the time who is in use)
        if let own, own["key"].string != me.publicKey?.base64EncodedString() || own["name"].string != me.name { board.isDirty = true }
        if !found.isEmpty, own?["time"].string.flatMap({ try? Date($0, strategy: .iso8601) }) ?? .distantPast < .now - 10 * 60 { board.isDirty = true }
        if board.isDirty { try await writeBoard() }
    }

    /// The photo that is open here; other devices can go on with it.
    func setOpen(_ place: SyncPlace?) async throws {
        guard board.open != place else { return }
        try await alone {
            board.open = place
            board.isDirty = true
            try save()
            try await writeBoard()
        }
    }

    private func note(_ assets: Set<String>) throws {
        guard !assets.isEmpty else { return }
        for asset in assets.sorted() {
            board.count += 1
            board.changes[asset] = board.count
            try store.set("listed", asset, true)
        }
        while board.changes.count > Self.mostChanges, let oldest = board.changes.min(by: { $0.value < $1.value }) {
            board.changes[oldest.key] = nil
            board.complete = oldest.value
        }
        board.isDirty = true
        try save()
    }

    /// Tell the other devices what was sent. Does nothing when they know.
    func tell() async throws { try await alone { if board.isDirty { try await writeBoard() } } }

    private func writeBoard() async throws {
        var note: [String: JSON] = [
            "v": 1, "name": .string(me.name), "kind": .string(me.kind), "time": .string(Date.now.formatted(.iso8601)), "count": JSON(board.count),
            "complete": JSON(board.complete), "changes": .object(board.changes.mapValues { JSON($0) }),
        ]
        if let key = me.publicKey { note["key"] = .string(key.base64EncodedString()) }
        if let shelf = board.shelfCount { note["shelf"] = JSON(shelf) }
        if let open = board.open { note["open"] = try JSONDecoder().decode(JSON.self, from: JSONEncoder().encode(open)) }
        let count = board.count, open = board.open, key = "\(SyncRecord.prefix)device.\(me.id)", value = JSON.object(note)
        try await onBoard(\.picture, Self.boardPicture) { try await server.setMetadata($0, [(key, value)]) }
        if board.count == count, board.open == open { board.isDirty = false }
        try save()
    }

    // MARK: Presets, albums, brackets

    /// Make presets, albums and HDR brackets the same as elsewhere. `isChanged`: something of them may have changed here. Gives
    /// whether the library was changed.
    @discardableResult
    func syncShelf(isChanged: Bool) async throws -> Bool { try await alone { try await syncShelfNow(isChanged) } }

    private func syncShelfNow(_ isChanged: Bool) async throws -> Bool {
        let links = links(), count = links.count + store.all("copy", as: Copy.self).count
        guard isChanged || isShelfNew || shelfHeard != board.shelfRead ?? [:] || count != shelfPhotos else { return false }
        var names: [UInt64: String] = [:]
        for entry in try await library.photos() {
            if let of = entry.copyOf {
                if let copy: Copy = store.get("copy", "\(entry.id)"), links[of] != nil { names[entry.id] = "\(copy.asset)~\(copy.uid)" }
            } else { names[entry.id] = links[entry.id] }
        }
        var library = try await library.shelf()
        if library == .null { return false }
        isShelfNew = true
        let heard = shelfHeard

        var shelf = Shelf(items: store.all("shelfItem"), ids: store.all("shelfId"), here: store.all("shelfHere"), me: me.id, name: me.name, photos: names)
        let metadata = try await onBoard(\.shelf, Self.shelfPicture) { try await server.metadata($0) }
        var isWhole = true
        for key in metadata.keys where key.hasPrefix(SyncRecord.prefix + "shelf.") && !key.contains(".part.") {
            guard let device = key.split(separator: ".").last.map(String.init) else { continue }
            guard let record = SyncRecord(key, in: metadata) else { isWhole = false; continue }
            shelf.hear((try? JSONDecoder().decode(JSON.self, from: Data(record.payload.utf8))) ?? .null, from: device)
        }
        shelf.note(library)

        // (what was changed here counts before anything is taken over, should the app be ended in between)
        try keep(shelf)
        var isTaken = false, label = String(localized: "From Another Device")
        if let other = devices.first, devices.count == 1 { label = String(localized: "Edited on \(other.name)") }
        for _ in 0..<20 {
            let changes = shelf.changes(library)
            if changes.isEmpty { break }
            let known = shelf.ids.count
            let answer = try await self.library.take(changes.map(\.change), label: label)
            (library, isTaken) = (answer.shelf, true)
            shelf.done(changes, made: answer.made, library: library)
            try keep(shelf)
            // (a new folder or album is filled next)
            if shelf.ids.count <= known { break }
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for kind in Shelf.kinds {
            let key = "\(SyncRecord.prefix)shelf.\(kind).\(me.id)", there = SyncRecord(key, in: metadata), own = String(decoding: try encoder.encode(shelf.own(kind)), as: UTF8.self)
            if there?.payload == own || there == nil && own == "{}" { continue }
            try await onBoard(\.shelf, Self.shelfPicture) { try await write(own, key, to: $0, over: there, from: []) }
            board.shelfCount = (board.shelfCount ?? 0) + 1
            board.isDirty = true
        }
        if isWhole { (board.shelfRead, isShelfNew, shelfPhotos) = (heard, false, count) }
        try save()
        return isTaken
    }

    private func keep(_ shelf: Shelf) throws {
        func keep<T: Codable & Equatable>(_ kind: String, _ new: [String: T]) throws {
            let old = store.all(kind, as: T.self)
            for (key, value) in new where old[key] != value { try store.set(kind, key, value) }
            for key in old.keys where new[key] == nil { try store.remove(kind, key) }
        }
        try store.together {
            try keep("shelfItem", shelf.items)
            try keep("shelfId", shelf.ids)
            try keep("shelfHere", shelf.here)
        }
    }

    /// What the devices have in Immich.
    struct Index: Sendable, Equatable {
        /// Photos any device keeps there with LightCraft.
        var photos: Set<String> = []
        /// Finished pictures they put there, which are no photos to edit.
        var exports: Set<String> = []
        /// The pictures the devices write to each other on.
        var boards: Set<String> = []
    }

    func index() async throws -> Index {
        try await alone {
            let notes = try await onBoard(\.index, Self.indexPicture) { try await server.metadata($0) }
            var all = Index()
            for (key, note) in notes {
                if key.hasPrefix(SyncRecord.prefix + "index.") { all.photos.formUnion(Self.unpack(note["z"].string ?? "")) }
                if key.hasPrefix(SyncRecord.prefix + "exports.") { all.exports.formUnion(Self.unpack(note["z"].string ?? "")) }
            }
            // (somebody deleted the picture: this device's list has to go there again)
            for kind in ["index", "exports"] where notes["\(SyncRecord.prefix)\(kind).\(me.id)"] == nil { try store.remove("sync", "\(kind)Sum") }
            all.boards = Set([board.picture, board.index, board.shelf].compactMap(\.self))
            return all
        }
    }

    func listed() async throws -> Set<String> { try await index().photos }

    /// Bring this device's part of that list up to date. `exports`: the finished pictures it put into Immich.
    func list(exports: Set<String> = []) async throws {
        try await alone {
            for (kind, ids) in [("index", store.all("listed", as: Bool.self).keys.sorted()), ("exports", exports.sorted())] {
                let packed = Self.pack(ids), sum = Data(packed.utf8).sha1
                if store.get("sync", "\(kind)Sum", as: Data.self) == sum || ids.isEmpty && store.get("sync", "\(kind)Sum", as: Data.self) == nil { continue }
                let value: JSON = ["v": 1, "count": JSON(ids.count), "z": .string(packed)]
                try await onBoard(\.index, Self.indexPicture) { try await server.setMetadata($0, [("\(SyncRecord.prefix)\(kind).\(me.id)", value)]) }
                try store.set("sync", "\(kind)Sum", sum)
            }
        }
    }

    static func pack(_ ids: [String]) -> String {
        Data(ids.compactMap(UUID.init(uuidString:)).flatMap { withUnsafeBytes(of: $0.uuid, Array.init) }).base64EncodedString()
    }

    static func unpack(_ text: String) -> [String] {
        let bytes = [UInt8](Data(base64Encoded: text) ?? Data())
        return stride(from: 0, to: bytes.count - bytes.count % 16, by: 16).map { NSUUID(uuidBytes: Array(bytes[$0..<$0 + 16])).uuidString.lowercased() }
    }

    /// Both pictures are found by their checksum, so every device uses the same ones. Made again when somebody deleted them.
    private func onBoard<T: Sendable>(_ place: WritableKeyPath<Board, String?>, _ picture: Data, _ work: (String) async throws -> T) async throws -> T {
        if let id = board[keyPath: place] {
            do { return try await work(id) } catch ImmichError.notFound { board[keyPath: place] = nil }
        }
        let found = try await server.known([("board", picture.sha1)])["board"]
        let id: String
        if let found {
            id = found.id
            if found.isTrashed { try await server.restore([id]) }
        } else {
            id = try await server.uploadNow(picture, name: place == \Board.picture ? "LightCraft-sync.png" : place == \Board.shelf ? "LightCraft-shelf.png" : "LightCraft-index.png")
            // (out of the way of the person's photos)
            try? await server.set(id, ["visibility": "archive"])
        }
        board[keyPath: place] = id
        try save()
        return try await work(id)
    }

    private func save() throws { try store.set("sync", "board", board) }
}
