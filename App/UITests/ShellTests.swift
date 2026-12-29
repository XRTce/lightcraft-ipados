import XCTest

/// Menu bar keys, settings and windows.
final class ShellTests: XCTestCase {
    /// Rate, flag and edit without touching the screen.
    @MainActor
    func testCullAndEditByKeyboard() {
        let app = launch()
        let toast = app.descendants(matching: .any).matching(identifier: "toast").firstMatch
        app.typeKey("3", modifierFlags: [])
        XCTAssertTrue(toast.waitForExistence(timeout: 20), "a rating key says what it did")
        keep("keys-grid")
        app.typeKey("e", modifierFlags: [])
        let exposure = app.sliders["Exposure"]
        XCTAssertTrue(exposure.waitForExistence(timeout: 60), "E opens the photo")
        let before = exposure.value as? String
        // The first slider is the profile's amount.
        app.typeKey(".", modifierFlags: [])
        app.typeKey(".", modifierFlags: [])
        // (- is a key of its own on every layout)
        for _ in 0..<3 { app.typeKey("-", modifierFlags: []) }
        expect(exposure, toLeave: before)
        keep("keys-editor")
        app.typeKey("z", modifierFlags: .command)
        // Shift goes on to the next photo, and the editor goes along.
        app.typeKey("u", modifierFlags: .shift)
        XCTAssertTrue(exposure.waitForExistence(timeout: 30), "the next photo has its sliders")
        app.typeKey("c", modifierFlags: [])
        XCTAssertTrue(app.descendants(matching: .any)["crop-stage"].waitForExistence(timeout: 30), "C crops")
        app.typeKey("e", modifierFlags: [])
        XCTAssertTrue(exposure.waitForExistence(timeout: 30))
        app.typeKey("p", modifierFlags: [.option, .shift])
        let profiles = app.buttons["Profiles"]
        XCTAssertTrue(profiles.waitForExistence(timeout: 30) && profiles.isSelected, "Alt+Shift+P opens the profiles")
        app.typeKey("p", modifierFlags: [.option, .shift])
        XCTAssertTrue(exposure.waitForExistence(timeout: 30), "and goes back to the sliders")
        app.typeKey("g", modifierFlags: [])
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "photo-cell").firstMatch.waitForExistence(timeout: 30), "G goes back")
    }

    /// Letters in a text field are text, not commands.
    @MainActor
    func testTypingIsNotACommand() {
        let app = launch()
        // (as the very first key after a launch, iPadOS keeps Cmd+F to itself)
        app.typeKey("l", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.buttons["settings"].waitForExistence(timeout: 20))
        app.typeKey("l", modifierFlags: [.command, .shift])
        app.typeKey("f", modifierFlags: .command)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        app.typeText("xe3")
        XCTAssertEqual(field.value as? String, "xe3")
        XCTAssertFalse(app.sliders["Exposure"].exists)
    }

    @MainActor
    func testSettings() {
        let app = launch()
        app.typeKey("l", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.buttons["settings"].waitForExistence(timeout: 20), "the sidebar opens by keyboard")
        app.buttons["settings"].tap()
        XCTAssertTrue(app.buttons["settings-done"].waitForExistence(timeout: 20))
        keep("settings")
        app.buttons["settings-preferences"].tap()
        let creator = app.textFields["preferences-creator"]
        XCTAssertTrue(creator.waitForExistence(timeout: 20))
        keep("settings-preferences")
        creator.tap()
        creator.typeText("Ada")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["settings-preferences"].tap()
        XCTAssertTrue(creator.waitForExistence(timeout: 20))
        XCTAssertEqual(creator.value as? String, "Ada", "kept by the library")
    }

    /// Edited in one window, changed in the other; closing one keeps everything.
    @MainActor
    func testTwoWindowsStayInSync() {
        let app = launch()
        let cell = app.descendants(matching: .any).matching(identifier: "photo-cell").firstMatch
        cell.press(forDuration: 1.2)
        let open = app.buttons["Open in New Window"]
        XCTAssertTrue(open.waitForExistence(timeout: 20))
        open.tap()
        let exposure = app.sliders["Exposure"]
        XCTAssertTrue(exposure.waitForExistence(timeout: 60), "the photo opens in a window of its own")
        exposure.dragThumb(by: 0.2)
        let edited = exposure.value as? String
        keep("window-photo")
        // Back in the first window the same photo has the same edit.
        app.typeKey("g", modifierFlags: [])
        XCTAssertTrue(cell.waitForExistence(timeout: 60))
        XCTAssertTrue(exposure.waitForNonExistence(timeout: 30), "the photo's window is closed")
        keep("window-grid")
        cell.tap()
        XCTAssertTrue(exposure.waitForExistence(timeout: 60))
        XCTAssertEqual(exposure.value as? String, edited, "closing a window loses nothing")
    }

    /// An empty library leads to the first photo.
    @MainActor
    func testFirstLaunch() {
        let app = XCUIApplication()
        app.launchArguments = ["-empty"]
        app.launch()
        let photos = app.buttons["welcome-photos"]
        XCTAssertTrue(photos.waitForExistence(timeout: 60))
        keep("welcome")
        photos.tap()
        let picture = app.scrollViews.images.firstMatch
        XCTAssertTrue(picture.waitForExistence(timeout: 60), "the system's picker")
        keep("welcome-picker")
    }

    // MARK: Helpers

    @MainActor
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()
        // (not left over from a test before)
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "photo-cell").firstMatch.waitForExistence(timeout: 60))
        return app
    }

    @MainActor
    private func expect(_ element: XCUIElement, toLeave value: String?) {
        let changed = expectation(for: NSPredicate { _, _ in MainActor.assumeIsolated { element.value as? String != value } }, evaluatedWith: nil)
        wait(for: [changed], timeout: 30)
    }

    @MainActor
    private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
