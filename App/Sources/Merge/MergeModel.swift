import Foundation
import LightCraftBridge
import Observation

nonisolated enum MergeKind: String, Identifiable, Hashable, Sendable {
    case hdr, panorama, hdrPanorama
    var id: Self { self }
    var least: Int { self == .hdrPanorama ? 4 : 2 }
}

/// What the person can choose about a merge. Kept for the next one.
nonisolated struct MergeOptions: Codable, Equatable, Sendable {
    nonisolated enum Deghost: String, Codable, CaseIterable, Identifiable, Sendable { case none, low, medium, high; var id: Self { self } }
    nonisolated enum Projection: String, Codable, CaseIterable, Identifiable, Sendable { case auto, spherical, cylindrical, perspective; var id: Self { self } }

    var align = true
    var deghost = Deghost.none
    var showsDeghosting = false
    var projection = Projection.auto
    /// 0 to 100: how far the edges are bent to fill the frame.
    var boundaryWarp = 0.0
    var autoCrop = true
    var fillEdges = false
    var autoSettings = true
    var stack = false
    /// `nil`: as large as the photos give.
    var maxMegapixels: Double?
}

/// The running merge. One at a time; it goes on when its sheet or window closes.
@Observable
final class MergeModel {
    struct Outcome {
        var photos: [UInt64] = []
        /// In words.
        var failed: [String] = []
        var cancelled = false

        var message: String {
            var lines: [String] = []
            if !photos.isEmpty { lines.append(photos.count == 1 ? String(localized: "The merged photo is in your library.") : String(localized: "\(photos.count) merged photos are in your library.")) }
            if cancelled { lines.append(String(localized: "Stopped before the end.")) }
            return (lines + failed).joined(separator: "\n")
        }
    }

    var options: MergeOptions { didSet { UserDefaults.standard.set(try? JSONEncoder().encode(options), forKey: "mergeOptions") } }
    private(set) var isRunning = false
    private(set) var isStopping = false
    private var finished = 0
    private var total = 0
    /// Until the person has seen it.
    var outcome: Outcome?

    private let library: LibraryModel

    init(library: LibraryModel) {
        self.library = library
        let saved = UserDefaults.standard.data(forKey: "mergeOptions")
        options = saved.flatMap { try? JSONDecoder().decode(MergeOptions.self, from: $0) } ?? MergeOptions()
    }

    private var task: BackgroundTask? { library.tasks.first { $0.kind == "merge" } }

    /// 0 to 1.
    var progress: Double {
        let part = task.map { $0.total == 0 ? 0 : Double($0.done) / Double($0.total) } ?? 0
        return total == 0 ? 0 : (Double(finished) + part) / Double(total)
    }
    var progressText: String {
        total > 1 ? String(localized: "Merging \(min(finished + 1, total)) of \(total)") : String(localized: "Merging Photos")
    }

    func stop() {
        guard isRunning else { return }
        isStopping = true
        cancelTask()
    }

    /// Also stops a preview, so a merge does not wait for it.
    func cancelTask() {
        guard let task, let engine = library.engine else { return }
        Task { await library.report { try await engine.cancelTask(task.id) } }
    }

    /// Merge each of `sets` into a photo. One that fails is told, and the others still run.
    func start(_ kind: MergeKind, _ sets: [[UInt64]]) {
        guard !isRunning, let engine = library.engine else { return }
        (isRunning, isStopping, finished, total) = (true, false, 0, sets.count)
        let call = Call.merge(kind, options)
        Task {
            var outcome = Outcome()
            try? await BackgroundWork.run(
                String(localized: "Merging Photos"), progress: { [self] in (progress, progressText) }, cancel: { [self] in stop() }
            ) {
                for set in sets where !isStopping {
                    do {
                        outcome.photos.append(try await engine.merge(call, photos: set, availableMemory: availableMemory()))
                    } catch {
                        if !isStopping { outcome.failed.append(text(of: error)) }
                    }
                    finished += 1
                }
            }
            outcome.cancelled = isStopping
            isRunning = false
            self.outcome = outcome
        }
    }

    nonisolated deinit {}
}
