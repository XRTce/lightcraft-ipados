import Foundation
import UniformTypeIdentifiers

/// Photos and folders dropped from other apps.
enum DroppedFiles {
    /// The best first: a raw photo often brings a small picture along.
    static let types: [UTType] = [.folder, .rawImage, .image, .movie]

    /// Copy what `providers` bring into `folder`. Returns what did not arrive, in words.
    static func copy(_ providers: [NSItemProvider], into folder: URL, copied: (Int) -> Void) async throws -> [String] {
        var problems: [String] = []
        for (index, provider) in providers.enumerated() {
            try Task.checkCancellation()
            do {
                // (two cards may both have an IMG_0001)
                let place = folder.appending(path: String(index), directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
                try await copy(provider, into: place)
            } catch {
                problems.append("\(provider.suggestedName ?? String(localized: "A file")): \(error.localizedDescription)")
            }
            copied(index + 1)
        }
        return problems
    }

    private static func copy(_ provider: NSItemProvider, into folder: URL) async throws {
        let offered = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        guard let type = types.lazy.compactMap({ wanted in offered.first { $0.conforms(to: wanted) } }).first else {
            throw Problem(String(localized: "This is not a photo."))
        }
        let name = await originalName(of: provider)
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            // The file is gone, or closed, when the handler returns.
            let take: @Sendable (URL?, (any Error)?) -> Void = { url, error in
                done.resume(with: Result {
                    guard let url else { throw error ?? Problem(String(localized: "The other app did not send it.")) }
                    let opened = url.startAccessingSecurityScopedResource()
                    defer { if opened { url.stopAccessingSecurityScopedResource() } }
                    try FileManager.default.copyItem(at: url, to: folder.appending(path: name ?? url.lastPathComponent))
                })
            }
            if type.conforms(to: .folder) {
                _ = provider.loadInPlaceFileRepresentation(forTypeIdentifier: type.identifier) { @Sendable url, _, error in take(url, error) }
            } else {
                _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier, completionHandler: take)
            }
        }
    }

    /// What the file is called where it comes from. An app that suggests no name gives us copies called "Panasonic raw 2 image.rw2".
    private static func originalName(of provider: NSItemProvider) async -> String? {
        guard provider.suggestedName == nil, provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { return nil }
        return await withCheckedContinuation { done in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url.flatMap { $0.isFileURL ? $0.lastPathComponent : nil }) }
        }
    }
}
