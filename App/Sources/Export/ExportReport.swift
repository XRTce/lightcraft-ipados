import Foundation
import LightCraftBridge

/// What an export did, all its presets together.
nonisolated struct ExportReport: Equatable, Sendable {
    struct Origin: Equatable, Sendable { let photo: UInt64; let preset: String? }
    struct Failure: Equatable, Sendable { let name: String; let reason: String }

    var files: [URL] = []
    /// The photo each of `files` shows, and the preset it was made with.
    var origins: [URL: Origin] = [:]
    var bytes: UInt64 = 0
    var skipped = 0
    var failed: [Failure] = []
    var cancelled = false
    /// Things that went differently than asked, in words.
    var notes: [String] = []

    mutating func add(_ summary: ExportSummary, preset: String? = nil) {
        files += summary.files.map { URL(filePath: $0) }
        for (file, photo) in zip(summary.files, summary.photos) { origins[URL(filePath: file)] = Origin(photo: photo, preset: preset) }
        bytes += summary.bytes
        skipped += Int(clamping: summary.skipped)
        failed += summary.failed.map { Failure(name: $0.name, reason: translated($0.reason)) }
        cancelled = cancelled || summary.cancelled
    }

    /// Nothing the person must know beyond that it is done.
    var isClean: Bool { failed.isEmpty && !cancelled && notes.isEmpty && skipped == 0 }

    var message: String {
        var lines = [String(localized: "\(files.count) files, \(size(bytes)).")]
        if cancelled { lines.append(String(localized: "Stopped before the end.")) }
        if skipped > 0 { lines.append(String(localized: "\(skipped) were there already and were left alone.")) }
        lines += notes
        if !failed.isEmpty { lines.append(String(localized: "\(failed.count) could not be exported:")) }
        lines += failed.prefix(5).map { "\($0.name): \($0.reason)" }
        if failed.count > 5 { lines.append(String(localized: "…and \(failed.count - 5) more.")) }
        return lines.joined(separator: "\n")
    }
}

nonisolated func size(_ bytes: UInt64) -> String { Int64(clamping: bytes).formatted(.byteCount(style: .file)) }

/// A folder from the Files picker that the app may open again: on this iPad, a drive, or a file provider.
nonisolated struct SavedFolder: Codable, Identifiable, Hashable, Sendable {
    let name: String
    let bookmark: Data
    var id: Data { bookmark }

    init?(_ url: URL) {
        guard let bookmark = try? url.bookmarkData() else { return nil }
        self.bookmark = bookmark
        name = url.lastPathComponent
    }

    /// Use it between `startAccessingSecurityScopedResource` and `stop…`.
    func url() throws -> URL {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale) else {
            throw Problem(String(localized: "“\(name)” isn't connected. Connect it, or choose it again."))
        }
        return url
    }
}

/// An error that is told to the person as it is.
nonisolated struct Problem: LocalizedError, Equatable, Sendable {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

nonisolated extension URL {
    /// What can be written to the volume this is on; `nil` when it does not say.
    var freeSpace: UInt64? {
        let values = try? resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // (the first counts what iPadOS can purge, and is 0 on other volumes)
        if let free = values?.volumeAvailableCapacityForImportantUsage, free > 0 { return UInt64(free) }
        return values?.volumeAvailableCapacity.map { UInt64(max($0, 0)) }
    }

    /// Throws, in words, when `bytes` do not fit.
    func checkSpace(for bytes: UInt64) throws {
        guard let free = freeSpace, free < bytes else { return }
        throw Problem(String(localized: "This needs about \(size(bytes)), but only \(size(free)) are free there."))
    }
}

/// Folders for files on their way to somewhere else. The caller removes them; those of an ended app go at the next start.
nonisolated enum Staging {
    private static let root = URL.cachesDirectory.appending(path: "Staging", directoryHint: .isDirectory)

    static func make() throws -> URL {
        let folder = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func remove(_ folder: URL?) { folder.map { try? FileManager.default.removeItem(at: $0) } }
    static func removeAll() { remove(root) }
}
