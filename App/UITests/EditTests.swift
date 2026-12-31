import XCTest

/// The Edit panel, presets and versions on a demo photo.
final class EditTests: XCTestCase {
    @MainActor
    private func openPhoto(_ arguments: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demo"] + arguments
        app.launch()
        let cell = element("photo-cell", in: app)
        XCTAssertTrue(cell.waitForExistence(timeout: 60))
        cell.tap()
        XCTAssertTrue(app.buttons["scope-menu"].waitForExistence(timeout: 60))
        return app
    }

    /// Only this section open, so it is on screen without scrolling: a swipe that begins on a graph moves the graph.
    @MainActor
    private func openPhoto(at section: String) -> XCUIApplication {
        openPhoto(["light", "curve", "color", "mixer", "grading", "effects"].flatMap { ["-panel.\($0)", $0 == section ? "YES" : "NO"] })
    }

    /// The app remembers which sections were open the last time.
    @MainActor
    private func open(_ section: String, in app: XCUIApplication) {
        let header = app.buttons[section].firstMatch
        let panel = element("adjust-panel", in: app)
        for _ in 0..<12 where !header.isHittable { panel.swipeUp() }
        if header.value as? String == "Collapsed" { header.tap() }
        let isOpen = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'Expanded'"), object: header)
        XCTAssertEqual(XCTWaiter.wait(for: [isOpen], timeout: 10), .completed, "\(section) opens")
    }

