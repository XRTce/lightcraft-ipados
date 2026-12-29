import Foundation

/// Points a photo whose file is gone at the file the person found.
nonisolated enum FoundOriginal {
    /// Where copies go of files that the app may not read again later.
    static let folder = URL.documentsDirectory.appending(path: "Found Originals", directoryHint: .isDirectory)

    /// The path to give the engine: the file itself where the app can always reach it, else a copy of it.
    /// `open`: folders outside the app that it keeps access to.
    static func place(_ file: URL, open: [String], copiesIn folder: URL = folder) throws -> String {
        let access = file.startAccessingSecurityScopedResource()
        defer { if access { file.stopAccessingSecurityScopedResource() } }
        let path = file.resolvingSymlinksInPath().path(percentEncoded: false)
        let own = URL.documentsDirectory.resolvingSymlinksInPath().path(percentEncoded: false)
        if ([own] + open).contains(where: { path.hasPrefix($0.trimmingSuffix("/") + "/") }) { return file.path(percentEncoded: false) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var target = folder.appending(path: file.lastPathComponent)
        var number = 1
        while FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) {
            number += 1
            target = folder.appending(path: "\(file.deletingPathExtension().lastPathComponent)-\(number).\(file.pathExtension)")
        }
        try FileManager.default.copyItem(at: file, to: target)
        return target.path(percentEncoded: false)
    }
}
