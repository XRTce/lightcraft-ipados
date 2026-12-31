import Foundation
import LightCraftBridge
import os

/// Brings the chosen files of a card or camera to an import that is already running, each when its turn comes.
nonisolated final class CameraDelivery: ImportSupply {
    /// Where the import finds the files, in the order asked for.
    let paths: [String]
    /// The files are our own copies; otherwise they are read where they are.
    let isStaged: Bool
    private let courier: Courier

    /// `staging`: a folder of ours, used if the files cannot be read where they are.
    @MainActor
    init(_ files: [CameraFile], from camera: any Camera, staging: URL, isConnected: @escaping () -> Bool) async {
        var places: [URL] = []
        for file in files {
            guard isConnected(), let url = await camera.url(of: file) else { break }
            places.append(url)
        }
        isStaged = places.count < files.count
        if isStaged { places = Self.places(for: files, in: staging) }
        paths = places.map { $0.path(percentEncoded: false) }
        // (a file is offered once, whatever a camera lists)
        let jobs = Dictionary(zip(paths, zip(files, places).map { ($0, $1) }), uniquingKeysWith: { first, _ in first })
        courier = Courier(camera: camera, jobs: jobs, isStaged: isStaged, isConnected: isConnected)
    }

    static let gone = String(localized: "It was disconnected.")

    /// The two halves of a RAW+JPEG stay side by side; files of one name from two folders do not meet.
    private static func places(for files: [CameraFile], in staging: URL) -> [URL] {
        var folders: [String: String] = [:]
        var taken: Set<String> = []
        return files.map { file in
            let folder = folders[file.folder, default: String(folders.count)]
            folders[file.folder] = folder
            // (only the last part: a name must not lead out of the folder)
            let name = URL(filePath: file.name).lastPathComponent
            var place = "\(folder)/\(name)", n = 1
            while !taken.insert(place.lowercased()).inserted { (place, n) = ("\(folder)-\(n)/\(name)", n + 1) }
            return staging.appending(path: place)
        }
    }

    // Both are called on the import's own thread, which has nothing else to do until the file is there.

    func bring(path: String) -> String? {
        let courier = courier
        return wait(or: Self.gone) { await courier.bring(path) }
    }

    func video(path: String) -> String {
        wait(or: "{}") {
            let facts = await VideoFrames.facts(of: URL(filePath: path))
            return (try? JSONEncoder().encode(facts)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        }
    }

    private func wait<T: Sendable>(or none: T, _ work: @escaping @Sendable () async -> T) -> T {
        let result = OSAllocatedUnfairLock(initialState: none), done = DispatchSemaphore(value: 0)
        Task.detached {
            let value = await work()
            result.withLock { $0 = value }
            done.signal()
        }
        done.wait()
        return result.withLock { $0 }
    }

    /// Give up the file on its way. Stop the import first, or the file counts as failed.
    @MainActor func stop() { courier.stop() }
    @MainActor func finish() { courier.finish() }
}

private final class Courier {
    private let camera: any Camera
    private let jobs: [String: (file: CameraFile, place: URL)]
    private let isStaged: Bool
    private let isConnected: () -> Bool
    /// Those the import may still be reading.
    private var opened: [URL] = []
    private var download: Task<Void, any Error>?
    private var isStopped = false
    /// More than one batch of the import; the system lends only so many at a time.
    private static let openAtOnce = 32

    init(camera: any Camera, jobs: [String: (CameraFile, URL)], isStaged: Bool, isConnected: @escaping () -> Bool) {
        (self.camera, self.isStaged, self.isConnected) = (camera, isStaged, isConnected)
        self.jobs = jobs.mapValues { (file: $0.0, place: $0.1) }
    }

    func bring(_ path: String) async -> String? {
        guard isConnected() else { return CameraDelivery.gone }
        guard !isStopped else { return CancellationError().localizedDescription }
        guard let (file, place) = jobs[path] else { return String(localized: "The camera no longer has it.") }
        guard isStaged else {
            if place.startAccessingSecurityScopedResource() { opened.append(place) }
            if opened.count > Self.openAtOnce { opened.removeFirst().stopAccessingSecurityScopedResource() }
            return nil
        }
        do {
            try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            let download = Task { try await camera.download(file, to: place) }
            self.download = download
            defer { self.download = nil }
            try await download.value
            let bytes = try place.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard bytes > 0, file.bytes == 0 || UInt64(bytes) == file.bytes else { throw Problem(String(localized: "It did not arrive whole.")) }
            if let taken = file.taken { try? FileManager.default.setAttributes([.modificationDate: taken], ofItemAtPath: path) }
            return nil
        } catch {
            // (a part of a file must not look like a photo)
            try? FileManager.default.removeItem(at: place)
            return isConnected() ? error.localizedDescription : CameraDelivery.gone
        }
    }

    func stop() {
        isStopped = true
        download?.cancel()
    }

    func finish() {
        opened.forEach { $0.stopAccessingSecurityScopedResource() }
        opened = []
    }

    nonisolated deinit {}
}
