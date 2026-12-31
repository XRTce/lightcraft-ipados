import XCTest

/// The app on an iPhone. Its interface is another one there, so these need an iPhone simulator, and the other UI tests an iPad:
/// `SIMULATOR="iPhone 18 Pro" scripts/test-some.sh LightCraftPadUITests/PhoneTests`
final class PhoneTests: XCTestCase {
    private var server: StandInImmich?

    @MainActor
    override func setUp() async throws {
        continueAfterFailure = false
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "the iPad has its own interface")
    }
    override func tearDown() { server?.stop() }

    @MainActor private func any(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    @MainActor
    private func launch(_ arguments: [String] = ["-demo"]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
    }
    @MainActor
    private func openPhoto(_ app: XCUIApplication) {
        let cell = any(app, "photo-cell")
        XCTAssertTrue(cell.waitForExistence(timeout: 90))
        // (on a slow Mac the first tap after the start can be lost)
        let light = app.buttons["phone-light"].firstMatch
        for _ in 0..<3 where !light.exists {
            cell.tap()
            _ = light.waitForExistence(timeout: 30)
        }
        XCTAssertTrue(light.exists)
    }
    @MainActor
    private func tool(_ app: XCUIApplication, _ id: String) {
        let button = app.buttons["phone-\(id)"].firstMatch, window = app.windows.firstMatch
        // (asking for `isHittable` fails for one that is scrolled out)
        for _ in 0..<4 where !window.frame.insetBy(dx: 20, dy: 0).contains(CGPoint(x: button.frame.midX, y: button.frame.midY)) {
            let y = button.frame.midY / window.frame.height, isRight = button.frame.midX > window.frame.midX
            window.coordinate(withNormalizedOffset: CGVector(dx: isRight ? 0.8 : 0.2, dy: y)).press(
                forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: isRight ? 0.3 : 0.7, dy: y)), withVelocity: .default, thenHoldForDuration: 0.2)
        }
        button.tap()
        // (its panel comes in)
        sleep(1)
    }
    @MainActor
    private func openSettings(_ app: XCUIApplication, _ page: String? = nil) {
        app.tabBars.buttons.element(boundBy: 1).tap()
        XCTAssertTrue(app.buttons["settings"].firstMatch.waitForExistence(timeout: 20))
        app.buttons["settings"].firstMatch.tap()
        if let page { app.buttons[page].firstMatch.tap() }
    }

    @MainActor
    func testEditAPhoto() {
        let app = launch()
        openPhoto(app)
        keep("phone-editor", both: true)
        let undo = app.buttons["phone-undo"].firstMatch
        XCTAssertFalse(undo.isEnabled)
        tool(app, "light")
        let exposure = app.sliders["Exposure"].firstMatch
        XCTAssertTrue(exposure.waitForExistence(timeout: 20))
        let before = exposure.value as? String
        exposure.dragThumb(by: 0.2)
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        keep("phone-light", both: true)
        undo.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "value == %@", before ?? ""), evaluatedWith: exposure)], timeout: 10), .completed)
        app.buttons["phone-auto"].firstMatch.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "value != %@", before ?? ""), evaluatedWith: exposure)], timeout: 20), .completed)
        app.buttons["phone-close"].firstMatch.tap()
        XCTAssertTrue(exposure.waitForNonExistence(timeout: 10))

        for id in ["presets", "crop", "color", "effects", "detail", "versions", "info"] {
            tool(app, id)
            sleep(2)
            keep("phone-tool-\(id)", both: id == "crop" || id == "info")
        }
        // back to the photos, and the same photo opens again
        app.goBack()
        XCTAssertTrue(any(app, "photo-cell").waitForExistence(timeout: 20))
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor
    func testCropAndTurn() {
        let app = launch()
        openPhoto(app)
        tool(app, "crop")
        app.buttons["1 × 1"].firstMatch.tap()
        keep("phone-crop-square")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["1 × 1"].firstMatch.waitForNonExistence(timeout: 10), "the tool closes")
        XCTAssertTrue(app.buttons["phone-undo"].firstMatch.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        keep("phone-cropped")
    }

    @MainActor
    func testGoThroughTheLibrary() {
        let app = launch()
        XCTAssertTrue(any(app, "photo-cell").waitForExistence(timeout: 90))
        keep("phone-library", both: true)
        app.tabBars.buttons.element(boundBy: 1).tap()
        XCTAssertTrue(app.staticTexts["Night Sky"].firstMatch.waitForExistence(timeout: 20))
        keep("phone-albums")
        app.staticTexts["Night Sky"].firstMatch.tap()
        // an album is shown with the photos
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: NSPredicate(format: "count == 2"), evaluatedWith: app.descendants(matching: .any).matching(identifier: "photo-cell"))], timeout: 20), .completed)
        XCTAssertEqual(any(app, "library-title").label, "Night Sky")
        keep("phone-album")
        for (n, name) in ["People", "Map", "HDR Brackets"].enumerated() {
            app.tabBars.buttons.element(boundBy: 1).tap()
            app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch.tap()
            sleep(2)
            keep("phone-place-\(n)")
            app.goBack()
        }
        openSettings(app)
        XCTAssertFalse(app.buttons["settings-pencil"].exists)
        for page in ["preferences", "metadata", "upkeep", "backup", "storage", "servers", "sync", "outbox", "ai", "help", "report"] {
            let row = app.buttons["settings-\(page)"].firstMatch
            app.reveal(row)
            row.tap()
            sleep(1)
            keep("phone-settings-\(page)")
            app.goBack()
        }
    }

    @MainActor
    func testImport() throws {
        let card = try TestMedia.folder("Card")
        defer { try? FileManager.default.removeItem(at: card) }
        for n in 0..<3 { try TestMedia.photo(n, in: card) }
        let app = launch(["-testLibrary", card.appending(path: "Library").path(percentEncoded: false), "-importFrom", card.path(percentEncoded: false)])
        XCTAssertTrue(app.buttons["Import 3"].waitForExistence(timeout: 90))
        keep("phone-import", both: true)
        app.buttons["import-start"].tap()
        XCTAssertTrue(app.alerts["Import"].waitForExistence(timeout: 90))
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "photo-cell").element(boundBy: 2).waitForExistence(timeout: 30))
    }

    @MainActor
    func testSyncAndExportToImmich() throws {
        let server = try StandInImmich()
        self.server = server
        let app = launch(["-demo", "-photoServers", "none", "-testServer", server.address])
        openPhoto(app)
        app.buttons["Export"].firstMatch.tap()
        app.buttons["export-open"].firstMatch.tap()
        XCTAssertTrue(app.buttons["export-start"].waitForExistence(timeout: 20))
        keep("phone-export", both: true)
        app.buttons["export-start"].tap()
        XCTAssertTrue(app.buttons["export-start"].waitForNonExistence(timeout: 60))
    }

    @MainActor
    func testTurnOnSync() throws {
        let server = try StandInImmich(), card = try TestMedia.folder("Sync")
        self.server = server
        defer { try? FileManager.default.removeItem(at: card) }
        let photos = card.appending(path: "Card")
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        for n in 0..<3 { try TestMedia.photo(n, in: photos) }
        let app = launch(["-testLibrary", card.appending(path: "Library").path(percentEncoded: false), "-importFrom", photos.path(percentEncoded: false), "-photoServers", "none", "-testServer", server.address])
        XCTAssertTrue(app.buttons["Import 3"].waitForExistence(timeout: 90))
        app.buttons["import-start"].tap()
        XCTAssertTrue(app.alerts["Import"].waitForExistence(timeout: 90))
        app.alerts.buttons["OK"].tap()
        app.tabBars.buttons.element(boundBy: 2).tap()
        app.buttons["remote-set-up"].firstMatch.tap()
        XCTAssertTrue(app.buttons["sync-on"].firstMatch.waitForExistence(timeout: 20))
        keep("phone-sync-off")
        app.buttons["sync-on"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Send All"].firstMatch.waitForExistence(timeout: 20))
        app.buttons["Send All"].firstMatch.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: NSPredicate { _, _ in server.read { $0.assets.values.count { $0.name.hasPrefix("IMG_") } } == 3 }, evaluatedWith: nil)], timeout: 60), .completed)
        keep("phone-sync-on")
        // the edit follows
        app.tabBars.buttons.element(boundBy: 0).tap()
        openPhoto(app)
        tool(app, "light")
        app.sliders["Exposure"].firstMatch.dragThumb(by: 0.2)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: NSPredicate { _, _ in server.read { $0.assets.values.contains { $0.metadata.keys.contains { $0.hasSuffix(".develop") } } } }, evaluatedWith: nil)], timeout: 30), .completed)
    }

    @MainActor
    func testGerman() {
        let app = launch(["-demo", "-AppleLanguages", "(de)", "-AppleLocale", "de_DE"])
        openPhoto(app)
        for id in ["light", "detail", "versions"] { tool(app, id); keep("phone-de-\(id)") }
        app.buttons["phone-more"].firstMatch.tap()
        keep("phone-de-menu")
        app.buttons["before"].firstMatch.tap()
        app.goBack()
        app.tabBars.buttons.element(boundBy: 2).tap()
        XCTAssertTrue(app.buttons["remote-set-up"].firstMatch.waitForExistence(timeout: 20))
        keep("phone-de-remote")
    }
}
