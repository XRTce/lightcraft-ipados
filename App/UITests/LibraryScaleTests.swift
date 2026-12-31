import XCTest

/// The grid with 20 000 photos: the demo library many times over.
final class LibraryScaleTests: XCTestCase {
    @MainActor
    func testScroll20000Photos() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-photos", "20000", "-grid.style", "justified", "-grid.size", "200"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["photo-cell"].firstMatch.waitForExistence(timeout: 120))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label LIKE '20?000 photos'")).firstMatch.waitForExistence(timeout: 120))
        let grid = app.collectionViews["photo-grid"]
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        options.invocationOptions = [.manuallyStop]
        measure(metrics: [XCTOSSignpostMetric.scrollingAndDecelerationMetric, XCTCPUMetric(application: app), XCTMemoryMetric(application: app)], options: options) {
            grid.swipeUp(velocity: .fast)
            stopMeasuring()
            grid.swipeDown(velocity: .fast)
        }
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(app.descendants(matching: .any)["photo-cell"].firstMatch.waitForExistence(timeout: 30))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "grid-20000"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Down over thousands of photos with one finger, and up again from there.
    @MainActor
    func testSweepOverThousandsOfPhotos() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-photos", "20000", "-grid.style", "square", "-grid.size", "80"]
        app.launch()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label LIKE '20?000 photos'")).firstMatch.waitForExistence(timeout: 120))
        let grid = app.collectionViews["photo-grid"]
        func sweep(from: Double, to: Double) -> Int {
            grid.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: from)).press(
                forDuration: 0.6, thenDragTo: grid.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: to)), withVelocity: .default, thenHoldForDuration: 15)
            let title = app.staticTexts.matching(NSPredicate(format: "label MATCHES '[0-9.,]+ Selected'")).firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 20))
            return Int(title.label.filter(\.isNumber)) ?? 0
        }
        XCTAssertGreaterThan(sweep(from: 0.4, to: 0.98), 400)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "sweep-thousands"
        shot.lifetime = .keepAlways
        add(shot)
        app.buttons["select"].firstMatch.tap()
        // (within 80 points of the bar, upright and on its side)
        XCTAssertGreaterThan(sweep(from: 0.7, to: 0.09), 400, "upwards")
    }

    /// From the key press until the next photo is on screen.
    @MainActor
    func testNextPhotoWhileCulling() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-cull.hint", "NO"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["photo-cell"].firstMatch.waitForExistence(timeout: 60))
        app.buttons["cull"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["cull-photo"].firstMatch.waitForExistence(timeout: 30))
        // (slower than the engine's answers, and faster)
        for place in 2...7 {
            app.typeKey(.rightArrow, modifierFlags: [])
            XCTAssertTrue(app.navigationBars["\(place) of 24"].waitForExistence(timeout: 10), "every key press goes one photo on: \(place)")
        }
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        let next = XCTOSSignpostMetric(subsystem: "io.github.xrtce.LightCraftPad", category: "culling", name: "NextPhoto")
        measure(metrics: [next], options: options) { app.typeKey(.rightArrow, modifierFlags: []) }
        // (a first run comes before the five that are measured)
        XCTAssertTrue(app.navigationBars["13 of 24"].waitForExistence(timeout: 10), "every key press goes one photo on")
    }
}
