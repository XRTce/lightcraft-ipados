import Photos

/// Adding finished files to the system's photo library.
nonisolated enum PhotosLibrary {
    /// Asks for the right to add only; an album needs full access, as iPadOS has it.
    static func add(_ files: [URL], album: String) async throws -> ExportReport {
        var report = ExportReport()
        var collection: String?
        if !album.isEmpty {
            if await PHPhotoLibrary.requestAuthorization(for: .readWrite) == .authorized {
                collection = try await identifier(ofAlbum: album)
            } else {
                report.notes.append(
                    String(localized: "The photos are not in the album “\(album)”: that needs full access to Photos, in Settings ▸ Apps ▸ LightCraft."))
            }
        }
        if collection == nil {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                throw Problem(String(localized: "LightCraft may not add to Photos. Allow it in Settings ▸ Apps ▸ LightCraft, or export to a folder."))
            }
        }
        for file in files where file.pathExtension.lowercased() != "xmp" {
            do {
                let target = collection
                try await PHPhotoLibrary.shared().performChanges {
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: .photo, fileURL: file, options: nil)
                    if let target, let asset = request.placeholderForCreatedAsset,
                        let found = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [target], options: nil).firstObject
                    {
                        PHAssetCollectionChangeRequest(for: found)?.addAssets([asset] as NSArray)
                    }
                }
                report.files.append(file)
            } catch {
                report.failed.append(.init(name: file.lastPathComponent, reason: error.localizedDescription))
            }
            // (made a copy of its own)
            try? FileManager.default.removeItem(at: file)
        }
        return report
    }

    private static func identifier(ofAlbum title: String) async throws -> String? {
        func find() -> String? {
            let options = PHFetchOptions()
            options.predicate = NSPredicate(format: "title = %@", title)
            return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject?.localIdentifier
        }
        if let found = find() { return found }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
        }
        return find()
    }
}
