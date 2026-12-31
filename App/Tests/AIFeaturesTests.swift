import SwiftUI
import Testing
@testable import LightCraftPad

/// The page of AI features, what it asks for, and the model that comes with the app.
@Suite(.serialized)
struct AIFeaturesTests {
    private func models(_ json: String) throws -> FaceModels { try JSONDecoder().decode(FaceModels.self, from: Data(json.utf8)) }
    private func model(_ id: String, _ role: String, installed: Bool = false, host: String? = "example.org") -> String {
        #"{"id":"\#(id)","name":"\#(id)","role":"\#(role)","licence":{"name":"MIT"},"sizeBytes":100,"installed":\#(installed),"selected":\#(installed)\#(host.map { #","downloadHost":"\#($0)""# } ?? "")}"#
    }

    @Test func onlyWhatIsMissingIsDownloaded() throws {
        func wanted(_ list: String...) throws -> [String] { AIFeatures.wanted(try models(#"{"enabled":false,"models":[\#(list.joined(separator: ","))]}"#)).map(\.id) }
        #expect(try wanted(model("d", "detector"), model("own", "embedder", host: nil), model("small", "embedder"), model("big", "embedder")) == ["d", "small"])
        #expect(try wanted(model("d", "detector", installed: true), model("small", "embedder"), model("big", "embedder", installed: true)) == [])
        #expect(try wanted(model("d", "detector"), model("own", "embedder", installed: true, host: nil), model("small", "embedder")) == ["d"])
    }

    @Test func aiDefringeWorksWithoutAnythingToSetUp() async throws {
        let (library, home) = try await TestMedia.library()
        defer { try? FileManager.default.removeItem(at: home) }
        let engine = try #require(library.engine)
        try await engine.run(.removeDefringeModel)
        await library.features.installDefringe()
        #expect(try await engine.ask(Call("aiDefringe.status"), as: JSON.self)["model"]["id"].string == AIFeatures.ownDefringe)

        // black twigs before a white sky, with the purple rim a lens gives them
        let file = home.appending(path: "twigs.png")
        try fringed().pngData()!.write(to: file)
        let photo = try #require(try await engine.importPhotos(["paths": JSON([file.path(percentEncoded: false)]), "mode": "copy"]).imported.first)
        func purple() async throws -> Double {
            let folder = home.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            _ = try await engine.export([photo], options: ["format": "png"], to: folder)
            return try Self.purple(try #require(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first))
        }
        let before = try await purple()
        try await engine.run(.defringe(photo, on: true))
        let after = try await purple()
        #expect(before > 2, "there is a rim to take off")
        #expect(after < before * 0.6, "from \(before) to \(after)")
    }

    private func fringed() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        (format.scale, format.opaque) = (1, true)
        return UIGraphicsImageRenderer(size: CGSize(width: 640, height: 480), format: format).image { c in
            UIColor.white.setFill()
            c.fill(CGRect(x: 0, y: 0, width: 640, height: 480))
            for (color, wide) in [(UIColor(red: 0.62, green: 0.42, blue: 0.86, alpha: 1), 5.0), (UIColor(white: 0.08, alpha: 1), 0)] {
                color.setFill()
                for x in stride(from: 40.0, to: 600, by: 70) { c.fill(CGRect(x: x - wide / 2, y: 0, width: 14 + wide, height: 480)) }
            }
        }
    }

    /// How much more red and blue than green there is, on average, in levels.
    private static func purple(_ file: URL) throws -> Double {
        let image = try #require(UIImage(contentsOfFile: file.path(percentEncoded: false))?.cgImage), (w, h) = (image.width, image.height)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let context = try #require(CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum = 0
        for i in stride(from: 0, to: px.count, by: 4) { sum += max(0, min(Int(px[i]), Int(px[i + 2])) - Int(px[i + 1])) }
        return Double(sum) / Double(w * h)
    }

    @Test func thePageSaysWhatIsThereAndWhatIsMissing() async throws {
        let (library, home) = try await TestMedia.library()
        defer { try? FileManager.default.removeItem(at: home) }
        await library.features.refresh()
        #expect(library.failure == nil)
        for feature in AIFeatures.Feature.allCases {
            #expect(library.features.state(feature) == .ready || library.features.state(feature) == .missing)
            if library.features.state(feature) == .missing { #expect(library.features.bytes(feature) > 1_000_000) }
        }
        let size = CGSize(width: 700, height: 1250)
        let page = try await TestMedia.shot(NavigationStack { AIFeaturesView() }.environment(library), size: size)
        Attachment.record(try #require(page.pngData()), named: "ai-features.png")
        let terms = try await TestMedia.shot(GetTerms(asked: AIFeatures.Feature.allCases).environment(library), size: size)
        Attachment.record(try #require(terms.pngData()), named: "ai-terms.png")
    }
}
