import Foundation
import LightCraftBridge
import Observation

/// Originals that stay on drives: keeps their folders open for the engine, which reads files by path, and knows which
/// photos are out of reach.
@Observable
final class StorageModel {
    /// A folder outside the app that photos were added from.
    nonisolated struct Folder: Codable, Identifiable, Sendable, Equatable {
        var name: String
        /// Where the library's photos expect it.
        var path: String
        var bookmark: Data
        var id: String { path }
    }

    nonisolated struct FoundPhotos: Decodable, Sendable { let found: [JSON]; let ambiguous: [JSON] }

    private let library: LibraryModel
    private(set) var folders: [Folder]
    /// Every photo that depends on a drive or is missing.
    private(set) var photos: [UInt64: DrivePhoto] = [:]
    /// Out of reach, but with a smart preview here.
    private(set) var standIns: Set<UInt64> = []
    private(set) var isAdding = false
    /// What adding or finding did, until the person has seen it.
    var outcome: String?
    /// Open until the drive goes: closing one would take its photos from the engine.
    private var open: [String: URL] = [:]
    private var checking = false
    /// The library's size when `photos` was read.
    private var known = -1
    private static let key = "externalFolders"

    init(library: LibraryModel) {
        self.library = library
        folders = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Folder].self, from: $0) } ?? []
    }

    /// The original was given up on purpose: it is in Immich.
    @ObservationIgnored var isElsewhere: (UInt64) -> Bool = { _ in false }

    var offline: [DrivePhoto] { photos.values.filter { $0.offline && !isElsewhere($0.id) } }
    func isConnected(_ folder: Folder) -> Bool { open[folder.path] != nil }
    func isOffline(_ photo: UInt64) -> Bool { photos[photo]?.offline == true }

    /// The folder's name for a photo on a drive.
    func drive(of photo: DrivePhoto) -> String? { folders.first { photo.path.hasPrefix($0.path) }?.name }

    /// What to say before an export that needs originals that are away; `nil`: all are there.
    func missingForExport(_ ids: [UInt64]) -> String? {
        let away = ids.compactMap { photos[$0] }.filter { $0.offline && !isElsewhere($0.id) }
        guard !away.isEmpty else { return nil }
        let names = Set(away.compactMap(drive)).sorted().formatted()
        return names.isEmpty
            ? counted("Missing: the originals of ^[\(away.count) photo](inflect: true). Those with a smart preview are exported small, others can’t be exported.")
            : counted("The originals of ^[\(away.count) photo](inflect: true) are on \(names), which isn’t connected. Connect it to export in full size: without it, those with a smart preview are exported small and others not at all.")
    }

    // MARK: Drives

    /// Before the library opens, and whenever a drive may have come or gone. `true`: one did.
    @discardableResult
    func openFolders() async -> Bool {
        guard !folders.isEmpty else { return false }
        let (all, opened) = (folders, open)
        // (a drive that is spinning up answers late)
        let now = await Task.detached { all.map { Self.look(for: $0, opened: opened[$0.path]) } }.value
        var changed = false
        for (folder, url) in zip(all, now) {
            guard let index = folders.firstIndex(of: folder) else { continue }
            let path = url?.path(percentEncoded: false)
            changed = changed || (open[folder.path] == nil) != (url == nil) || (path != nil && path != folder.path)
            open[folder.path] = nil
            guard let url, let path else { continue }
            if path != folder.path {
                // (waits for the library when this is before it opens: the next look moves the photos)
                guard let engine = library.engine else {
                    open[folder.path] = url
                    continue
                }
                do { _ = try await engine.folderMoved(from: folder.path, to: path) } catch {
                    library.failure = String(localized: "“\(folder.name)” is connected, but its photos were not found on it. \(text(of: error))")
                }
                folders[index].path = path
                save()
            }
            open[path] = url
        }
        return changed
    }

    /// The folder's place now, open to read. `nil`: not connected.
    private nonisolated static func look(for folder: Folder, opened: URL?) -> URL? {
        if let opened {
            if (try? opened.checkResourceIsReachable()) == true { return opened }
            opened.stopAccessingSecurityScopedResource()
        }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: folder.bookmark, bookmarkDataIsStale: &stale) else { return nil }
        let access = url.startAccessingSecurityScopedResource()
        if (try? url.checkResourceIsReachable()) == true { return url }
        if access { url.stopAccessingSecurityScopedResource() }
        return nil
    }

    /// Notices drives and new photos while the app is in front; iPadOS sends no word of them.
    func watch() async {
        while !Task.isCancelled {
            let changed = await openFolders()
            if changed { library.redrawAll() }
            if changed || known != library.photos.count { await refresh() }
            try? await Task.sleep(for: .seconds(5))
        }
    }

    func refresh() async {
        guard !checking, let engine = library.engine else { return }
        checking = true
        known = library.photos.count
        await library.report {
            photos = Dictionary(try await engine.drivePhotos().map { ($0.id, $0) }) { $1 }
            standIns = Set(photos.values.filter { $0.offline && $0.smartPreview }.map(\.id))
        }
        checking = false
    }

    // MARK: Adding and finding

    /// Add the photos of a folder without copying them. With smart previews they can be edited while it is away.
    func add(_ url: URL, smartPreviews: Bool) async {
        guard !isAdding, let engine = library.engine, let path = remember(url) else { return }
        isAdding = true
        await library.report {
            let done = try await engine.importPhotos(["paths": JSON([path]), "mode": "add"])
            if smartPreviews, !done.imported.isEmpty { try await engine.run(.makeSmartPreviews(of: done.imported)) }
            outcome = done.message()
        }
        isAdding = false
        await refresh()
    }

    /// Look for missing originals in a folder.
    func find(in url: URL) async {
        let known = Set(folders.map(\.path))
        guard let path = remember(url) else { return }
        guard let result = await library.ask(.findMissing(in: path), as: FoundPhotos.self) else { return }
        // (nothing needs a folder that has none of them)
        if result.found.isEmpty, !known.contains(path), let folder = folders.first(where: { $0.path == path }) { forget(folder) }
        library.redrawAll()
        await refresh()
        var lines = [counted("Found: ^[\(result.found.count) photo](inflect: true). Still missing: \(offline.count).")]
        if !result.ambiguous.isEmpty { lines.append(String(localized: "Unchanged, because several files have their name: \(result.ambiguous.count).")) }
        outcome = lines.joined(separator: "\n")
    }

    /// The photos stay in the library, out of reach.
    func forget(_ folder: Folder) {
        folders.removeAll { $0 == folder }
        open.removeValue(forKey: folder.path)?.stopAccessingSecurityScopedResource()
        save()
    }

    func count(in folder: Folder) -> Int { photos.values.count { $0.path.hasPrefix(folder.path) } }

    /// Keep access to a folder just picked, over restarts. Returns its path.
    private func remember(_ url: URL) -> String? {
        let access = url.startAccessingSecurityScopedResource()
        let path = url.path(percentEncoded: false)
        if folders.contains(where: { $0.path == path }) {
            if open[path] == nil { open[path] = url } else if access { url.stopAccessingSecurityScopedResource() }
            return path
        }
        do {
            folders.append(Folder(name: url.lastPathComponent, path: path, bookmark: try url.bookmarkData()))
            open[path] = url
            save()
            return path
        } catch {
            if access { url.stopAccessingSecurityScopedResource() }
            library.failure = text(of: error)
            return nil
        }
    }

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(folders), forKey: Self.key) }

    nonisolated deinit {}
}
