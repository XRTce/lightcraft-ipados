import ImageIO
import XCTest

/// Card in, import, merge, deliver: on a library of its own, with files made for the test.
final class DeliveryTests: XCTestCase {
    private nonisolated(unsafe) var folders: [URL] = []

    override func tearDown() {
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        folders = []
    }

    @MainActor
    private func folder(_ name: String) throws -> URL {
        let folder = try TestMedia.folder(name)
        folders.append(folder)
        return folder
    }

    /// The app with a new library, reviewing `card`.
    @MainActor
    private func start(card: URL, _ more: [String] = []) throws -> XCUIApplication {
        let app = XCUIApplication()
        let home = try folder("Home")
        app.launchArguments = ["-testLibrary", home.appending(path: "Library").path(percentEncoded: false), "-importFrom", card.path(percentEncoded: false)] + more
        app.launch()
        return app
    }

    @MainActor
    private func importAll(_ app: XCUIApplication, _ count: Int) {
        let start = app.buttons["import-start"]
        XCTAssertTrue(start.waitForExistence(timeout: 90))
        XCTAssertTrue(app.buttons["Import \(count)"].waitForExistence(timeout: 60), "\(count) are new")
        start.tap()
        XCTAssertTrue(app.alerts["Import"].waitForExistence(timeout: 90))
    }

