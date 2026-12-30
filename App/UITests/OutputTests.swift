import XCTest

/// Export, print, slideshow and the import menu on the demo library.
final class OutputTests: XCTestCase {
    /// The first demo photo in the editor, with `item` of the export menu chosen.
    @MainActor
    private func start(_ item: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()
        let any = app.descendants(matching: .any)
        let cell = any.matching(identifier: "photo-cell").firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 60))
        cell.tap()
        XCTAssertTrue(any["loupe"].waitForExistence(timeout: 60))
        any.matching(identifier: "export-menu").firstMatch.tap()
        XCTAssertTrue(app.buttons[item].waitForExistence(timeout: 10))
        app.buttons[item].tap()
        return app
    }

    @MainActor
    func testAnExportReachesTheShareSheet() {
        let app = start("export-open")
        let any = app.descendants(matching: .any)
        XCTAssertTrue(any["export-preview"].waitForExistence(timeout: 60), "the exported photo is shown")
        keep("export", both: true)
        app.reveal(any["export-size"].firstMatch)
        XCTAssertTrue(any["export-size"].firstMatch.waitForExistence(timeout: 30))
        app.reveal(app.segmentedControls.buttons["Share"], down: true)
        app.segmentedControls.buttons["Share"].tap()
        app.buttons["export-start"].tap()
        XCTAssertTrue(any["ActivityListView"].waitForExistence(timeout: 60), "the finished file reaches the share sheet")
        keep("export-shared")
    }

    @MainActor
    func testPagesArePlacedAndPrinted() {
        let app = start("print-open")
        let any = app.descendants(matching: .any)
        func layout(_ name: String) {
            app.reveal(any["print-layout"].firstMatch, down: true)
            any["print-layout"].firstMatch.tap()
            XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 10))
            app.buttons[name].tap()
        }
        // (the sheet opens with the layout used last)
        layout("One per Page")
        XCTAssertTrue(any["print-preview"].waitForExistence(timeout: 60))
        keep("print", both: true)
        layout("Free Placement")
        for _ in 0..<2 {
            app.reveal(any["print-add-size"].firstMatch)
            // (a small one: with inches, two of the third size need two pages)
            let size = app.buttons.matching(NSPredicate(format: "label CONTAINS '×' AND NOT label CONTAINS 'Paper'")).element(boundBy: 3)
            // (a tap while the last menu closes only closes it)
            for _ in 0..<3 where !size.exists {
                any["print-add-size"].firstMatch.tap()
                _ = size.waitForExistence(timeout: 5)
            }
            XCTAssertTrue(size.exists)
            size.tap()
        }
        let frame = any.matching(identifier: "print-frame").element(boundBy: 1)
        XCTAssertTrue(frame.waitForExistence(timeout: 60))
        app.reveal(frame, down: true)
        let from = frame.frame
        frame.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo: any["print-preview"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.8)))
        let moved = NSPredicate { _, _ in frame.exists && frame.frame.midY > from.midY + 20 }
        wait(for: [XCTNSPredicateExpectation(predicate: moved, object: nil)], timeout: 60)
        keep("print-free", both: true)
        layout("Contact Sheet")
        app.reveal(app.steppers.firstMatch)
        XCTAssertTrue(app.steppers.firstMatch.exists)
        keep("print-contact-sheet", both: true)
        app.buttons["print-templates"].tap()
        app.buttons["print-template-save"].tap()
        app.alerts.textFields.firstMatch.typeText("Sheet")
        app.alerts.buttons["Save"].tap()
        app.buttons["print-templates"].tap()
        app.buttons["print-templates-organize"].tap()
        XCTAssertTrue(app.staticTexts["Sheet"].waitForExistence(timeout: 20))
        app.buttons["print-folder-add"].tap()
        app.alerts.textFields.firstMatch.typeText("Studio")
        app.alerts.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Studio"].waitForExistence(timeout: 20))
        app.buttons["print-template-move-Sheet"].tap()
        app.buttons["Studio"].firstMatch.tap()
        let isInFolder = NSPredicate { _, _ in app.staticTexts["Sheet"].frame.minY > app.staticTexts["Studio"].frame.minY }
        wait(for: [XCTNSPredicateExpectation(predicate: isInFolder, object: nil)], timeout: 20)
        keep("print-templates", both: true)
        app.buttons["print-templates-done"].tap()
        app.buttons["print-start"].tap()
        XCTAssertTrue(app.navigationBars["Options"].waitForExistence(timeout: 60) || app.staticTexts["Printer"].waitForExistence(timeout: 30), "the system's print panel")
        keep("print-system")
        app.navigationBars["Options"].buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["print-start"].waitForExistence(timeout: 30))
        app.buttons["Cancel"].tap()
    }

    @MainActor
    func testASlideshowIsStyled() {
        let app = start("slideshow-open")
        let any = app.descendants(matching: .any)
        XCTAssertTrue(any["slide"].waitForExistence(timeout: 60))
        keep("slideshow", both: true)
        app.buttons["slideshow-settings"].tap()
        XCTAssertTrue(app.navigationBars["Slideshow"].waitForExistence(timeout: 30))
        keep("slideshow-settings", both: true)
        for (page, title) in [
            ("slideshow-templates", "Templates"), ("slideshow-layout", "Layout and Background"), ("slideshow-overlays", "Text and Ratings"),
            ("slideshow-titles", "Intro and Ending"),
        ] {
            app.reveal(any[page].firstMatch)
            any[page].firstMatch.tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 30))
            keep(page)
            if page == "slideshow-overlays" {
                app.reveal(any["slide-add-text"].firstMatch)
                any["slide-add-text"].firstMatch.tap()
                app.reveal(app.buttons["Remove This Text"].firstMatch)
                keep("slideshow-text")
            }
            if page == "slideshow-titles" {
                any["title-enabled"].switches.firstMatch.tap()
                XCTAssertTrue(any["slide"].waitForExistence(timeout: 30))
                keep("slideshow-intro")
            }
            app.navigationBars[title].buttons.firstMatch.tap()
        }
        app.navigationBars["Slideshow"].buttons["Done"].tap()
        XCTAssertTrue(any["slide"].waitForExistence(timeout: 30))
        keep("slideshow-styled")
        app.buttons["slideshow-close"].tap()
        XCTAssertTrue(any["loupe"].waitForExistence(timeout: 30))
    }
}
