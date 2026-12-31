import Foundation

nonisolated enum OwnFiles {
    nonisolated struct Held: Sendable { let from, to: URL }

    /// Take those of `paths` that are in `folder` out of it, into `held`; `failed` could not be moved and stay.
    static func hold(_ paths: [String], in folder: URL, at held: URL) -> (files: [Held], failed: Int) {
        let own = folder.resolvingSymlinksInPath().path(percentEncoded: false)
        let inside = own.hasSuffix("/") ? own : own + "/"
        var files: [Held] = [], failed = 0
        for path in paths {
            // (resolved, so that no "..", link or lookalike name leads out of the folder)
            let file = URL(filePath: path).resolvingSymlinksInPath()
            guard file.path(percentEncoded: false).hasPrefix(inside) else { continue }
            let to = held.appending(path: UUID().uuidString)
            do {
                try FileManager.default.createDirectory(at: held, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: file, to: to)
                files.append(Held(from: file, to: to))
            } catch CocoaError.fileNoSuchFile {
            } catch { failed += 1 }
        }
        return (files, failed)
    }

    /// Back to where they were. Nothing is written over; returns those that could not go back.
    static func putBack(_ files: [Held]) -> [Held] {
        files.filter { file in
            do {
                try FileManager.default.createDirectory(at: file.from.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: file.to, to: file.from)
                return false
            } catch { return true }
        }
    }
}

/// The files of emptied photos: out of the library at once, deleted for good only after a while, so that Undo brings photos back whole.
final class EmptiedFiles {
    /// The engine's name of the step.
    static let step = "Empty Recently Deleted"
    static let folder = URL.applicationSupportDirectory.appending(path: "Emptied", directoryHint: .isDirectory)
    private struct Batch { let id = UUID(); var files: [OwnFiles.Held] }

    /// One for each time it was emptied, the last one last; also when the files were kept.
    private var emptied: [Batch] = []
    private var undone: [Batch] = []
    private let own, held: URL, time: Duration

    init(own: URL = .documentsDirectory, held: URL = EmptiedFiles.folder, time: Duration = .seconds(600)) { (self.own, self.held, self.time) = (own, held, time) }

    /// What an earlier run of the app left. Its steps cannot be undone any more.
    static func clear() {
        let old = URL.temporaryDirectory.appending(path: "Emptied-\(UUID().uuidString)")
        guard (try? FileManager.default.moveItem(at: folder, to: old)) != nil else { return }
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: old) }
    }

    /// Returns how many files could not be taken out.
    func take(_ paths: [String]) async -> Int {
        undone = []
        return await hold(paths)
    }

    private func hold(_ paths: [String]) async -> Int {
        let (own, held) = (own, held)
        let (files, failed) = await Task.detached { OwnFiles.hold(paths, in: own, at: held) }.value
        let batch = Batch(files: files)
        emptied.append(batch)
        guard !files.isEmpty else { return failed }
        Task { [weak self, time] in
            try? await Task.sleep(for: time)
            await self?.delete(batch.id)
        }
        return failed
    }

    private func delete(_ id: UUID) async {
        guard let index = emptied.firstIndex(where: { $0.id == id }) else { return }
        let files = emptied[index].files
        // (the step can still be undone; there are no files for it then)
        emptied[index].files = []
        await Task.detached { for file in files { try? FileManager.default.removeItem(at: file.to) } }.value
    }

    /// Before the step is undone. Returns how many files could not go back.
    func putBack() async -> Int {
        guard var batch = emptied.popLast() else { return 0 }
        let files = batch.files
        let left = await Task.detached { OwnFiles.putBack(files) }.value
        let kept = Set(left.map(\.to))
        batch.files.removeAll { kept.contains($0.to) }
        undone.append(batch)
        return left.count
    }

    /// After the step was done again.
    func takeAgain() async -> Int {
        guard let batch = undone.popLast() else { return 0 }
        return await hold(batch.files.map { $0.from.path(percentEncoded: false) })
    }

    nonisolated deinit {}
}
