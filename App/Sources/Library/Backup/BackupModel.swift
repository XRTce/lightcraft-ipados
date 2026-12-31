import Foundation
import LightCraftBridge
import Observation

/// Backing up the library and bringing it back. Goes on when its screen or window closes.
@Observable
final class BackupModel {
    /// Where the last backup went, one tap away while its drive is connected.
    nonisolated struct Destination: Codable, Sendable {
        var name: String
        var bookmark: Data
        var lastBackup: Date?
    }

    /// A backup the person chose to restore, shown before anything happens.
    struct Found { let folder: URL; let info: BackupInfo }

    private let library: LibraryModel
    private(set) var destination: Destination?
    private(set) var isRunning = false
    var found: Found?
    /// What the last backup or restore did, until the person has seen it.
    var outcome: String?
    private static let key = "backupDestination"

    init(library: LibraryModel) {
        self.library = library
        destination = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Destination.self, from: $0) }
    }

    var task: BackgroundTask? { rescueTask ?? library.tasks.first { $0.kind == "backup" || $0.kind == "restore" } }
    /// Restores while the library does not open: then no engine runs that could.
    private var rescue: Rescue?
    private var rescueTask: BackgroundTask?

    func backUpAgain() async {
        guard let destination else { return }
        var stale = false
        guard let folder = try? URL(resolvingBookmarkData: destination.bookmark, bookmarkDataIsStale: &stale) else {
            library.failure = String(localized: "“\(destination.name)” isn't connected. Connect it, or choose a folder again.")
            return
        }
        await backUp(to: folder)
    }

    func backUp(to folder: URL) async {
        guard let engine = library.engine else { return }
        await run(folder) {
            let done = try await engine.backUp(to: folder)
            if done.cancelled { return String(localized: "The backup was stopped. The next one goes on from there.") }
            // (the bookmark is made while the folder is open)
            self.remember(Destination(name: folder.lastPathComponent, bookmark: try folder.bookmarkData(), lastBackup: .now))
            return done.message
        }
    }

    /// Read what a folder holds, to ask before the library is replaced.
    func look(in folder: URL) async {
        await run(folder) {
            let path = folder.path(percentEncoded: false)
            let info = try await Task.detached { try backupInfo(folder: path) }.value
            guard let info else { return String(localized: "There is no LightCraft backup in “\(folder.lastPathComponent)”.") }
            self.found = Found(folder: folder, info: info)
            return nil
        }
    }

    func restore(_ found: Found) async {
        if let engine = library.engine { 
            return await run(found.folder) {
                await library.restoring?()
                defer { library.restored?() }
                return try await engine.restoreBackup(from: found.folder).message
            }
        }
        guard let library = library.folder else { return }
        await run(found.folder) {
            let rescue = Rescue()
            self.rescue = rescue
            let watch = Task {
                while !Task.isCancelled {
                    rescueTask = rescue.task()
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
            defer {
                watch.cancel()
                (self.rescue, rescueTask) = (nil, nil)
            }
            let (from, to) = (found.folder.path(percentEncoded: false), library.path(percentEncoded: false))
            await self.library.restoring?()
            defer { self.library.restored?() }
            return try await Task.detached { try rescue.restore(folder: from, dir: to) }.value.message
        }
    }

    func stop() {
        rescue?.cancel()
        guard let task, let engine = library.engine else { return }
        Task { await library.report { try await engine.cancelTask(task.id) } }
    }

    private func run(_ folder: URL, _ work: () async throws -> String?) async {
        guard !isRunning else { return }
        isRunning = true
        let opened = folder.startAccessingSecurityScopedResource()
        await library.report { outcome = try await work() }
        if opened { folder.stopAccessingSecurityScopedResource() }
        isRunning = false
    }

    private func remember(_ destination: Destination) {
        self.destination = destination
        UserDefaults.standard.set(try? JSONEncoder().encode(destination), forKey: Self.key)
    }

    nonisolated deinit {}
}

nonisolated extension BackupSummary {
    var message: String {
        var lines = [counted("Backed up: ^[\(Int(photos)) photo](inflect: true). New files: \(Int(copied)).")]
        if withoutOriginal > 0 {
            lines.append(counted("On other drives or missing: the originals of ^[\(Int(withoutOriginal)) photo](inflect: true). The backup has only their edits."))
        }
        return (lines + problems(failed, String(localized: "Could not be read (\(failed.count)):"))).joined(separator: "\n")
    }
}

nonisolated extension RestoreSummary {
    var message: String {
        if cancelled { return String(localized: "Nothing was restored. Your library is as it was.") }
        var lines = [counted("Restored: ^[\(Int(photos)) photo](inflect: true).")]
        lines += problems(failed, String(localized: "Originals that could not be restored (\(failed.count)):"))
        let name = URL(filePath: setAside).lastPathComponent
        lines.append(String(localized: "The library you had before is in the Files app as “\(name)”. Delete it there when you no longer need it."))
        return lines.joined(separator: "\n")
    }
}

/// The first few files that went wrong, under a heading.
private nonisolated func problems(_ failed: [ImportFailure], _ heading: String) -> [String] {
    failed.isEmpty ? [] : [heading] + failed.prefix(5).map { "\(URL(filePath: $0.path).lastPathComponent): \($0.reason)" }
}
