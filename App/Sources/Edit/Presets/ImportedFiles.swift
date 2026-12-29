import Foundation

/// Files the person chose outside the app are readable only between these two calls.
func withAccess<T>(to urls: [URL], _ work: ([String]) async -> T) async -> T {
    let opened = urls.filter { $0.startAccessingSecurityScopedResource() }
    defer { opened.forEach { $0.stopAccessingSecurityScopedResource() } }
    return await work(urls.map { $0.path(percentEncoded: false) })
}

/// `[[file, reason]]`, as the engine's imports report what they could not read.
nonisolated func failures(_ rows: [[JSON]]) -> String {
    rows.map { row in
        let file = row.first?.string.map { ($0 as NSString).lastPathComponent } ?? ""
        return row.count > 1 ? "\(file): \(row[1].string ?? "")" : file
    }
    .joined(separator: "\n")
}