    /// Swiping goes from photo to photo; a finger resting on the photo, or the button, shows it without its edits.
    @MainActor
    func testSwipingAndHoldingThePhoto() {
        let app = openPhoto()
        let loupe = element("loupe", in: app), before = app.staticTexts["Before"], strip = app.cells.matching(identifier: "filmstrip-photo")
        // (for a moment between two photos, none is the chosen one)
        func shown() -> String? {
            let chosen = strip.matching(NSPredicate(format: "selected == true")).firstMatch
            return chosen.exists ? chosen.label : nil
        }
        XCTAssertTrue(strip.firstMatch.waitForExistence(timeout: 30))
        let one = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in MainActor.assumeIsolated { shown() != nil } }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [one], timeout: 15), .completed, "one is chosen")
        let first = shown()
        loupe.swipeLeft()
        let next = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in MainActor.assumeIsolated { shown().map { $0 != first } ?? false } }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [next], timeout: 15), .completed, "the next photo")
        loupe.swipeRight()
        let back = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in MainActor.assumeIsolated { shown() == first } }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [back], timeout: 15), .completed, "and back")

        XCTAssertFalse(before.exists)
        loupe.press(forDuration: 1.5)
        XCTAssertTrue(before.waitForNonExistence(timeout: 5), "only while the finger rests")
        let button = element("before", in: app)
        button.tap()
        XCTAssertTrue(before.waitForExistence(timeout: 5), "stays on")
        keep("edit-before")
        button.tap()
        XCTAssertTrue(before.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testEditAPhoto() {
        let app = openPhoto()
        // (the app keeps the scope chosen last)
        app.buttons["scope-menu"].tap()
        app.buttons["Histogram"].firstMatch.tap()
        XCTAssertTrue(element("histogram", in: app).waitForExistence(timeout: 20))
        open("Tone Curve", in: app)
        XCTAssertTrue(element("curve", in: app).waitForExistence(timeout: 10))
        keep("edit-curve")

        app.buttons["tool-presets"].tap()
        let look = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'look-'")).firstMatch
        XCTAssertTrue(look.waitForExistence(timeout: 30))
        // (iPadOS 26 calls these pictures not hittable, though a finger hits them)
        look.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        XCTAssertTrue(app.sliders.matching(NSPredicate(format: "label ENDSWITH 'Amount'")).firstMatch.waitForExistence(timeout: 30))
        keep("edit-presets")

        app.buttons["tool-history"].tap()
        XCTAssertTrue(app.buttons["history-0"].waitForExistence(timeout: 30), "applying a preset is a step")
        app.buttons["version-add"].tap()
        XCTAssertTrue(app.alerts.buttons["Save"].waitForExistence(timeout: 10))
        app.alerts.buttons["Save"].tap()
        let version = app.buttons["version-0"]
        XCTAssertTrue(version.waitForExistence(timeout: 30))

        // Going back to a version is a step like any other: Undo returns from it.
        app.buttons["history-previous"].tap()
        XCTAssertTrue(app.buttons["history-0"].wait(for: \.isSelected, toEqual: true, timeout: 10))
        version.tap()
        let undo = app.navigationBars.buttons["Undo"]
        XCTAssertTrue(app.buttons["history-0"].wait(for: \.isSelected, toEqual: false, timeout: 10), "the version is back")
        undo.tap()
        XCTAssertTrue(app.buttons["history-0"].wait(for: \.isSelected, toEqual: true, timeout: 10), "undo leaves the version again")
        keep("edit-versions")
    }

    @MainActor
    func testOneDragIsOneUndoStepAndThePanelScrollsFromASlider() {
        let app = openPhoto()
        let exposure = app.sliders["Exposure"], undo = app.navigationBars.buttons["Undo"]
        let start = exposure.value as? String
        XCTAssertFalse(undo.isEnabled)
        exposure.dragThumb(by: 0.3)
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        undo.tap()
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: false, timeout: 10), "one step for the whole drag")
        XCTAssertEqual(exposure.value as? String, start)

        // Up and down on a slider is the panel's.
        let before = exposure.frame.minY
        let from = app.sliders["Contrast"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 6, dy: -200)))
        XCTAssertLessThan(exposure.frame.minY, before - 50)
        XCTAssertFalse(undo.isEnabled, "and changes nothing")
    }

    @MainActor
    func testCurvePointsMoveWithAFinger() {
        let app = openPhoto(at: "curve")
        app.segmentedControls.buttons["RGB"].firstMatch.tap()
        let curve = element("curve", in: app)
        XCTAssertTrue(curve.waitForExistence(timeout: 10))
        // A tap adds a point, and a drag that starts beside it (22 points are within reach) takes it along, also straight down.
        let middle = curve.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.tap()
        XCTAssertTrue(app.buttons["Delete Point"].wait(for: \.isEnabled, toEqual: true, timeout: 10))
        let beside = middle.withOffset(CGVector(dx: 14, dy: 10))
        beside.press(forDuration: 0.05, thenDragTo: beside.withOffset(CGVector(dx: 0, dy: 50)))
        let point = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Point 2'")).firstMatch
        let moved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            MainActor.assumeIsolated { (point.value as? String)?.contains("128, output 128") == false && (point.value as? String)?.hasPrefix("Input 128") == true }
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [moved], timeout: 10), .completed, "\(point.value ?? "")")
        // The keys then move it one level at a time.
        let height = Int((point.value as? String ?? "").split(separator: " ").last ?? "") ?? -1
        app.typeKey(.upArrow, modifierFlags: [])
        XCTAssertTrue(point.wait(for: \.stringValue, toEqual: "Input 128, output \(height + 1)", timeout: 10), point.stringValue)
        keep("edit-curve-points")
    }

    @MainActor
    func testTheColorWheelFollowsFingerAndKeys() {
        let app = openPhoto(at: "grading")
        let wheel = element("color-wheel", in: app), undo = app.navigationBars.buttons["Undo"]
        XCTAssertTrue(wheel.waitForExistence(timeout: 10))
        // The handle moves as far as the finger, wherever that is put down: about half the radius to the right.
        let from = wheel.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.7))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: wheel.frame.width / 4, dy: 0)))
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        let numbers = wheel.stringValue.split { !$0.isNumber }.compactMap { Int($0) }
        XCTAssertEqual(numbers.first, 0, wheel.stringValue)
        let saturation = numbers.last ?? 0
        XCTAssertTrue((40...60).contains(saturation), wheel.stringValue)
        func value(_ hue: Int, _ saturation: Int) -> Bool { wheel.wait(for: \.stringValue, toEqual: "Hue \(hue) degrees, saturation \(saturation) percent", timeout: 5) }
        for _ in 0..<3 { app.typeKey(.upArrow, modifierFlags: []) }
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(value(1, saturation + 3), wheel.stringValue)
        app.typeKey(.leftArrow, modifierFlags: .shift)
        XCTAssertTrue(value(11, saturation + 3), wheel.stringValue)
        keep("edit-wheel")
        // (Undo waits for the engine, as a person sees by the photo)
        // (the test's presses can come further apart than a run of keys allows, so this says nothing of how many steps they are)
        for _ in 0..<5 where !value(0, saturation) { undo.tap() }
        XCTAssertTrue(value(0, saturation), "undo takes the keys back: \(wheel.stringValue)")
        undo.tap()
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: false, timeout: 10))
    }

    @MainActor
    func testNumbersFollowTheRegion() {
        let app = openPhoto(["-AppleLocale", "de_DE"])
        XCTAssertEqual((app.sliders["Exposure"].value as? String)?.contains(","), true)
    }

    @MainActor
    func testProofFocusAndCompare() {
        let app = openPhoto()
        app.buttons["view-menu"].tap()
        app.buttons["Soft Proof"].tap()
        let options = app.buttons["proof-options"]
        XCTAssertTrue(options.waitForExistence(timeout: 10))
        keep("edit-proof")
        options.tap()
        XCTAssertTrue(app.buttons["Choose Printer Profile…"].waitForExistence(timeout: 10))
        keep("edit-proof-menu")
        app.buttons["Rec. 2020"].tap()
        XCTAssertTrue(options.wait(for: \.label, toEqual: "Proof: Rec. 2020", timeout: 10))
        app.buttons["proof-close"].tap()
        XCTAssertTrue(options.waitForNonExistence(timeout: 10))

        app.buttons["view-menu"].tap()
        keep("edit-view-menu")
        app.buttons["Split"].firstMatch.tap()
        XCTAssertTrue(element("compare-split", in: app).waitForExistence(timeout: 20))
        keep("edit-split")
    }

    @MainActor
    func testScopes() {
        let app = openPhoto()
        for (name, id) in [("Waveform", "waveform"), ("RGB Parade", "parade"), ("Lab Histogram", "lab"), ("Vectorscope", "vectorscope")] {
            app.buttons["scope-menu"].tap()
            app.buttons[name].firstMatch.tap()
            XCTAssertTrue(element("scope-\(id)", in: app).waitForExistence(timeout: 20), name)
            if id == "vectorscope" {
                let measured = NSPredicate(format: "value CONTAINS '%'")
                wait(for: [XCTNSPredicateExpectation(predicate: measured, object: element("scope-vectorscope", in: app))], timeout: 30)
            } else {
                Thread.sleep(forTimeInterval: 2)
            }
            keep("edit-scope-\(id)")
        }
        // (the app keeps the choice, and other tests want the histogram)
        app.buttons["scope-menu"].tap()
        app.buttons["Histogram"].firstMatch.tap()
        XCTAssertTrue(element("histogram", in: app).waitForExistence(timeout: 20))
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}

private extension XCUIElement {
    var stringValue: String { value as? String ?? "" }
}
