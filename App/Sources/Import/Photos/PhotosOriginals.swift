import Photos
import PhotosUI
import SwiftUI

/// The files behind photos picked from the system's library: raw and HEIC as the camera wrote them, without edits.
nonisolated enum PhotosOriginals {
    /// Copy them into `folder`, downloading from iCloud where needed. Returns what did not arrive, in words.
    /// The picker itself needs no permission, but gives a photo as it looks now; the original needs access to Photos.
    static func copy(_ items: [PhotosPickerItem], into folder: URL, copied: @MainActor (Int) -> Void) async throws -> [String] {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        let mayRead = status == .authorized || status == .limited
        var problems: [String] = []
        var edited = 0
        for (index, item) in items.enumerated() {
            try Task.checkCancellation()
            let place = folder.appending(path: String(index), directoryHint: .isDirectory)
            do {
                try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
                let asset = mayRead ? item.itemIdentifier.flatMap { PHAsset.fetchAssets(withLocalIdentifiers: [$0], options: nil).firstObject } : nil
                if let asset {
                    try await copy(asset, into: place)
                } else {
                    guard let file = try await item.loadTransferable(type: PickedFile.self) else {
                        throw Problem(String(localized: "Photos did not send it."))
                    }
                    try FileManager.default.moveItem(at: file.url, to: place.appending(path: file.url.lastPathComponent))
                    edited += 1
                }
            } catch {
                problems.append(String(localized: "Photo \(index + 1): \(error.localizedDescription)"))
            }
            await copied(index + 1)
        }
        if edited > 0 {
            problems.append(
                String(localized: "\(edited) came as they look in Photos, not as originals: LightCraft may not read them. Allow it in Settings ▸ Apps ▸ LightCraft ▸ Photos."))
        }
        return problems
    }

    /// A raw and the JPEG taken with it both come. Of a Live Photo only the still.
    private static func copy(_ asset: PHAsset, into folder: URL) async throws {
        let wanted: Set<PHAssetResourceType> = [.photo, .alternatePhoto, .video]
        let resources = PHAssetResource.assetResources(for: asset).filter { wanted.contains($0.type) }
        guard !resources.isEmpty else { throw Problem(String(localized: "Photos has no original of it.")) }
        for resource in resources {
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = true
            let file = folder.appending(path: URL(filePath: resource.originalFilename).lastPathComponent)
            try await PHAssetResourceManager.default().writeData(for: resource, toFile: file, options: options)
        }
    }
}

/// A picked photo as a file, without loading it into memory.
private nonisolated struct PickedFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { try Self(copying: $0.file) }
        FileRepresentation(importedContentType: .movie) { try Self(copying: $0.file) }
    }

    /// (the file is only lent)
    init(copying file: URL) throws {
        url = try Staging.make().appending(path: file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: url)
    }
}
