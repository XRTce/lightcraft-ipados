import Foundation

/// A folder in Files whose photos join the library by themselves, for photos that come from other apps, a Mac or the network.
/// They stay where they are.
@MainActor
enum NewPhotosFolder {
    static let folder = URL.documentsDirectory.appending(path: "New Photos", directoryHint: .isDirectory)
    static let key = "newPhotosFolder"
    private static var isLooking = false

    private nonisolated struct Look: Decodable, Sendable {
        let folder: String?
        let `import`: JSON?
    }

    static func setWatching(_ on: Bool, in library: LibraryModel, folder: URL = folder) async {
        if on {
            do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
                library.failure = text(of: error)
                return
            }
        }
        await library.run(.watchFolder(on ? folder.path(percentEncoded: false) : nil)).value
    }

    /// While the app is in front. (iPadOS moves the app's folders now and then, so the engine is told the path each time.)
    static func watch(for library: LibraryModel) async {
        guard library.engine != nil, UserDefaults.standard.bool(forKey: key) else { return }
        await setWatching(true, in: library)
        while !Task.isCancelled {
            await look(for: library)
            try? await Task.sleep(for: .seconds(5))
        }
    }

    /// A file is taken once its size is the same in two looks: until then it is still being copied.
    static func look(for library: LibraryModel) async {
        // (the import sheet and a card have the engine to themselves)
        guard !isLooking, let engine = library.engine, !library.tasks.contains(where: { $0.kind == "import" }) else { return }
        isLooking = true
        defer { isLooking = false }
        await library.report {
            let look: Look = try await engine.ask(.scanWatchedFolder)
            guard let new = look.import, new != .null else { return }
            let done = try await engine.importPhotos(new)
            if let first = done.failed.first { library.failure = counted("Not added from “New Photos”: ^[\(done.failed.count) file](inflect: true).") + " " + first.reason }
        }
    }
}
