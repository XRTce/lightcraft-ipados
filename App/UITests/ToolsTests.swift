import XCTest

/// The tools that work on the photo itself, each through its main path.
final class ToolsTests: XCTestCase {
    @MainActor
    func testZoomToActualSizeAndBack() {
        let app = openAPhoto()
        let loupe = app.descendants(matching: .any)["loupe"]
        var percent: Int? { (loupe.value as? String).flatMap { Int($0.filter(\.isNumber)) } }
        func wait(_ what: String, until holds: @escaping @MainActor () -> Bool) {
            let done = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in MainActor.assumeIsolated(holds) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 30), .completed, "\(what), not \(loupe.value ?? "nothing")")
        }
        wait("the size is told") { percent != nil }
        let fitted = percent
        loupe.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        wait("actual size") { percent == 100 }
        keep("loupe-100")
        // One finger pans, two zoom; the photo is still there afterwards.
        drag(loupe, from: (0.7, 0.6), to: (0.4, 0.4))
        // (its fingers begin 16 points apart, and a scroll view zooms only once they are a dozen further)
        loupe.pinch(withScale: 6, velocity: 2)
        wait("closer") { (percent ?? 0) > 100 }
        keep("loupe-closer")
        loupe.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        wait("all of it again, \(fitted ?? 0) %") { percent == fitted }
        keep("loupe-fitted")
    }

    @MainActor
    func testCropTurnAndCancel() {
        let app = openAPhoto()
        app.buttons["tool-crop"].tap()
        let stage = app.descendants(matching: .any)["crop-stage"]
        XCTAssertTrue(stage.waitForExistence(timeout: 30))
        let before = stage.value as? String
        // Pull a corner inwards, then turn the photo.
        stage.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).press(forDuration: 0.1, thenDragTo: stage.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)))
        app.sliders["Angle"].firstMatch.dragThumb(by: 0.1)
        expect(stage, toLeave: before)
        keep("crop")
        app.buttons["crop-cancel"].tap()
        XCTAssertTrue(app.sliders["Exposure"].waitForExistence(timeout: 30))
        app.buttons["tool-crop"].tap()
        XCTAssertTrue(stage.waitForExistence(timeout: 30))
        XCTAssertEqual(stage.value as? String, before, "Cancel puts the crop back")
    }

    @MainActor
    func testAGradientAndABrushStroke() {
        let app = openAPhoto()
        app.buttons["tool-mask"].tap()
        let loupe = app.descendants(matching: .any)["loupe"]
        app.buttons["mask-add"].tap()
        app.buttons["mask-add-linear"].tap()
        drag(loupe, from: (0.5, 0.35), to: (0.5, 0.6))
        let amount = app.sliders["Exposure"]
        XCTAssertTrue(amount.waitForExistence(timeout: 30), "a mask was made and shows its sliders")
        keep("mask-gradient")
        amount.dragThumb(by: -0.3)
        app.buttons["mask-op-subtract"].tap()
        app.buttons["mask-add-brush"].tap()
        drag(loupe, from: (0.3, 0.45), to: (0.7, 0.45))
        XCTAssertFalse(app.collectionViews["photo-grid"].waitForExistence(timeout: 2), "a stroke to the right does not go back to the grid")
        keep("mask-brush")
    }

    @MainActor
    func testRemoveASpot() {
        let app = openAPhoto()
        app.buttons["tool-remove"].tap()
        let loupe = app.descendants(matching: .any)["loupe"], count = app.staticTexts["remove-count"]
        XCTAssertTrue(count.waitForExistence(timeout: 30))
        let before = count.label
        loupe.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["remove-delete"].waitForExistence(timeout: 30), "the new spot is selected")
        XCTAssertNotEqual(count.label, before)
        keep("remove")
        app.buttons["remove-delete"].tap()
        XCTAssertTrue(app.buttons["remove-delete"].waitForNonExistence(timeout: 30))
        XCTAssertEqual(count.label, before)
    }

    @MainActor
    private func openAPhoto() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()
        let cell = app.descendants(matching: .any).matching(identifier: "photo-cell").firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 60))
        cell.tap()
        XCTAssertTrue(app.sliders["Exposure"].waitForExistence(timeout: 60))
        return app
    }

    @MainActor
    private func drag(_ view: XCUIElement, from: (Double, Double), to: (Double, Double)) {
        view.coordinate(withNormalizedOffset: CGVector(dx: from.0, dy: from.1))
            .press(forDuration: 0.05, thenDragTo: view.coordinate(withNormalizedOffset: CGVector(dx: to.0, dy: to.1)))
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
