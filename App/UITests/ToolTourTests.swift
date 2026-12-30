import XCTest

/// More of the tools, in landscape: what `ToolsTests` does not go through.
final class ToolTourTests: XCTestCase {
    override func setUp() async throws { await MainActor.run { XCUIDevice.shared.orientation = .landscapeLeft } }
    override func tearDown() async throws { await MainActor.run { XCUIDevice.shared.orientation = .portrait } }

    @MainActor
    func testTwoFingersTurnAndZoomTheCrop() {
        let app = openAPhoto(tool: "crop"), stage = app.descendants(matching: .any)["crop-stage"]
        XCTAssertTrue(stage.waitForExistence(timeout: 30))
        var before = stage.value as? String
        stage.rotate(0.25, withVelocity: 0.8)
        expect(stage, toLeave: before)
        XCTAssertFalse((stage.value as? String)?.contains("by 0") == true, "it is turned: \(stage.value ?? "")")
        keep("crop-turned")
        before = stage.value as? String
        stage.pinch(withScale: 1.8, velocity: 1.5)
        expect(stage, toLeave: before)
        keep("crop-pinched")
        app.buttons["crop-more"].tap()
        XCTAssertTrue(app.buttons["Crop to Film Frame"].waitForExistence(timeout: 10))
        app.buttons["crop-draw"].tap()
        XCTAssertTrue(app.staticTexts["Drag over the part to keep."].waitForExistence(timeout: 10))
        keep("crop-draw")
        before = stage.value as? String
        stage.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.35))
            .press(forDuration: 0.1, thenDragTo: stage.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.65)))
        expect(stage, toLeave: before)
        XCTAssertTrue(app.staticTexts["Drag over the part to keep."].waitForNonExistence(timeout: 10))
        keep("crop-drawn")
    }

    /// Found by the system's recognition, or, where that does not run, estimated with a note that says so.
    @MainActor
    func testSelectTheSubject() throws {
        let app = openAPhoto(tool: "mask", photo: "LC01249")
        app.buttons["mask-add"].tap()
        app.buttons["mask-add-subject"].tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'mask-row-'")).firstMatch
        let found = row.waitForExistence(timeout: 90)
        keep("mask-subject")
        if #available(iOS 27, *) {} else if app.staticTexts["No clear subject was found in this photo."].exists {
            throw XCTSkip("The recognition of this iPadOS 26 simulator finds nothing, and the app says so")
        }
        XCTAssertTrue(found)
        app.buttons["mask-more"].tap()
        app.buttons["Selection Display…"].tap()
        XCTAssertTrue(app.switches["All Masks"].firstMatch.waitForExistence(timeout: 10))
        keep("mask-display")
    }

    @MainActor
    func testPencilSettingsSayWhatThePencilCanDo() {
        let app = openAPhoto(tool: "mask")
        app.buttons["mask-more"].tap()
        app.buttons["Apple Pencil…"].tap()
        XCTAssertTrue(app.switches["pencil-only"].waitForExistence(timeout: 10))
        let field = app.descendants(matching: .any)["pencil-try"]
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.7))
            .press(forDuration: 0.05, thenDragTo: field.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.4)))
        keep("pencil-settings")
        app.reveal(app.staticTexts["Your Pencil"].firstMatch)
        XCTAssertTrue(app.staticTexts["Squeeze"].firstMatch.waitForExistence(timeout: 10))
        keep("pencil-skills")
    }

    /// The kinds chosen by colour and brightness, with the photo gray under the selection.
    @MainActor
    func testRangesAndTheirDisplay() {
        let app = openAPhoto(tool: "mask"), loupe = app.descendants(matching: .any)["loupe"]
        app.buttons["mask-add"].tap()
        app.buttons["mask-add-colorRange"].tap()
        XCTAssertTrue(app.staticTexts["Colors: 0"].waitForExistence(timeout: 30))
        loupe.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        XCTAssertTrue(app.staticTexts["Colors: 1"].waitForExistence(timeout: 30))
        keep("mask-colors")
        app.buttons["mask-op-intersect"].tap()
        app.buttons["mask-add-luminanceRange"].tap()
        XCTAssertTrue(app.sliders["Darkest"].waitForExistence(timeout: 30))
        app.sliders["Darkest"].dragThumb(by: -0.3)
        keep("mask-brightness")
        app.buttons["mask-add"].tap()
        app.buttons["mask-add-sky"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'mask-row-'")).element(boundBy: 1).waitForExistence(timeout: 60))
        keep("mask-sky")
    }

    /// Edit one mask, then another: the sliders are always those of the mask that was tapped last.
    @MainActor
    func testGoFromOneMaskToAnother() {
        let app = openAPhoto(tool: "mask"), exposure = app.sliders["Exposure"]
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'mask-row-'"))
        for count in 1...2 {
            app.buttons["mask-add"].tap()
            app.buttons["mask-add-luminanceRange"].tap()
            XCTAssertTrue(rows.element(boundBy: count - 1).waitForExistence(timeout: 30))
        }
        XCTAssertTrue(exposure.waitForExistence(timeout: 30))
        let neutral = exposure.value as? String
        app.reveal(exposure)
        exposure.dragThumb(by: 0.2)
        expect(exposure, toLeave: neutral)
        let second = exposure.value as? String
        for _ in 1...2 {
            rows.element(boundBy: 0).tap()
            XCTAssertTrue(rows.element(boundBy: 0).wait(for: \.isSelected, toEqual: true, timeout: 10))
            expect(exposure, toLeave: second)
            XCTAssertEqual(exposure.value as? String, neutral, "the first mask was not changed")
            rows.element(boundBy: 1).tap()
            XCTAssertTrue(rows.element(boundBy: 1).wait(for: \.isSelected, toEqual: true, timeout: 10))
            expect(exposure, toLeave: neutral)
            XCTAssertEqual(exposure.value as? String, second)
        }
        keep("mask-switched")
    }

    @MainActor
    func testSaveAndManageAnEffect() {
        let app = openAPhoto(tool: "mask")
        app.buttons["mask-add"].tap()
        app.buttons["mask-add-radial"].tap()
        let loupe = app.descendants(matching: .any)["loupe"]
        loupe.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.45))
            .press(forDuration: 0.05, thenDragTo: loupe.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.65)))
        let exposure = app.sliders["Exposure"]
        XCTAssertTrue(exposure.waitForExistence(timeout: 30))
        exposure.dragThumb(by: 0.2)
        keep("mask-radial")
        // Its colour is off while an effect is judged, and there again while its edge is changed.
        keep("mask-feather-live") { app.sliders["Feather"].drag(by: -0.35, holding: 2) }
        Thread.sleep(forTimeInterval: 3)
        keep("mask-feather-after")
        app.buttons["mask-effects"].tap()
        app.buttons["effect-save"].tap()
        let name = app.textFields["effect-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText("Glow")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["mask-effects"].wait(for: \.label, toEqual: "Glow", timeout: 30))
        app.buttons["mask-effects"].tap()
        app.buttons["effects-manage"].tap()
        XCTAssertTrue(app.staticTexts["Glow"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["Add to Favorites"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Remove from Favorites"].firstMatch.waitForExistence(timeout: 10))
        keep("mask-effects")
    }

    @MainActor
    func testEveryWayToRepair() {
        let app = openAPhoto(tool: "remove"), loupe = app.descendants(matching: .any)["loupe"], count = app.staticTexts["remove-count"]
        XCTAssertTrue(count.waitForExistence(timeout: 30))
        for (i, mode) in ["heal", "clone", "fill"].enumerated() {
            app.buttons["remove-\(mode)"].tap()
            let before = count.label
            let x = 0.3 + 0.2 * Double(i)
            loupe.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.45))
                .press(forDuration: 0.05, thenDragTo: loupe.coordinate(withNormalizedOffset: CGVector(dx: x + 0.05, dy: 0.55)))
            XCTAssertTrue(app.buttons["remove-delete"].waitForExistence(timeout: 30))
            let more = expectation(for: NSPredicate { _, _ in MainActor.assumeIsolated { count.label != before } }, evaluatedWith: nil)
            wait(for: [more], timeout: 30)
            keep("remove-\(mode)")
            app.buttons["Done"].firstMatch.tap()
        }
        app.buttons["remove-redEye"].tap()
        loupe.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        XCTAssertTrue(app.staticTexts["Eyes: 1"].waitForExistence(timeout: 30))
        keep("remove-eye")
    }

    @MainActor
    private func openAPhoto(tool: String, photo: String = "LC") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()
        let cell = app.descendants(matching: .any).matching(identifier: "photo-cell")
            .matching(NSPredicate(format: "label BEGINSWITH %@", photo)).firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 60))
        cell.tap()
        let button = app.buttons["tool-\(tool)"]
        XCTAssertTrue(button.waitForExistence(timeout: 60))
        XCTAssertTrue(app.sliders["Exposure"].waitForExistence(timeout: 60))
        button.tap()
        return app
    }

    @MainActor
    private func expect(_ element: XCUIElement, toLeave value: String?) {
        let changed = expectation(for: NSPredicate { _, _ in MainActor.assumeIsolated { element.value as? String != value } }, evaluatedWith: nil)
        wait(for: [changed], timeout: 30)
    }

    /// A picture taken while something is held.
    @MainActor
    private func keep(_ name: String, during work: () -> Void) {
        nonisolated(unsafe) var picture: XCUIScreenshot?
        let taken = expectation(description: "a picture")
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            picture = XCUIScreen.main.screenshot()
            taken.fulfill()
        }
        work()
        wait(for: [taken], timeout: 20)
        guard let picture else { return XCTFail("no picture") }
        let shot = XCTAttachment(screenshot: picture)
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
