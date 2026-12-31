import XCTest

/// The main screens in every shape a window takes, light and dark, to look at. It fails only when a screen is not there.
final class LookTests: XCTestCase {
    @MainActor
    func testLandscape() { lookAt(.landscapeLeft, "landscape") }

    @MainActor
    func testPortrait() { lookAt(.portrait, "portrait") }

    @MainActor
    func testHalfAndNarrow() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "photo-cell").firstMatch.waitForExistence(timeout: 60))
        addTeardownBlock { @MainActor in self.resize(app, to: 1) }
        for (name, width) in [("half", 0.85), ("narrow", 0.4)] {
            resize(app, to: width)
            look(app, name)
        }
    }

    @MainActor
    private func lookAt(_ orientation: UIDeviceOrientation, _ name: String) {
        let device = XCUIDevice.shared, app = XCUIApplication()
        addTeardownBlock { @MainActor in device.orientation = .portrait }
        device.orientation = orientation
        for look in ["dark", "light"] {
            app.terminate()
            // (the simulator's own switch often does not reach the app)
            app.launchArguments = ["-demo", "-demoLook", look]
            app.launch()
            XCTAssertTrue(isShown(dark: look == "dark", app), "\(name) is not \(look)")
            self.look(app, "\(name)-\(look)")
        }
    }

    /// In a narrow window the sidebar and the photos take turns: the key, the button and a choice go back and forth.
    @MainActor
    func testTheSidebarOfANarrowWindow() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()
        let cell = app.descendants(matching: .any).matching(identifier: "photo-cell").firstMatch, settings = app.buttons["settings"]
        XCTAssertTrue(cell.waitForExistence(timeout: 60))
        resize(app, to: 0.4)
        addTeardownBlock { @MainActor in self.resize(app, to: 1) }
        XCTAssertTrue(cell.waitForExistence(timeout: 60))
        app.openSidebarByKey()
        keep("narrow-sidebar-key")
        app.staticTexts["Picks"].firstMatch.tap()
        XCTAssertTrue(cell.waitForExistence(timeout: 20))
        XCTAssertTrue(settings.waitForNonExistence(timeout: 20))
        app.typeKey("l", modifierFlags: [.command, .shift])
        XCTAssertTrue(settings.waitForExistence(timeout: 20))
        app.typeKey("l", modifierFlags: [.command, .shift])
        XCTAssertTrue(settings.waitForNonExistence(timeout: 20))
        XCTAssertTrue(cell.waitForExistence(timeout: 20))
        // The editor leads back to the photos, not to the sidebar.
        app.typeKey("e", modifierFlags: [])
        XCTAssertTrue(app.sliders["Exposure"].waitForExistence(timeout: 60))
        app.typeKey("g", modifierFlags: [])
        XCTAssertTrue(cell.waitForExistence(timeout: 20))
        app.typeKey("l", modifierFlags: [.command, .shift])
        XCTAssertTrue(settings.waitForExistence(timeout: 20))
        app.row("place-people", "People").tap()
        XCTAssertTrue(app.navigationBars["People"].waitForExistence(timeout: 20))
    }

    /// Every menu of the menu bar, over the grid and over the editor.
    @MainActor
    func testTheMenuBar() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()
        let cell = app.descendants(matching: .any).matching(identifier: "photo-cell").firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 60))
        for name in ["File", "Edit", "Photo", "View", "Go", "Tools"] { openMenu(name, app, "grid") }
        app.typeKey("e", modifierFlags: [])
        XCTAssertTrue(app.sliders["Exposure"].waitForExistence(timeout: 60))
        for name in ["View", "Tools"] { openMenu(name, app, "editor") }
        // An item does what it says.
        openMenuBar(app)
        Self.system.buttons["Go"].firstMatch.tap()
        Self.system.buttons["People"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["People"].waitForExistence(timeout: 30))
        // (last: its search field keeps the keyboard)
        openMenu("Help", app, "people")
    }

    /// The menu bar is the system's, not the app's.
    @MainActor private static let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    /// A tap on the app's name in the status bar shows it.
    @MainActor
    private func openMenuBar(_ app: XCUIApplication) {
        let bar = Self.system.buttons["File"].firstMatch
        for _ in 0..<3 where !bar.exists {
            let top = Self.system.coordinate(withNormalizedOffset: .zero)
            if #available(iOS 27, *) { top.withOffset(CGVector(dx: 220, dy: 14)).tap() } else {
                // (iPadOS 26 has no name there: a short pull from the upper edge shows the menu bar)
                top.withOffset(CGVector(dx: 512, dy: 1)).press(forDuration: 0.02, thenDragTo: top.withOffset(CGVector(dx: 512, dy: 70)), withVelocity: .slow, thenHoldForDuration: 0.3)
            }
            _ = bar.waitForExistence(timeout: 5)
        }
    }

    @MainActor
    private func openMenu(_ name: String, _ app: XCUIApplication, _ place: String) {
        openMenuBar(app)
        let menu = Self.system.buttons[name].firstMatch, window = Self.system.buttons["Window"].firstMatch
        if menu.waitForExistence(timeout: 10) {
            menu.tap()
        } else if name == "Help", window.exists {
            // (upright, a small iPad has no room for the last menu: the button after Window opens it)
            window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: 20, dy: 0)).tap()
            XCTAssertTrue(Self.system.buttons["LightCraft Help"].waitForExistence(timeout: 10), "the last menu opens")
        } else {
            keep("menu-missing")
            for app in [app, Self.system] { add(XCTAttachment(string: app.debugDescription)) }
            return XCTFail("no menu \(name)")
        }
        // (its items are not known here; the picture is what counts)
        _ = Self.system.buttons["Close Window"].waitForExistence(timeout: 2)
        keep("menu-\(place)-\(name)")
        // (beside the menu: closes it)
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.9)).tap()
    }

    /// By its corner, as a person does it; 1 makes the window whole again.
    @MainActor
    private func resize(_ app: XCUIApplication, to width: Double) {
        let screen = XCUIApplication(bundleIdentifier: "com.apple.springboard").windows.firstMatch
        let corner = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: -8, dy: -8))
        corner.press(forDuration: 0.2, thenDragTo: screen.coordinate(withNormalizedOffset: CGVector(dx: width, dy: 0.99)), withVelocity: .slow, thenHoldForDuration: 0.4)
    }

    /// Between the photos is the background: its brightness says what is shown.
    @MainActor
    private func isShown(dark: Bool, _ app: XCUIApplication) -> Bool {
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "photo-cell").firstMatch.waitForExistence(timeout: 60))
        let turned = expectation(for: NSPredicate { _, _ in
            guard let image = XCUIScreen.main.screenshot().image.cgImage, let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return false }
            // (left in the status bar, before the clock)
            let at = 12 * image.bytesPerRow + 12 * image.bitsPerPixel / 8
            return (bytes[at] < 100) == dark
        }, evaluatedWith: nil)
        return XCTWaiter.wait(for: [turned], timeout: 15) == .completed
    }

    @MainActor
    private func look(_ app: XCUIApplication, _ name: String) {
        let cell = app.descendants(matching: .any).matching(identifier: "photo-cell").firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 60))
        keep("\(name)-library")
        app.typeKey("e", modifierFlags: [])
        XCTAssertTrue(app.sliders.firstMatch.waitForExistence(timeout: 60))
        XCTAssertTrue(app.activityIndicators.firstMatch.waitForNonExistence(timeout: 60), "the photo is shown")
        keep("\(name)-editor")
        app.typeKey("g", modifierFlags: [])
        XCTAssertTrue(cell.waitForExistence(timeout: 60))
        // (wide enough, it is there from the start)
        let settings = app.buttons["settings"], wasOpen = settings.exists
        // (iPadOS 26 can keep the first menu key after a launch to itself)
        for _ in 0..<3 where settings.exists == wasOpen {
            app.typeKey("l", modifierFlags: [.command, .shift])
            _ = wasOpen ? settings.waitForNonExistence(timeout: 10) : settings.waitForExistence(timeout: 10)
        }
        XCTAssertNotEqual(settings.exists, wasOpen, "the sidebar opens and closes by keyboard")
        keep("\(name)-sidebar-\(wasOpen ? "closed" : "open")")
        app.typeKey("l", modifierFlags: [.command, .shift])
    }

    @MainActor
    private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
