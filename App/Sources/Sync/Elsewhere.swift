import Foundation
import LightCraftBridge

/// Originals that are in Immich and not here: photos of other devices, and those whose space was freed.
extension SyncModel {
    /// Photos in Immich that this library does not have, the newest first: those the person's devices put there, or `everything`.
    /// Not what lies in its trash, nor finished pictures.
    func elsewhere(_ everything: Bool = false) async throws -> [String] {
        guard let edits else { return [] }
        let index = try await edits.index(), here = Set(await edits.links().values)
        // (one that has just been sent is not among those of the last look)
        let new = index.photos.subtracting((alive ?? []).map(\.id)).subtracting(here)
        if alive == nil || !new.isSubset(of: missed) { missed = new; try await look() }
        let there = (alive ?? []).filter { !$0.isTrashed && !here.contains($0.id) }.map(\.id)
        return there.filter { everything ? !index.exports.contains($0) && !index.boards.contains($0) : index.photos.contains($0) }
    }

    func immich() async throws -> Immich {
        guard let server else { throw Problem(String(localized: "Sync is off.")) }
        return try await servers.immich(server)
    }

    /// Get a photo and its edits. `small`: only a copy to edit stays here. `quiet`: the person did not ask for this one.
    /// Returns its number in this library.
    @discardableResult
    func fetch(_ asset: String, small: Bool = false, quiet: Bool = false) async throws -> UInt64 {
        // (asked for in two places at once, as by the person and by itself: it comes once)
        if let running = fetching[asset] { return try await running.value }
        let task = Task { try await fetchNow(asset, small: small, quiet: quiet) }
        fetching[asset] = task
        defer { fetching[asset] = nil }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func fetchNow(_ asset: String, small: Bool, quiet: Bool) async throws -> UInt64 {
        if let here = await edits?.links().first(where: { $0.value == asset && photos[$0.key] != nil })?.key { return here }
        guard let engine = library.engine, let edits, let store else { throw Problem(String(localized: "The library is not open.")) }
        let immich = try await immich(), details = try await immich.details(asset)
        // (here, but not known to be the same)
        if let sum = details.sha1, let id = photos.first(where: { $0.value.sha1 == sum })?.key { return try await joined(id, asset, details, edits, store) }
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        do { try folder.checkSpace(for: UInt64(details.bytes ?? 0) * 2 + 300_000_000) } catch { throw NoRoom(why: text(of: error)) }
        let name = details.name.replacing("/", with: "-")
        let file = folder.appending(path: name.isEmpty || name.hasPrefix(".") ? "\(asset).jpg" : name)
        try await immich.download(asset, to: file)
        let done = try await engine.importPhotos(["paths": JSON([file.path(percentEncoded: false)]), "mode": "copy", "quiet": JSON(quiet)])
        guard let id = done.imported.first ?? done.restored.first else {
            // (the same file, that nobody compared yet)
            if done.duplicates > 0, let id = try await twin(of: file, engine) { return try await joined(id, asset, details, edits, store) }
            throw Problem(done.failed.first?.reason ?? done.stopped ?? String(localized: "“\(name)” is here already."))
        }
        let bytes = try await engine.syncPhotos().first { $0.id == id }?.bytes ?? UInt64(details.bytes ?? 0)
        try keep(id, SyncedPhoto(state: .there, name: name, bytes: bytes, sha1: details.sha1, asset: asset), in: store)
        _ = try await joined(id, asset, details, edits, store)
        if small { _ = try await free([id]) }
        return id
    }

    /// `id` is `asset`: from here on both have the same edits.
    private func joined(_ id: UInt64, _ asset: String, _ details: Immich.Details, _ edits: EditSync, _ store: SyncStore) async throws -> UInt64 {
        if var photo = photos[id], photo.state != .there || photo.asset != asset {
            (photo.state, photo.asset, photo.reason) = (.there, asset, nil)
            photo.sha1 = photo.sha1 ?? details.sha1
            try keep(id, photo, in: store)
        }
        try await edits.link(id, to: asset)
        try await edits.fetch([asset])
        try await takeStars(id, asset, details)
        return id
    }

    /// Stars and a description given in Immich itself, for a photo no LightCraft had yet.
    private func takeStars(_ id: UInt64, _ asset: String, _ details: Immich.Details) async throws {
        guard details.rating ?? 0 > 0 || details.caption != nil, let engine = library.engine, let text = try await engine.syncInfo(id),
            case .object(var info) = try JSONDecoder().decode(JSON.self, from: Data(text.utf8)), try await immich().metadata(asset)[SyncRecord.key(.info)] == nil
        else { return }
        var texts: [String: JSON] = if case .object(let given) = info["texts"] { given } else { [:] }
        if let stars = details.rating, stars > 0, info["rating"]?.double ?? 0 == 0 { info["rating"] = JSON(min(stars, 5)) }
        if let caption = details.caption, texts["caption"] == nil { texts["caption"] = .string(caption) }
        info["texts"] = .object(texts)
        try await engine.takeInfo(String(decoding: JSONEncoder().encode(JSON.object(info)), as: UTF8.self), for: id, label: String(localized: "From Immich"))
        edited(id)
    }

    private func twin(of file: URL, _ engine: Engine) async throws -> UInt64? {
        let photos = try await engine.syncPhotos().filter { $0.copyOf == nil }.map { ($0.id, $0.path, $0.bytes) }
        return try await Task.detached(priority: .utility) {
            let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0, sum = try file.sha1()
            return photos.first { $0.2 == UInt64(bytes) && (try? URL(filePath: $0.1).sha1()) == sum }?.0
        }.value
    }

    /// There is no room for more: that is said, and it goes on when there is.
    struct NoRoom: LocalizedError { let why: String; var errorDescription: String? { why } }

    // MARK: Free Up Space

    func isFreed(_ photo: UInt64) -> Bool { photos[photo]?.isFreed == true }

    /// Bytes that ``free(_:)`` could give back.
    var freeable: (photos: [UInt64], bytes: UInt64) {
        let all = photos.filter { $0.value.state == .there && $0.value.isFreed != true }
        return (Array(all.keys), all.values.reduce(0) { $0 + $1.bytes })
    }

    /// Delete the originals of photos that Immich has, byte for byte, asked at this moment. A smart preview stays here to edit.
    /// Returns what could not be freed, by reason.
    func free(_ ids: [UInt64]) async throws -> [String: Int] {
        guard let engine = library.engine, let home = library.folder?.deletingLastPathComponent().standardizedFileURL.path(percentEncoded: false) else { return [:] }
        let immich = try await immich()
        var kept: [String: Int] = [:]
        func keep(_ why: String) { kept[why, default: 0] += 1 }
        let files = Dictionary(try await engine.syncPhotos().map { ($0.id, $0.path) }) { $1 }
        let wanted = ids.filter { photos[$0]?.state == .there && !isFreed($0) }
        // (a round of the sync may have noticed since they were chosen)
        for id in ids where !wanted.contains(id) && !isFreed(id) { keep(String(localized: "Immich no longer has the same file.")) }
        try await makePreviews(of: wanted, engine)
        let ready = Set(try await engine.withSmartPreview(wanted))
        for id in wanted {
            try Task.checkCancellation()
            guard let path = files[id] else { continue }
            guard let asset = photos[id]?.asset else { keep(String(localized: "Immich no longer has the same file.")); continue }
            let file = URL(filePath: path)
            guard file.standardizedFileURL.path(percentEncoded: false).hasPrefix(home) else { keep(String(localized: "The original is on a drive, not on this device.")); continue }
            guard ready.contains(id) else { keep(String(localized: "No smart preview could be made.")); continue }
            guard let sum = try? await Task.detached(priority: .utility, operation: { try file.sha1() }).value else { keep(String(localized: "The original can't be read.")); continue }
            guard let there = try await immich.known([("photo", sum)])["photo"], !there.isTrashed, there.id == asset else {
                keep(String(localized: "Immich no longer has the same file."))
                continue
            }
            // (said first: if the app ends here, the file is only here too often)
            try setFreed(id, true)
            do { try FileManager.default.removeItem(at: file) } catch {
                try setFreed(id, false)
                throw error
            }
        }
        await filesChanged()
        return kept
    }

    private func makePreviews(of ids: [UInt64], _ engine: Engine) async throws {
        let without = Set(ids).subtracting(try await engine.withSmartPreview(ids))
        if without.isEmpty { return }
        try await engine.run(.makeSmartPreviews(of: without.sorted()))
        // (queued: the task may not be there yet)
        var quiet = 0
        while quiet < 4 {
            try await Task.sleep(for: .milliseconds(250))
            let missing = without.subtracting(try await engine.withSmartPreview(Array(without)))
            if missing.isEmpty { return }
            quiet = try await engine.tasks().contains { $0.kind == "smartPreviews" } ? 0 : quiet + 1
        }
    }

    /// Get freed originals back to where they were. Photos that are here are passed over.
    func bringBack(_ ids: [UInt64]) async throws {
        let wanted = ids.filter(isFreed)
        if wanted.isEmpty { return }
        guard let engine = library.engine else { return }
        let immich = try await immich(), files = Dictionary(try await engine.syncPhotos().map { ($0.id, $0.path) }) { $1 }
        defer { Task { await filesChanged() } }
        var isLost = false
        for id in wanted {
            try Task.checkCancellation()
            guard let path = files[id] else { continue }
            let file = URL(filePath: path)
            guard let asset = photos[id]?.asset else {
                if FileManager.default.fileExists(atPath: path) { try setFreed(id, false) } else { isLost = true }
                continue
            }
            if !FileManager.default.fileExists(atPath: path) {
                try file.deletingLastPathComponent().checkSpace(for: (photos[id]?.bytes ?? 0) + 300_000_000)
                try await immich.download(asset, to: file)
            }
            try setFreed(id, false)
        }
        // (the others are back)
        if isLost { throw ImmichError.notFound }
    }

    // MARK: Continue

    /// Devices on this network that can show the photo now.
    var devicesNear: [SyncDevice] { isOn ? devices.filter { isConnected($0.id) } : [] }

    /// Connected directly, on this network, at this moment.
    func isConnected(_ device: String) -> Bool {
        #if DEBUG
            // (UI tests have no second device that answers)
            if UserDefaults.standard.bool(forKey: "testConnected") { return true }
        #endif
        return live.near.contains(device)
    }

    /// What other devices had open last, the newest first.
    var openElsewhere: [(device: SyncDevice, place: SyncPlace)] {
        guard isOn else { return [] }
        return devices.compactMap { device in
            guard let place = live.shown[device.id]?.place ?? device.open, place.time > .now - 24 * 3600 else { return nil }
            return (device, place)
        }
    }

    /// The photo that is open in another device's editor, ready to open here, with the edits it has there now.
    func photo(at place: SyncPlace) async throws -> UInt64 {
        let id = try await fetch(place.asset)
        try await edits?.fetch([place.asset])
        let latest = live.shown.values.first { $0.place.asset == place.asset && $0.develop != nil }
        if let settings = latest?.develop, let engine = library.engine {
            let isClean = try await edits?.isUnsent(id) == false
            _ = try await engine.takeDevelop(settings, for: id, label: String(localized: "Continued from another device"))
            // (that device sends it: it is no edit of this one)
            if isClean { try await edits?.followed(id) }
        }
        // (a small copy is enough to begin with)
        if isFreed(id) { Task { await library.report { try await bringBack([id]) } } }
        return id
    }
}