    @MainActor
    func testACardIsImportedAndItsBracketMerged() throws {
        let card = try folder("Card")
        for n in 0..<4 { try TestMedia.photo(n, in: card) }
        _ = try TestMedia.bracket(in: card)
        try Data("not a photo".utf8).write(to: card.appending(path: "BROKEN.JPG"))
        let app = try start(card: card)
        let any = app.descendants(matching: .any)

        // (that one of them is broken shows when it is read)
        XCTAssertTrue(app.buttons["Import 8"].waitForExistence(timeout: 90))
        XCTAssertTrue(app.buttons["HDR_0.jpg"].waitForExistence(timeout: 30))
        keep("import-review", both: true)
        app.buttons["import-options"].tap()
        XCTAssertTrue(app.navigationBars["Import Options"].waitForExistence(timeout: 30))
        keep("import-options", both: true)
        app.reveal(any["import-backup"].firstMatch)
        XCTAssertTrue(any["import-backup"].firstMatch.exists)
        app.swipeUp()
        keep("import-options-end")
        app.navigationBars["Import Options"].buttons["Done"].tap()
        importAll(app, 8)
        XCTAssertTrue(app.alerts["Import"].staticTexts.containing(NSPredicate(format: "label CONTAINS 'BROKEN.JPG'")).firstMatch.exists)
        keep("import-result")

        // (not now: the bracket is still found later)
        app.alerts.buttons["OK"].tap()
        let place = app.row("place-brackets", "HDR Brackets")
        if !place.exists { app.buttons["Show Sidebar"].firstMatch.tap() }
        XCTAssertTrue(place.waitForExistence(timeout: 30))
        place.tap()
        XCTAssertTrue(app.buttons["bracket-merge"].waitForExistence(timeout: 30))
        keep("brackets", both: true)
        app.buttons["bracket-merge"].tap()
        XCTAssertTrue(any["merge-preview"].waitForExistence(timeout: 90))
        keep("merge", both: true)
        app.buttons["merge-start"].tap()
        XCTAssertTrue(app.alerts["Merge"].waitForExistence(timeout: 120))
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(app.buttons["bracket-open"].waitForExistence(timeout: 30), "the list knows that it is merged")
        app.buttons["bracket-open"].tap()
        XCTAssertTrue(any["loupe"].waitForExistence(timeout: 60))
        keep("merged")
        app.goBack()
        XCTAssertTrue(app.buttons["bracket-open"].waitForExistence(timeout: 30), "back to the brackets, where it was opened")

        // A bracket can lose a photo, and get it back.
        app.buttons["bracket-edit"].firstMatch.tap()
        app.buttons["Remove Photos or Split…"].firstMatch.tap()
        let remove = app.buttons.matching(identifier: "bracket-remove")
        XCTAssertTrue(remove.firstMatch.waitForExistence(timeout: 10))
        let count = remove.count
        keep("bracket-edit", both: true)
        remove.element(boundBy: count - 1).tap()
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "count == %d", count - 1), evaluatedWith: remove)], timeout: 20), .completed)
        app.buttons["brackets-undo"].tap()
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "count == %d", count), evaluatedWith: remove)], timeout: 20), .completed)
        app.buttons["bracket-done"].tap()

        let photos = app.staticTexts["All Photos"].firstMatch
        if !photos.exists { app.buttons["Show Sidebar"].firstMatch.tap() }
        XCTAssertTrue(photos.waitForExistence(timeout: 30))
        photos.tap()
        XCTAssertTrue(app.buttons["test-card"].waitForExistence(timeout: 30))
        app.buttons["test-card"].tap()
        XCTAssertTrue(app.buttons["Import 1"].waitForExistence(timeout: 60), "the same card offers only what did not come")
        keep("import-again")
        app.buttons["Show Imported"].firstMatch.exists ? app.buttons["Show Imported"].firstMatch.tap() : app.switches["Show Imported"].firstMatch.tap()
        XCTAssertTrue(app.buttons["HDR_0.jpg"].waitForExistence(timeout: 30))
        keep("import-known")
        app.buttons["Cancel"].tap()
    }

    /// Two brackets shot without a pause are found as one of six photos.
    @MainActor
    func testALongBracketIsSplit() throws {
        let card = try folder("Card")
        _ = try TestMedia.bracket(in: card, times: 2)
        let app = try start(card: card)
        importAll(app, 6)
        app.alerts.buttons["OK"].tap()
        let place = app.row("place-brackets", "HDR Brackets")
        if !place.exists { app.buttons["Show Sidebar"].firstMatch.tap() }
        XCTAssertTrue(place.waitForExistence(timeout: 30))
        place.tap()
        let brackets = app.buttons.matching(identifier: "bracket-merge")
        func waits(_ count: Int) {
            XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "count == %d", count), evaluatedWith: brackets)], timeout: 30), .completed, "\(count) brackets")
        }
        waits(1)
        app.buttons["bracket-edit"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Split into 2 × 3"].firstMatch.waitForExistence(timeout: 10))
        keep("split-menu")
        app.buttons["Split into 2 × 3"].firstMatch.tap()
        waits(2)
        keep("split")
        app.buttons["brackets-merge-all"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Each Bracket (2)'")).firstMatch.waitForExistence(timeout: 60), "merged as they were split")
        app.buttons["Cancel"].firstMatch.tap()

        app.buttons["brackets-undo"].tap()
        waits(1)
        app.buttons["bracket-edit"].firstMatch.tap()
        app.buttons["Remove Photos or Split…"].firstMatch.tap()
        XCTAssertEqual(app.buttons.matching(identifier: "bracket-split").count, 3)
        keep("split-edit", both: true)
        app.buttons.matching(identifier: "bracket-split").firstMatch.tap()
        waits(2)
    }

    /// A plugged-in camera, played by a folder: noticed, listed, chosen from, imported, followed.
    @MainActor
    func testAConnectedCameraIsOfferedAndFollowed() throws {
        let camera = try folder("Camera")
        for n in 0..<30 { try TestMedia.photo(n, in: camera) }
        let app = XCUIApplication()
        let home = try folder("Home")
        app.launchArguments = ["-testLibrary", home.appending(path: "Library").path(percentEncoded: false), "-testCamera", camera.path(percentEncoded: false)]
        app.launch()
        let any = app.descendants(matching: .any)

        XCTAssertTrue(app.buttons["camera-import"].waitForExistence(timeout: 90), "told in the library")
        keep("camera-notice", both: true)
        app.buttons["import"].tap()
        XCTAssertTrue(any["camera-source"].firstMatch.waitForExistence(timeout: 30))
        keep("import-sources", both: true)
        any["camera-source"].firstMatch.tap()
        XCTAssertTrue(app.buttons["import-start"].waitForExistence(timeout: 30))
        keep("camera-listing")
        XCTAssertTrue(app.buttons["Import 30"].waitForExistence(timeout: 60))
        keep("camera-chooser", both: true)
        app.buttons["import-choose-all"].firstMatch.tap()
        app.buttons["IMG_1001.jpeg"].firstMatch.tap()
        importAll(app, 1)
        app.alerts.buttons["OK"].tap()

        app.buttons["import"].tap()
        XCTAssertTrue(any["camera-source"].firstMatch.waitForExistence(timeout: 30))
        any["camera-source"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Import 29"].waitForExistence(timeout: 60), "one is known by now")
        app.buttons["import-follow"].tap()
        app.buttons["Start"].tap()
        XCTAssertTrue(any["following"].firstMatch.waitForExistence(timeout: 30))
        keep("camera-following", both: true)
        any["following"].firstMatch.buttons["Stop"].tap()
        XCTAssertTrue(app.alerts["Import"].waitForExistence(timeout: 30))
    }

    @MainActor
    func testAnExportHasTheSizeProfileAndMetadataAskedFor() throws {
        let card = try folder("Card"), out = try folder("Out")
        try TestMedia.photo(1, in: card)
        let settings = Data(#"{"values":{"format":"jpeg","longEdge":300,"colorSpace":"displayP3","rights":{"creator":"A. Person"},"watermark":{"text":"Mine","size":0.1}}}"#.utf8)
        let hex = "<" + settings.map { String(format: "%02x", $0) }.joined() + ">"
        let app = try start(card: card, ["-exportTo", out.path(percentEncoded: false), "-exportDestination", "folder", "-exportSettings", hex])
        let any = app.descendants(matching: .any)
        importAll(app, 1)
        app.alerts.buttons["OK"].tap()
        let cell = any.matching(identifier: "photo-cell").firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 60))
        cell.tap()
        XCTAssertTrue(any["loupe"].waitForExistence(timeout: 60))
        any.matching(identifier: "export-menu").firstMatch.tap()
        XCTAssertTrue(app.buttons["export-open"].waitForExistence(timeout: 10))
        keep("export-menu")
        app.buttons["export-open"].tap()
        let handle = any["watermark-handle"]
        XCTAssertTrue(handle.waitForExistence(timeout: 60))
        keep("export-watermark")
        let before = handle.frame
        handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: -20, dy: -80)))
        let moved = NSPredicate { _, _ in handle.exists && handle.frame.midY < before.midY - 40 }
        wait(for: [XCTNSPredicateExpectation(predicate: moved, object: nil)], timeout: 60)
        keep("export-watermark-moved")
        app.buttons["export-start"].tap()
        XCTAssertTrue(app.alerts["Export"].waitForExistence(timeout: 60))
        app.alerts.buttons["OK"].tap()

        let files = try FileManager.default.contentsOfDirectory(at: out, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(try XCTUnwrap(files.first) as CFURL, nil))
        let facts = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(facts[kCGImagePropertyPixelWidth] as? Int, 300)
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(source, 0, nil)?.colorSpace?.isWideGamutRGB, true)
        XCTAssertEqual((facts[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFArtist] as? String, "A. Person")
        XCTAssertEqual((facts[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String, "2026:05:11 10:01:00")

        any.matching(identifier: "export-menu").firstMatch.tap()
        XCTAssertTrue(app.buttons["export-again"].waitForExistence(timeout: 10))
        app.buttons["export-again"].tap()
        XCTAssertTrue(app.alerts["Export"].waitForExistence(timeout: 60))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path(percentEncoded: false)).count, 2)
        app.alerts.buttons["OK"].tap()

        any.matching(identifier: "export-menu").firstMatch.tap()
        XCTAssertTrue(app.buttons["external-open"].waitForExistence(timeout: 10))
        app.buttons["external-open"].tap()
        XCTAssertTrue(app.buttons["external-send"].waitForExistence(timeout: 30))
        keep("external")
        app.buttons["external-send"].tap()
        XCTAssertTrue(any["ActivityListView"].waitForExistence(timeout: 60))
        keep("external-share")
    }

    @MainActor
    func testAVideoIsPlayedAndCut() async throws {
        let card = try folder("Card")
        _ = try await TestMedia.video(.hevc, seconds: 4, in: card)
        let app = try start(card: card)
        let any = app.descendants(matching: .any)
        importAll(app, 1)
        app.alerts.buttons["OK"].tap()
        let cell = any.matching(identifier: "photo-cell").firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 60))
        cell.tap()
        let first = any["Start of the clip"]
        XCTAssertTrue(first.waitForExistence(timeout: 60))
        keep("video", both: true)
        let grab = first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grab.press(forDuration: 0.1, thenDragTo: grab.withOffset(CGVector(dx: 200, dy: 0)))
        let clip = any.matching(identifier: "video-clip").firstMatch
        XCTAssertTrue(clip.isEnabled, "the strip was shortened")
        keep("video-trimmed")
        clip.tap()
        XCTAssertTrue(app.buttons["Save to Library"].waitForExistence(timeout: 10))
        app.buttons["Save to Library"].tap()
        XCTAssertTrue(app.alerts["Saved to the library."].waitForExistence(timeout: 60))
        app.alerts.buttons["OK"].tap()
        app.goBack()
        XCTAssertTrue(any.matching(identifier: "photo-cell").element(boundBy: 1).waitForExistence(timeout: 60), "the clip is beside its video")
        keep("video-library")
    }

    @MainActor
    func testAFileDroppedOnTheLibraryIsOffered() throws {
        let card = try folder("Card"), other = try folder("Other")
        try TestMedia.photo(1, in: card)
        let file = try TestMedia.photo(2, in: other)
        let app = try start(card: card, ["-dragFile", file.path(percentEncoded: false)])
        let any = app.descendants(matching: .any)
        importAll(app, 1)
        app.alerts.buttons["OK"].tap()
        let cell = any.matching(identifier: "photo-cell").firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 60))
        any["test-file"].firstMatch.press(forDuration: 1.5, thenDragTo: cell, withVelocity: .slow, thenHoldForDuration: 1)
        XCTAssertTrue(app.buttons["Import 1"].waitForExistence(timeout: 60), "the dropped photo is offered")
        keep("drop")
        app.buttons["import-start"].tap()
        XCTAssertTrue(app.alerts["Import"].waitForExistence(timeout: 60))
    }
}
