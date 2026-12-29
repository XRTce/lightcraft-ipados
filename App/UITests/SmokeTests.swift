import XCTest

/// Drives the app end to end on the demo library and keeps screenshots, so an agent without a Mac can look at the
/// result (CI uploads them as the `screenshots` artifact).
final class SmokeTests: XCTestCase {
    @MainActor
    func testOpenAndEditAPhoto() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()

        let cell = app.descendants(matching: .any).matching(identifier: "photo-cell").firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 60))
        let empty = app.descendants(matching: .any).matching(identifier: "photo-cell-empty").firstMatch
        XCTAssertTrue(empty.waitForNonExistence(timeout: 120), "every thumbnail on screen loads")
        keep("library")

        cell.tap()
        XCTAssertTrue(app.descendants(matching: .any)["loupe"].waitForExistence(timeout: 60))
        XCTAssertTrue(app.sliders["Exposure"].waitForExistence(timeout: 30))
        app.sliders["Exposure"].dragThumb(by: 0.2)
        keep("editor")
    }

    @MainActor
    private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
