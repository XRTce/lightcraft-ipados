import Foundation

nonisolated enum OwnFiles {
    /// Delete those of `paths` that are in `folder`; returns how many could not be.
    static func delete(_ paths: [String], in folder: URL) -> Int {
        let own = folder.resolvingSymlinksInPath().path(percentEncoded: false)
        let inside = own.hasSuffix("/") ? own : own + "/"
        return paths.count { path in
            // (resolved, so that no "..", link or lookalike name leads out of the folder)
            let file = URL(filePath: path).resolvingSymlinksInPath()
            guard file.path(percentEncoded: false).hasPrefix(inside) else { return false }
            do { try FileManager.default.removeItem(at: file) } catch CocoaError.fileNoSuchFile { return false } catch { return true }
            return false
        }
    }
}
