import XCTest

/// Pages and panels are where they were left, and what is chosen is what a command takes.
@MainActor
final class WayBackTests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-photoServers", "none", "-hiddenPeople", "()"]
        app.launch()
        XCTAssertTrue(app.cells["photo-cell"].firstMatch.waitForExistence(timeout: 60) || cell(app).waitForExistence(timeout: 30))
        return app
    }

    private func cell(_ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)["photo-cell"].firstMatch }

    private func go(_ row: String, _ title: String, _ app: XCUIApplication) {
        let place = app.row(row, title)
        if !place.exists { app.buttons["Show Sidebar"].firstMatch.tap() }
        XCTAssertTrue(place.waitForExistence(timeout: 30))
        place.tap()
    }

    func testTheGridAndThePanelsAreWhereTheyWereLeft() {
        let app = launch()
        let grid = app.collectionViews["photo-grid"]
        XCTAssertTrue(grid.waitForExistence(timeout: 30))
        // (the sidebar makes the grid narrower, so it is open before and after)
        if !app.row("place-people", "People").exists { app.buttons["Show Sidebar"].firstMatch.tap() }
        for _ in 0..<2 { grid.swipeUp() }
        sleep(2)
        let cells = grid.cells.allElementsBoundByIndex.filter { grid.frame.insetBy(dx: 0, dy: 250).contains($0.frame) }
        let seen = cells[cells.count / 2], label = seen.label, y = seen.frame.midY
        keep("grid-left")

        go("place-people", "People", app)
        XCTAssertTrue(app.buttons["person"].firstMatch.waitForExistence(timeout: 30))
        let all = app.staticTexts["All Photos"].firstMatch
        if !all.exists { app.buttons["Show Sidebar"].firstMatch.tap() }
        all.tap()
        let same = grid.cells.matching(NSPredicate(format: "label == %@", label)).firstMatch
        XCTAssertTrue(same.waitForExistence(timeout: 30), "the photo is in view again")
        sleep(1)
        keep("grid-back")
        XCTAssertEqual(same.frame.midY, y, accuracy: 30)

        same.tap()
        let panel = app.scrollViews["adjust-panel"].firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 60))
        panel.swipeUp()
        sleep(2)
        // (some names are there twice, as Highlights of the light and of the curve)
        let sliders = panel.sliders.allElementsBoundByIndex.map { (label: $0.label, frame: $0.frame) }
        let slider = sliders.first { one in panel.frame.insetBy(dx: 0, dy: 60).contains(one.frame) && sliders.count { $0.label == one.label } == 1 }!
        let name = slider.label, at = slider.frame.midY
        app.buttons["tool-presets"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["looks-search"].firstMatch.waitForExistence(timeout: 30))
        app.buttons["tool-adjust"].tap()
        let again = panel.sliders.matching(NSPredicate(format: "label == %@", name)).firstMatch
        XCTAssertTrue(again.waitForExistence(timeout: 30))
        sleep(1)
        XCTAssertEqual(again.frame.midY, at, accuracy: 30)
        keep("panel-back")
    }

    func testASecondTapTakesAPresetOff() {
        let app = launch()
        cell(app).tap()
        let tool = app.buttons["tool-presets"]
        XCTAssertTrue(tool.waitForExistence(timeout: 60))
        tool.tap()
        let look = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'look-lc.'")).element(boundBy: 1)
        XCTAssertTrue(look.waitForExistence(timeout: 30))
        func waits(selected: Bool) {
            let turned = expectation(for: NSPredicate(format: "selected == %@", NSNumber(value: selected)), evaluatedWith: look)
            XCTAssertEqual(XCTWaiter.wait(for: [turned], timeout: 20), .completed, "selected: \(selected)")
        }
        look.tap()
        waits(selected: true)
        keep("preset-on")
        // (also after the panel was closed)
        app.buttons["tool-adjust"].tap()
        tool.tap()
        waits(selected: true)
        look.tap()
        waits(selected: false)
        keep("preset-off")
    }

    func testEveryChosenPhotoIsDeleted() {
        let app = launch()
        let grid = app.collectionViews["photo-grid"]
        let count = { () -> Int in
            let bar = app.navigationBars.staticTexts.matching(NSPredicate(format: "label MATCHES '[0-9]+ photos'")).firstMatch
            return Int(bar.label.prefix { $0.isNumber }) ?? 0
        }
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label MATCHES '[0-9]+ photos'")).firstMatch.waitForExistence(timeout: 30))
        let before = count()
        app.buttons["Select"].firstMatch.tap()
        let cells = (0..<5).map { grid.cells.element(boundBy: $0) }
        let labels = cells.map(\.label)
        for cell in cells { cell.tap() }
        app.buttons["delete-selected"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["notice"].firstMatch.waitForExistence(timeout: 10))
        keep("deleted")
        XCTAssertTrue(app.staticTexts["0 Selected"].firstMatch.waitForExistence(timeout: 20), "the next photo is not chosen instead")
        for label in labels { XCTAssertFalse(grid.cells[label].exists, label) }
        app.buttons["Done"].firstMatch.tap()
        XCTAssertLessThanOrEqual(count(), before - 5)
    }
}
