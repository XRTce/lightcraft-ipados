import LightCraftBridge
import SwiftUI
import Testing
@testable import LightCraftPad

/// Pictures of what the demo library cannot show, kept with the results: to look at, not to compare.
@Suite(.serialized) @MainActor
struct DataPictures {
    /// A photo as a Fujifilm camera writes it: the recipe is in the maker's own part of the metadata.
    private func fujifilmPhoto(in folder: URL) throws -> URL {
        let file = try TestMedia.photo(1, in: folder)
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 255), UInt8(v >> 8 & 255)] }
        func le32(_ v: Int) -> [UInt8] { le16(v & 0xffff) + le16(v >> 16 & 0xffff) }
        func entry(_ tag: Int, _ type: Int, _ count: Int, _ value: [UInt8]) -> [UInt8] { le16(tag) + le16(type) + le32(count) + (value + [0, 0, 0, 0]).prefix(4) }
        let settings = [
            entry(0x1040, 9, 1, le32(-32)), entry(0x1041, 9, 1, le32(-16)), entry(0x1047, 9, 1, le32(32)), entry(0x1048, 9, 1, le32(64)),
            entry(0x1401, 3, 1, le16(0x600)), entry(0x1402, 3, 1, le16(0x200)),
        ]
        // (piece by piece: one long sum is too much for Xcode 26's compiler)
        func joined(_ pieces: [[UInt8]]) -> [UInt8] { Array(pieces.joined()) }
        let maker = Array("FUJIFILM".utf8), none = le32(0)
        let note = joined([maker, le32(12), le16(settings.count)] + settings + [none])
        // header 8, first directory 2 + 24 + 4, the maker's name 10, second directory 2 + 12 + 4
        let (name, exif) = (38, 48)
        let first = joined([Array("II".utf8), le16(42), le32(8), le16(2), entry(0x010f, 2, 9, le32(name)), entry(0x8769, 4, 1, le32(exif)), none])
        let second = joined([maker, [0, 0], le16(1), entry(0x927c, 7, note.count, le32(exif + 18)), none])
        let part = joined([Array("Exif".utf8), [0, 0], first, second, note])
        let length = part.count + 2
        let jpeg = try Data(contentsOf: file)
        let marker: [UInt8] = [0xff, 0xe1, UInt8(length >> 8), UInt8(length & 255)]
        try (jpeg.prefix(2) + Data(marker + part) + jpeg.dropFirst(2)).write(to: file)
        return file
    }

    private func keep(_ view: some View, _ library: LibraryModel, _ name: String, _ size: CGSize) async throws {
        let picture = try await TestMedia.shot(view.environment(library).environment(Router()).environment(StorageModel(library: library)).environment(TestMedia.sync(library)), size: size)
        Attachment.record(try #require(picture.pngData()), named: "\(name).png")
    }

    @Test func theRecipeOfAFujifilmPhoto() async throws {
        let (library, home) = try await TestMedia.library()
        defer { try? FileManager.default.removeItem(at: home) }
        let engine = try #require(library.engine)
        let file = try fujifilmPhoto(in: home)
        let id = try #require(try await engine.importPhotos(["paths": JSON([file.path(percentEncoded: false)]), "mode": "add"]).imported.first)
        let recipe = try await engine.ask(.filmRecipe(of: id), as: FilmRecipe.self)
        #expect(recipe.present && recipe.text?.contains("Classic Chrome") == true && recipe.lines?.isEmpty == false)
        // (it is empty until the engine has answered, and must ask although it is)
        let section = UIHostingController(rootView: RecipeSection(photo: id).environment(library))
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.rootViewController = section
        window.isHidden = false
        defer { window.isHidden = true }
        try await TestMedia.wait { section.sizeThatFits(in: CGSize(width: 340, height: 5000)).height > 100 }
        await library.run(.select([id])).value
        try await keep(InfoPanel().background(Design.panel).environment(\.colorScheme, .dark), library, "info-recipe", CGSize(width: 340, height: 2200))
    }

    @Test func aFaceModelFromAFile() async throws {
        let library = LibraryModel(folder: nil)
        _ = try await library.opened()
        let people = PeopleModel(library: library)
        let model = #"{"id":"m","name":"Example Faces, small","role":"embedder","licence":{"name":"MIT","url":"https://example.com/licence","notice":"For research and private use. The people who trained it give no warranty."},"provenance":null,"sizeBytes":13000000,"installed":false,"selected":false,"downloadHost":null}"#
        for (name, answer) in [
            ("face-model", #"{"fileName":"faces.onnx","model":\#(model),"assumptions":["The model expects faces of 112 by 112 pixels."],"reason":null,"alreadyInstalled":false}"#),
            ("face-model-refused", #"{"fileName":"faces.onnx","model":null,"assumptions":[],"reason":"This is not an ONNX model.","alreadyInstalled":false}"#),
        ] {
            let inspected = try JSONDecoder().decode(PeopleModel.Inspected.self, from: Data(answer.utf8))
            try await keep(FaceModelFile(file: URL(filePath: "/none/faces.onnx"), inspected: inspected, people: people), library, name, CGSize(width: 560, height: 620))
        }
    }

    /// With a list of one lens in place of the download.
    @Test func theMetadataSettingsWithALensList() async throws {
        let folder = try TestMedia.folder("Lenses")
        defer { try? FileManager.default.removeItem(at: folder) }
        let list = #"<lensdatabase version="1"><mount><name>Test</name></mount><lens><maker>Test</maker><model>Test 35mm f/2</model><mount>Test</mount><cropfactor>1</cropfactor><calibration><distortion model="ptlens" focal="35" a="0.01" b="-0.03" c="0"/></calibration></lens></lensdatabase>"#
        try Data(list.utf8).write(to: folder.appending(path: "lens.xml"))
        setenv("LIGHTCRAFT_LENSFUN_DIR", folder.path(percentEncoded: false), 1)
        defer { unsetenv("LIGHTCRAFT_LENSFUN_DIR") }
        let library = LibraryModel(folder: nil)
        _ = try await library.opened()
        try await keep(NavigationStack { MetadataSettingsView() }, library, "metadata-settings-lenses", CGSize(width: 560, height: 1700))
    }
}
