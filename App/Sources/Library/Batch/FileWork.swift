import Foundation
import Observation

/// Work on many files that takes a while: one photo after the other, so that the app stays usable, and it can be stopped.
@Observable
final class FileWork {
    private(set) var title = ""
    private(set) var done = 0
    private(set) var total = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    var isRunning: Bool { total > 0 }
    func stop() { task?.cancel() }

    private nonisolated struct Converted: Decodable, Sendable { let converted: [JSON]; let skipped: JSON?; let warnings: [[JSON]]? }
    private nonisolated struct Pumped: Decodable, Sendable { let running: Bool; let done: Int?; let total: Int?; let result: JSON? }

    /// Write each raw photo as DNG beside its original, which stays.
    func convertToDNG(_ ids: [UInt64], in library: LibraryModel) {
        start(String(localized: "Converting to DNG"), ids.count) { [self] in
            var (converted, warnings, failures) = (0, [String](), [String]())
            for id in ids {
                guard !Task.isCancelled, let engine = library.engine else { break }
                do {
                    let answer: Converted = try await engine.ask(.convertToDNG([id]))
                    converted += answer.converted.count
                    warnings += (answer.warnings ?? []).compactMap { $0.last?.string }
                } catch {
                    failures.append(text(of: error))
                }
                done += 1
            }
            let skipped = done - converted - failures.count
            var lines: [String] = []
            if skipped > 0 { lines.append(counted("Left as before: ^[\(skipped) photo](inflect: true). Only raw photos can be converted, and not when the DNG belongs to another photo.")) }
            if !failures.isEmpty { lines.append(counted("Not converted: ^[\(failures.count) photo](inflect: true).") + " " + failures[0]) }
            lines += Set(warnings).sorted().prefix(3)
            if !lines.isEmpty { library.failure = lines.joined(separator: "\n") }
        }
    }

    /// Read the metadata files beside a folder's photos, or write them.
    func folderMetadata(_ path: String, save: Bool, in library: LibraryModel) {
        start(save ? String(localized: "Saving Metadata to Files") : String(localized: "Reading Metadata from Files"), 1) { [self] in
            guard let planned = await library.ask(save ? .saveFolderMetadata(path) : .readFolderMetadata(path), as: JSON.self) else { return }
            total = max(Int(planned["total"].double ?? 1), 1)
            while let step = await library.ask(.pumpFolderMetadata, as: Pumped.self) {
                done = step.done ?? done
                if !step.running {
                    let failed = step.result?["failed"].array ?? []
                    if let first = failed.first {
                        let why = first["error"].string ?? ""
                        library.failure = save
                            ? counted("Metadata not saved: ^[\(failed.count) photo](inflect: true).") + " " + why
                            : counted("Without a metadata file that can be read: ^[\(failed.count) photo](inflect: true).") + " " + why
                    }
                    return
                }
                // (stopped: what is planned must still be ended, or the engine keeps it for a minute)
                if Task.isCancelled, let row = library.tasks.first(where: { ["saveMetadata", "readMetadata"].contains($0.kind) }) {
                    try? await library.engine?.cancelTask(row.id)
                }
                await Task.yield()
            }
        }
    }

    private func start(_ title: String, _ count: Int, _ work: @escaping () async -> Void) {
        guard !isRunning else { return }
        (self.title, done, total) = (title, 0, count)
        task = Task {
            await work()
            total = 0
        }
    }

    nonisolated deinit {}
}
