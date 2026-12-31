import XCTest

extension XCUIElement {
    /// Drags one of the app's sliders by a part of its width, as a finger does, and checks that its value follows.
    /// (`adjust(toNormalizedSliderPosition:)` needs a system slider's thumb.)
    @MainActor
    func dragThumb(by part: Double) {
        let before = value as? String
        // Below the title, where the track is.
        let start = coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        start.press(forDuration: 0.05, thenDragTo: coordinate(withNormalizedOffset: CGVector(dx: 0.5 + part, dy: 0.75)))
        let moved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in MainActor.assumeIsolated { self.value as? String != before } }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [moved], timeout: 10), .completed, "the slider moved")
    }
}

extension XCUIElement {
    /// Drags one of the app's sliders and keeps the finger down for some seconds.
    @MainActor
    func drag(by part: Double, holding seconds: Double) {
        coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).press(
            forDuration: 0.05, thenDragTo: coordinate(withNormalizedOffset: CGVector(dx: 0.5 + part, dy: 0.75)), withVelocity: .default, thenHoldForDuration: seconds)
    }
}

extension XCTestCase {
    /// A picture of the screen, kept with the result; with `both`, one on its side as well.
    @MainActor
    func keep(_ name: String, both: Bool = false) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
        guard both else { return }
        XCUIDevice.shared.orientation = .landscapeLeft
        let window = XCUIApplication().windows.firstMatch
        let turned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in MainActor.assumeIsolated { window.frame.width > window.frame.height } }, object: nil)
        _ = XCTWaiter.wait(for: [turned], timeout: 10)
        keep(name + "-wide")
        XCUIDevice.shared.orientation = .portrait
        let back = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in MainActor.assumeIsolated { window.frame.width < window.frame.height } }, object: nil)
        _ = XCTWaiter.wait(for: [back], timeout: 10)
    }
}

extension XCUIApplication {
    /// A row of the sidebar. (iPadOS 26 gives the row's picture the same identifier, and calls it not hittable.)
    @MainActor
    func row(_ identifier: String, _ title: String) -> XCUIElement {
        descendants(matching: .any).matching(identifier: identifier).matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    /// Opens the sidebar by its key. (iPadOS 26 can keep the first menu key after a launch to itself.)
    @MainActor
    func openSidebarByKey() {
        for _ in 0..<3 where !buttons["settings"].firstMatch.exists {
            typeKey("l", modifierFlags: [.command, .shift])
            _ = buttons["settings"].firstMatch.waitForExistence(timeout: 10)
        }
        XCTAssertTrue(buttons["settings"].firstMatch.exists, "the sidebar opens by keyboard")
    }

    /// Opens the export by its key, which iPadOS 26 can lose in the same way.
    @MainActor
    func openExportByKey() {
        for _ in 0..<3 where !buttons["export-start"].exists {
            typeKey("e", modifierFlags: [.command, .shift])
            _ = buttons["export-start"].waitForExistence(timeout: 15)
        }
        XCTAssertTrue(buttons["export-start"].exists, "the export opens by keyboard: \(debugDescription)")
    }

    /// The back button in front: under a sheet, the window has one as well.
    @MainActor
    func goBack() {
        let back = buttons.matching(identifier: "BackButton").allElementsBoundByIndex.last(where: \.isHittable)
        (back ?? navigationBars.buttons.firstMatch).tap()
    }

    /// Scrolls the front list until `element` can be touched: a list makes its rows only when they come near.
    @MainActor
    func reveal(_ element: XCUIElement, down: Bool = false) {
        for _ in 0..<15 where !(element.exists && element.isHittable) {
            // (iPadOS 26 calls a list not hittable when a control lies in its middle: then the last one is in front)
            let lists = collectionViews.allElementsBoundByIndex
            // (and the grid behind a sheet hittable: it counts only where it is the last)
            guard let list = lists.last(where: { $0.isHittable && $0.identifier != "photo-grid" }) ?? lists.last else { return }
            // (a drag that ends at rest: a swipe runs on and passes rows in a small window)
            let (from, to) = down ? (0.3, 0.8) : (0.8, 0.3)
            list.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: from)).press(
                forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: to)), withVelocity: .default, thenHoldForDuration: 0.2)
        }
    }
}
