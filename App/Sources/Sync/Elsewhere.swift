import Foundation
import LightCraftBridge

/// Originals that are in Immich and not here: photos of other devices, and those whose space was freed.
extension SyncModel {
    /// Photos in Immich, put there by any of the person's devices, that this library does not have.
    func elsewhere() async throws -> [String] {
        guard let edits else { return [] }
        let here = Set(await edits.links().values)
        return try await edits.listed().subtracting(here).sorted()
    }

    func immich() async throws -> Immich {
        guard let server else { throw Problem(String(localized: "Sync is off.")) }
        return try await servers.immich(server)
    }

    /// Get a photo and its edits. `small`: only a copy to edit stays here. Returns its number in this library.
    @discardableResult
    func fetch(_ asset: String, small: Bool = false) async throws -> UInt64 {
        if let here = await edits?.links().first(where: { $0.value == asset })?.key { return here }
        guard let engine = library.engine, let edits, let store else { throw Problem(String(localized: "The library is not open.")) }
        let immich = try await immich(), details = try await immich.details(asset)
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try folder.checkSpace(for: UInt64(details.bytes ?? 0) * 2 + 300_000_000)
        let name = details.name.replacing("/", with: "-")
        let file = folder.appending(path: name.isEmpty || name.hasPrefix(".") ? "\(asset).jpg" : name)
        try await immich.download(asset, to: file)
        let done = try await engine.importPhotos(["paths": JSON([file.path(percentEncoded: false)]), "mode": "copy"])
        // (the same file was here already, not known to be the same)
        let known = photos.first { $0.value.sha1 != nil && $0.value.sha1 == details.sha1 }?.key
        guard let id = done.imported.first ?? done.restored.first ?? known else {
            throw Problem(done.failed.first?.reason ?? String(localized: "“\(name)” is here already."))
        }
        let bytes = try await engine.syncPhotos().first { $0.id == id }?.bytes ?? UInt64(details.bytes ?? 0)
        try keep(id, SyncedPhoto(state: .there, name: name, bytes: bytes, sha1: details.sha1, asset: asset), in: store)
        try await edits.link(id, to: asset)
        try await edits.fetch([asset])
        if small { _ = try await free([id]) }
        return id
    }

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
            guard file.standardizedFileURL.path(percentEncoded: false).hasPrefix(home) else { keep(String(localized: "The original is on a drive, not on this iPad.")); continue }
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
            guard let asset = photos[id]?.asset else { isLost = true; continue }
            let file = URL(filePath: path)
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
