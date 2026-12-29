import Foundation

/// Files of a folder that are listed but not on this iPad: iCloud Drive and other file providers fetch them when asked.
nonisolated enum ProviderFiles {
    /// Those in `urls` (files and folders) whose contents are still away.
    @concurrent static func away(in urls: [URL]) async -> [URL] {
        urls.flatMap { url -> [URL] in
            guard url.hasDirectoryPath else { return isAway(url) ? [url] : [] }
            let keys: [URLResourceKey] = [.isRegularFileKey, .ubiquitousItemDownloadingStatusKey]
            guard let all = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: .skipsHiddenFiles) else { return [] }
            return all.compactMap { $0 as? URL }.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true && isAway($0) }
        }
    }

    private static func isAway(_ file: URL) -> Bool {
        if let status = (try? file.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?.ubiquitousItemDownloadingStatus { return status == .notDownloaded }
        // (other providers: the file system marks files without contents)
        var info = stat()
        return lstat(file.path(percentEncoded: false), &info) == 0 && info.st_flags & UInt32(SF_DATALESS) != 0
    }

    /// Returns when the file is here. A coordinated read makes its provider bring it.
    static func fetch(_ file: URL) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                var failure: NSError?
                NSFileCoordinator().coordinate(readingItemAt: file, options: .withoutChanges, error: &failure) { _ in }
                // (a file that is gone is no failure of the coordination)
                do {
                    if let failure { throw failure }
                    _ = try file.checkResourceIsReachable()
                    done.resume()
                } catch { done.resume(throwing: error) }
            }
        }
    }
}
