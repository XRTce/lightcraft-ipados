import XCTest

/// The app in German: the texts of the app, of the engine and with numbers in them. The pictures show whether all fit.
final class GermanTests: XCTestCase {
    @MainActor
    func testTheLibrary() {
        let app = launch()
        XCTAssertTrue(app.staticTexts["Alle Fotos"].firstMatch.exists, "the engine's name for the source")
        XCTAssertTrue(app.staticTexts["24 Fotos"].firstMatch.exists)
        app.buttons["select"].tap()
        app.descendants(matching: .any)["photo-cell"].firstMatch.tap()
        keep("de-select", app)
        app.buttons["actions"].firstMatch.tap()
        keep("de-actions", app)
        app.terminate()

        app.launch()
        app.buttons["filter"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["filter-star-3"].firstMatch.waitForExistence(timeout: 20))
        keep("de-filter", app)
        app.terminate()

        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["photo-cell"].firstMatch.waitForExistence(timeout: 60))
        app.buttons["cull"].firstMatch.tap()
        XCTAssertTrue(app.buttons["cull-done"].waitForExistence(timeout: 20))
        keep("de-cull", app)
    }

    @MainActor
    func testSettings() {
        // (a picture and all texts of every page: on GitHub's Macs this takes many times as long as on a desk)
        executionTimeAllowance = 900
        let app = launch()
        app.openSidebarByKey()
        app.buttons["settings"].firstMatch.tap()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'settings-' AND NOT identifier IN {'settings-done', 'settings-pencil', 'settings-models', 'settings-swipe-up', 'settings-swipe-down'}"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 20))
        for name in rows.allElementsBoundByIndex.map(\.identifier) where name != "settings-licences" {
            let row = app.buttons[name].firstMatch
            app.reveal(row)
            row.tap()
            keep("de-\(name)", app)
            app.goBack()
        }
    }

    @MainActor
    func testTheEditor() {
        let app = launch()
        app.descendants(matching: .any)["photo-cell"].firstMatch.tap()
        let exposure = app.sliders["Belichtung"].firstMatch
        XCTAssertTrue(exposure.waitForExistence(timeout: 60), "the engine's name for the slider")
        exposure.dragThumb(by: 0.2)
        for tool in ["presets", "crop", "remove", "mask", "history", "info"] {
            app.buttons["tool-\(tool)"].firstMatch.tap()
            if tool == "history" { XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Importieren'")).firstMatch.waitForExistence(timeout: 20), "the engine's name for the step") }
            keep("de-\(tool)", app)
            if tool == "crop" { app.buttons["crop-cancel"].firstMatch.tap() }
            if tool == "mask" {
                app.buttons["mask-add"].firstMatch.tap()
                keep("de-mask-add", app)
                app.buttons["mask-add-radial"].firstMatch.tap()
                let loupe = app.descendants(matching: .any)["loupe"]
                loupe.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
                    .press(forDuration: 0.1, thenDragTo: loupe.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.6)))
                XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Maske 1'")).firstMatch.waitForExistence(timeout: 20))
                keep("de-mask-radial", app)
            }
        }
        for (menu, item) in [("export-menu", "print-open"), ("export-menu", "export-open")] {
            app.buttons[menu].firstMatch.tap()
            app.buttons[item].firstMatch.tap()
            XCTAssertTrue(app.buttons[item == "print-open" ? "print-start" : "export-start"].firstMatch.waitForExistence(timeout: 30))
            keep("de-\(item)", app)
            app.buttons["Abbrechen"].firstMatch.tap()
        }
    }

    @MainActor
    private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-cull.hint", "NO", "-AppleLanguages", "(de)", "-AppleLocale", "de_DE"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["photo-cell"].firstMatch.waitForExistence(timeout: 60))
        return app
    }

    /// The picture, and the texts for looking for English ones.
    @MainActor
    private func keep(_ name: String, _ app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()), texts = XCTAttachment(string: app.debugDescription)
        (shot.name, texts.name) = (name, "\(name)-texts")
        for one in [shot, texts] { one.lifetime = .keepAlways; add(one) }
    }
}
