import AVFoundation
import CoreGraphics
import LightCraftBridge
import PDFKit
import Testing
@testable import LightCraftPad

/// Slideshow, print and video.
struct ShowTests {
    @Test func titlesComeOnceBeforeAndAfterTheSlides() {
        var order = SlideOrder([1, 2])
        order.hasEnding = true
        order.showIntro()
        var seen = [order.item]
        while order.move(1, repeats: false) { seen.append(order.item) }
        #expect(seen == [.intro, .photo(1), .photo(2), .ending])
        #expect(order.item(1, repeats: false) == nil)
        #expect(order.move(-1, repeats: false) && order.item == .photo(2), "back from the ending")
        #expect(order.item(1, repeats: true) == .photo(1), "a show that repeats has no ending")
    }

    @Test func aPausedSlideStandsStill() {
        var clock = SlideClock()
        let start = Date(timeIntervalSince1970: 1000)
        clock.run(true, at: start)
        clock.run(false, at: start + 2)
        #expect(clock.seconds(at: start + 50) == 2)
        clock.run(true, at: start + 60)
        #expect(clock.seconds(at: start + 61) == 3)
    }

    @Test func colorsSurviveTheWayToTheEngine() {
        for text in ["#000000", "#ff8000", "#204060"] { #expect(hexText(hexColor(text)) == text) }
    }

    @Test func aStyleSendsWhatChangedAndShowsWhatTheEngineMadeOfIt() async throws {
        let library = LibraryModel(folder: nil)
        let engine = try await library.opened()
        var redrawn = 0
        let style = SlideStyle(library: library) { redrawn += 1 }
        await style.load()
        style[.layout][number: "marginLeft", default: 0] = 0.2
        style[.overlays][part: "ratingStars"][flag: "enabled", default: false] = true
        style[.overlays][list: "texts"].append(SlideValues(values: ["text": "{file}"]))
        style[.titles][part: "intro"][flag: "enabled", default: false] = true
        await style.finish()
        #expect(redrawn == 1 && library.failure == nil, "\(library.failure ?? "")")
        #expect(style[.layout][number: "marginBottom", default: 0] == 0.2, "linked margins move together")
        #expect(style[.overlays][list: "texts"].last?.values["size"] != nil, "the engine filled in the rest")
        let titles: SlideshowTitles = try await engine.ask(.slideshowStyle("titles"))
        #expect(titles.intro.enabled && !titles.ending.enabled)
        let stars: JSON = try await engine.ask(.slideshowStyle("overlays"))
        #expect(stars["ratingStars"]["enabled"].bool == true)
    }

    @Test func pagesHaveTheSizeThatWasChosen() async throws {
        let library = LibraryModel(folder: nil)
        let engine = try await library.opened()
        try await TestMedia.wait { library.photos.count > 5 }
        let file = try TestMedia.folder().appending(path: "pages.pdf")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var settings = PageSettings()
        settings.landscape = true
        try await engine.run(.setPrint(settings.printParameters))
        try await engine.printPDF(library.photos.prefix(2).map(\.id), to: file, preview: false)
        let pages = try #require(PDFDocument(url: file))
        let page = try #require(pages.page(at: 0)).bounds(for: .mediaBox)
        #expect(pages.pageCount == 2 && abs(page.width - 841.9) < 1 && abs(page.height - 595.3) < 1, "\(page)")

        settings.columns = 2
        settings.rows = 2
        try await engine.contactSheetPDF(library.photos.prefix(5).map(\.id), options: settings.sheetParameters, to: file)
        #expect(PDFDocument(url: file)?.pageCount == 2)
    }

    @Test func aPrinterProfileIsKeptAndUsed() async throws {
        let library = LibraryModel(folder: nil)
        let engine = try await library.opened()
        try await TestMedia.wait { library.photos.count > 2 }
        let folder = try TestMedia.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let profile = try #require(CGColorSpace(name: CGColorSpace.displayP3)?.copyICCData()) as Data
        let source = folder.appending(path: "Paper.icc"), file = folder.appending(path: "page.pdf")
        try profile.write(to: source)
        try Data("nothing".utf8).write(to: folder.appending(path: "None.icc"))
        let before = UserDefaults.standard.data(forKey: "pageSettings")
        defer { UserDefaults.standard.set(before, forKey: "pageSettings") }
        let model = PrintModel(photos: library.photos.prefix(1).map(\.id), library: library)
        model.settings = PageSettings()
        await model.begin()
        defer { model.end() }
        model.use(profile: folder.appending(path: "None.icc"))
        try await TestMedia.wait { library.failure != nil }
        #expect(model.settings.profile == nil, "a file that is no profile is not taken")
        library.failure = nil
        model.use(profile: source)
        try await TestMedia.wait { model.settings.profile != nil }
        let name = try #require(model.settings.profile)
        #expect(model.profiles.contains(name))
        try FileManager.default.removeItem(at: source)
        try await engine.run(.setPrint(model.settings.printParameters))
        try await engine.printPDF(model.photos, to: file, preview: true)
        #expect(try Data(contentsOf: file).range(of: Data("/OutputIntents".utf8)) != nil, "the page is converted for the profile")
        // (read back as from a template, and back to the printer's own)
        let now: PrintPages = try await engine.ask(.printSettings)
        var read = PageSettings()
        read.read(now.settings)
        #expect(read.profile == name)
        model.removeProfile()
        #expect(model.settings.profile == nil && !model.profiles.contains(name))
        read.read(now.settings)
        #expect(read.profile == nil, "a profile that is not here is not used")
        try await engine.run(.setPrint(model.settings.printParameters))
        try await engine.printPDF(model.photos, to: file, preview: true)
        #expect(try Data(contentsOf: file).range(of: Data("/OutputIntents".utf8)) == nil)
    }

    @Test func aPackageOfSizesIsLaidOutAndKeptAsATemplate() async throws {
        let library = LibraryModel(folder: nil)
        let engine = try await library.opened()
        try await TestMedia.wait { library.photos.count > 2 }
        try await engine.run(Call("print.reset"))
        let photos = library.photos.prefix(2).map(\.id)
        let before = UserDefaults.standard.data(forKey: "pageSettings")
        defer { UserDefaults.standard.set(before, forKey: "pageSettings") }
        let model = PrintModel(photos: photos, library: library)
        model.settings = PageSettings()
        model.settings.layout = .free
        await model.begin()
        defer { model.end() }
        model.add(CGSize(width: 4, height: 6))
        try await TestMedia.wait { model.frames.count == 1 && model.canPrint }
        model.add(CGSize(width: 3, height: 2))
        try await TestMedia.wait { model.frames.count == 2 && model.canPrint }
        #expect(model.frames.map(\.photo) == photos, "each size takes the next photo")
        let small = try #require(model.frames.last)
        model.move(small, x: 4, y: 8)
        try await TestMedia.wait { model.frames.last?.rect.y == 8 }
        model.put(small, onPage: 0)
        model.addPage()
        try await TestMedia.wait { model.pageCount == 2 && model.page == 1 }
        #expect(model.frames.isEmpty, "a new page is empty")

        let name = "Test \(UUID().uuidString)"
        model.saveTemplate(name)
        try await TestMedia.wait { model.templates.contains { $0.name == name } }
        model.settings.layout = .photos
        model.settings.margin = 1
        try await TestMedia.wait { model.pageCount == 1 && model.canPrint }
        model.apply(try #require(model.templates.first { $0.name == name }))
        try await TestMedia.wait { model.settings.layout == .free && model.frames.count == 2 && model.frames.allSatisfy { $0.photo != nil } }
        #expect(model.settings.margin == 0.25 && library.failure == nil, "\(library.failure ?? "")")
        var file: URL?
        try await TestMedia.wait { model.canPrint }
        model.prepare { file = $0 }
        try await TestMedia.wait { file != nil }
        #expect(PDFDocument(url: try #require(file))?.pageCount == 2)
        model.reset()
        try await TestMedia.wait { model.settings == PageSettings() && model.pages?.frames.isEmpty == true && model.canPrint }
        #expect(model.templates.contains { $0.name == name })
        model.delete(try #require(model.templates.first { $0.name == name }))
        try await TestMedia.wait { !model.templates.contains { $0.name == name } }
    }

    @Test(arguments: [AVVideoCodecType.h264, .hevc])
    func aVideoPlaysAndATrimLeavesTheOriginalAlone(_ codec: AVVideoCodecType) async throws {
        let folder = try TestMedia.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try await TestMedia.video(codec, in: folder)
        let before = try Data(contentsOf: file)
        let player = AVPlayer(url: file)
        player.play()
        try await TestMedia.wait { player.currentTime().seconds > 0.3 }
        player.pause()

        let range = CMTimeRange(start: CMTime(value: 300, timescale: 600), end: CMTime(value: 900, timescale: 600))
        let clip = try await VideoFrames.saveClip(of: file, range: range, name: "Part")
        #expect(abs(try await AVURLAsset(url: clip).load(.duration).seconds - 1) < 0.1)
        let frame = try await VideoFrames.saveFrame(of: file, at: CMTime(value: 1, timescale: 1), name: "Frame")
        #expect(CGImageSourceCreateWithURL(frame as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }?.width == 640)
        #expect(try Data(contentsOf: file) == before)

        // the card's video joins the library with what the system knows of it
        let (library, home) = try await TestMedia.library()
        defer { try? FileManager.default.removeItem(at: home) }
        let importer = ImportModel(library: library)
        await importer.open([folder])
        #expect(importer.shots.count == 1 && importer.shots[0].isVideo)
        await importer.startImport()
        try await TestMedia.wait { library.photos.count == 1 }
        #expect(library.photos[0].video && library.photos[0].width == 640 && library.photos[0].height == 360)
        #expect(try await library.engine?.thumbnail(library.photos[0].id, longEdge: 200).width == 200)
        await importer.open([folder])
        #expect(importer.shots.first?.isNew == false, "not offered again")
        importer.close()
        [clip, frame].forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) }
    }
}
