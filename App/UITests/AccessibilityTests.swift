import XCTest

/// The system's accessibility audit on every main screen, and the screens in large type and with doubled texts.
final class AccessibilityTests: XCTestCase {
    @MainActor
    func testLibrary() throws {
        let app = launch()
        try audit(app, "library")
        app.typeKey("i", modifierFlags: [])
        try audit(app, "info")
        app.typeKey("i", modifierFlags: [])
        app.typeKey("l", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.buttons["settings"].waitForExistence(timeout: 20))
        try audit(app, "sidebar")
    }

    @MainActor
    func testEditor() throws {
        let app = launch()
        app.typeKey("e", modifierFlags: [])
        XCTAssertTrue(app.sliders["Exposure"].waitForExistence(timeout: 60))
        try audit(app, "edit")
        for tool in ["presets", "crop", "remove", "mask", "history", "info"] {
            app.buttons["tool-\(tool)"].tap()
            try audit(app, tool)
        }
    }

    @MainActor
    func testGoingThroughPhotos() throws {
        let app = launch()
        app.typeKey("f", modifierFlags: [])
        XCTAssertTrue(app.buttons["cull-done"].waitForExistence(timeout: 30))
        try audit(app, "cull")
    }

    @MainActor
    func testSettingsAndHelp() throws {
        let app = launch()
        app.typeKey("l", modifierFlags: [.command, .shift])
        app.buttons["settings"].tap()
        XCTAssertTrue(app.buttons["settings-done"].waitForExistence(timeout: 20))
        try audit(app, "settings")
        for _ in 0..<4 where !app.buttons["settings-shortcuts"].isHittable { app.buttons["settings-pencil"].swipeUp() }
        app.buttons["settings-shortcuts"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["shortcuts"].waitForExistence(timeout: 20))
        try audit(app, "shortcuts")
    }

    @MainActor
    func testExport() throws {
        let app = launch()
        app.typeKey("e", modifierFlags: [.command, .shift])
        XCTAssertTrue(app.buttons["export-start"].waitForExistence(timeout: 30))
        try audit(app, "export")
    }

    /// Texts twice as long, as in a wordy language, and large type: to look at.
    @MainActor
    func testLongTextsAndLargeType() {
        for (name, extra) in [
            ("long", ["-NSDoubleLocalizedStrings", "YES"]), ("large", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]),
        ] {
            let app = launch(extra)
            keep("\(name)-library")
            app.typeKey("e", modifierFlags: [])
            XCTAssertTrue(app.sliders.firstMatch.waitForExistence(timeout: 60))
            keep("\(name)-editor")
            app.typeKey("g", modifierFlags: [])
            app.typeKey("l", modifierFlags: [.command, .shift])
            app.buttons["settings"].tap()
            XCTAssertTrue(app.buttons["settings-done"].waitForExistence(timeout: 20))
            keep("\(name)-settings")
            app.terminate()
        }
    }

    // MARK: Helpers

    /// All findings of a screen at once, instead of stopping at the first.
    @MainActor
    private func audit(_ app: XCUIApplication, _ screen: String) throws {
        keep("audit-\(screen)")
        var found: [String] = []
        try app.performAccessibilityAudit { issue in
            // A photo is called what its file is called: that is what photographers look for.
            if issue.auditType == .sufficientElementDescription, issue.element?.label.hasSuffix(".JPG") == true { return true }
            let element = issue.element.map { "\($0.elementType.rawValue) '\($0.label)' '\($0.identifier)' \($0.frame)" } ?? "?"
            found.append("\(issue.compactDescription): \(element) \(issue.detailedDescription)")
            return true
        }
        XCTAssert(found.isEmpty, "\(screen):\n\(found.joined(separator: "\n"))")
    }

    @MainActor
    private func launch(_ extra: [String] = []) -> XCUIApplication {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchArguments = ["-demo"] + extra
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "photo-cell").firstMatch.waitForExistence(timeout: 60))
        return app
    }

    @MainActor
    private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
