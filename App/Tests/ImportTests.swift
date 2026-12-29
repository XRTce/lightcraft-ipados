import Foundation
import Testing
import UIKit
@testable import LightCraftPad

/// Importing through the same model the import sheet uses, from a folder of generated photos.
struct ImportTests {
    @Test func aFolderIsReviewedImportedAndNotOfferedAgain() async throws {
        let folder = URL.temporaryDirectory.appending(path: "Card \(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (index, color) in [UIColor.red, .green, .blue].enumerated() {
            let picture = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200)).image { context in
                color.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
            }
            try #require(picture.jpegData(compressionQuality: 0.9)).write(to: folder.appending(path: "IMG_\(index).jpg"))
        }

        let home = URL.temporaryDirectory.appending(path: "Library \(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: home) }
        let library = LibraryModel(folder: home)
        library.start()
        try await wait { library.engine != nil }
        let importer = ImportModel(library: library)

        await importer.open([folder])
        #expect(importer.shots.count == 3 && importer.chosen.count == 3)
        let review = try #require(importer.review)
        let engine = try #require(library.engine)
        let picture = try await engine.candidateThumbnail(review, importer.shots[0].id, longEdge: 128)
        #expect(picture.width > 0)

        importer.chosen.remove(importer.shots[0].id)
        await importer.startImport()
        #expect(importer.result?.hasPrefix("2 ") == true, "only what was chosen")
        #expect(library.failure == nil && !importer.isBusy)
        try await wait { library.photos.count == 2 }

        await importer.open([folder])
        #expect(importer.chosen.count == 1, "only the photo that is still new")
        importer.close()
        #expect(!importer.isBusy)
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition())
    }
}
