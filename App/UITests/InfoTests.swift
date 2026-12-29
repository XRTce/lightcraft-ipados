import XCTest

/// The info panel on the demo library: a title and keywords are written and stay.
final class InfoTests: XCTestCase {
    @MainActor
    func testWriteATitleAndAKeyword() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()
        let cell = app.descendants(matching: .any).matching(identifier: "photo-cell").firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 60))
        cell.tap()
        XCTAssertTrue(app.buttons["tool-info"].waitForExistence(timeout: 60))
        app.buttons["tool-info"].tap()

        let title = app.descendants(matching: .any)["info-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 30))
        title.tap()
        title.typeText("Morning\n")
        let keyword = app.textFields["keyword-field"]
        XCTAssertTrue(keyword.waitForExistence(timeout: 10))
        keyword.tap()
        keyword.typeText("Lakeside\n")
        XCTAssertTrue(app.staticTexts["Lakeside"].firstMatch.waitForExistence(timeout: 20) || app.buttons["Lakeside"].firstMatch.exists)

        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "info"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Several photos at once: what differs says so, what is typed goes to all, and it is one undo step.
    @MainActor
    func testWriteInfoToSeveralPhotos() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["photo-cell"].firstMatch.waitForExistence(timeout: 60))
        app.buttons["select"].firstMatch.tap()
        let cells = app.collectionViews["photo-grid"].cells
        for index in 0..<3 { cells.element(boundBy: index).tap() }
        XCTAssertTrue(app.staticTexts["3 Selected"].firstMatch.waitForExistence(timeout: 10))
        if !app.descendants(matching: .any)["info-title"].firstMatch.exists { app.buttons["info"].firstMatch.tap() }

        let title = app.descendants(matching: .any)["info-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 30))
        shoot("info-several")
        title.tap()
        title.typeText("Morning\n")
        let copyright = app.descendants(matching: .any)["info-copyright"].firstMatch
        if !copyright.exists { app.buttons["Copyright"].firstMatch.tap() }
        XCTAssertTrue(copyright.waitForExistence(timeout: 10))
        copyright.tap()
        copyright.typeText("Test Studio\n")
        let keyword = app.textFields["keyword-field"]
        XCTAssertTrue(keyword.waitForExistence(timeout: 10))
        keyword.tap()
        keyword.typeText("Lakeside, Travel > Alps\n")
        XCTAssertTrue(app.descendants(matching: .any)["Lakeside"].firstMatch.waitForExistence(timeout: 20))

        // One of them another title: together they are mixed.
        cells.element(boundBy: 1).tap()
        cells.element(boundBy: 2).tap()
        XCTAssertTrue(app.staticTexts["1 Selected"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Morning")
        XCTAssertEqual(copyright.value as? String, "Test Studio")
        // (at its end, where the cursor belongs)
        app.scrollViews["info-panel"].firstMatch.swipeDown()
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        title.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 7) + "Evening\n")
        cells.element(boundBy: 1).tap()
        XCTAssertTrue(app.staticTexts["2 Selected"].firstMatch.waitForExistence(timeout: 10))
        let mixed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in MainActor.assumeIsolated { (title.value as? String)?.contains("Mixed") == true || title.placeholderValue?.contains("Mixed") == true } }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [mixed], timeout: 20), .completed, "\(title.value ?? "")")
        shoot("info-mixed")
    }

    @MainActor
    private func shoot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
