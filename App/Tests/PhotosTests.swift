import Photos
import PhotosUI
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import LightCraftPad

/// With the system's photo library. Needs `xcrun simctl privacy <device> grant photos io.github.xrtce.LightCraftPad`.
struct PhotosTests {
    nonisolated static var mayUsePhotos: Bool { PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized }

    @Test(.enabled(if: PhotosTests.mayUsePhotos, "the app has no access to Photos"), arguments: [UTType.heic, .jpeg])
    func originalsArriveByteForByte(_ type: UTType) async throws {
        let from = try TestMedia.folder(), to = try TestMedia.folder()
        defer { [from, to].forEach { try? FileManager.default.removeItem(at: $0) } }
        let file = try TestMedia.photo(Int.random(in: 0..<10), in: from, type: type)
        nonisolated(unsafe) var id: String?
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, fileURL: file, options: nil)
            id = request.placeholderForCreatedAsset?.localIdentifier
        }
        let item = PhotosPickerItem(itemIdentifier: try #require(id))
        let problems = try await PhotosOriginals.copy([item], into: to) { _ in }
        #expect(problems.isEmpty, "\(problems)")
        let folder = to.appending(path: "0")
        let name = try #require(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).first)
        #expect(try Data(contentsOf: folder.appending(path: name)) == Data(contentsOf: file))
    }

    @Test(.enabled(if: PhotosTests.mayUsePhotos, "the app has no access to Photos"))
    func anExportReachesPhotosInItsAlbum() async throws {
        let from = try TestMedia.folder()
        defer { try? FileManager.default.removeItem(at: from) }
        let album = "LightCraft Test"
        let report = try await PhotosLibrary.add([try TestMedia.photo(1, in: from)], album: album)
        #expect(report.isClean && report.files.count == 1, "\(report)")
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title = %@", album)
        let found = try #require(PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject)
        #expect(PHAsset.fetchAssets(in: found, options: nil).count > 0)
    }
}
