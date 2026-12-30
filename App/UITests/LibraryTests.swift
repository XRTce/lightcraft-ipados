import XCTest

/// Finding, choosing and culling photos on the demo library, with screenshots.
final class LibraryTests: XCTestCase {
    @MainActor
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-cull.hint", "NO"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["photo-cell"].firstMatch.waitForExistence(timeout: 60))
        return app
    }

    @MainActor
    func testFilterAndClear() {
        let app = launch()
        let cells = app.collectionViews["photo-grid"].cells
        let all = cells.count
        app.buttons["filter"].firstMatch.tap()
        let star = app.buttons["filter-star-5"]
        XCTAssertTrue(star.waitForExistence(timeout: 10))
        star.tap()
        keep("filter")
        app.buttons["filter-done"].tap()
        let remove = app.buttons["remove-filter-rating"]
        XCTAssertTrue(remove.waitForExistence(timeout: 10), "an active filter is in sight")
        XCTAssertLessThan(cells.count, all)
        remove.tap()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 10))
    }

    @MainActor
    func testSelectAndRotateSeveral() {
        let app = launch()
        app.buttons["select"].firstMatch.tap()
        let cells = app.collectionViews["photo-grid"].cells
        cells.element(boundBy: 0).tap()
        cells.element(boundBy: 1).tap()
        XCTAssertTrue(app.staticTexts["2 Selected"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["actions"].firstMatch.tap()
        keep("batch")
        app.buttons["Create Virtual Copy"].firstMatch.tap()
        XCTAssertTrue(app.buttons["more"].firstMatch.waitForExistence(timeout: 10))
    }

    /// Upright with the sidebar open there is least room.
    @MainActor
    func testSelectStaysInSightBesideTheSidebar() {
        XCUIDevice.shared.orientation = .portrait
        let app = launch()
        if !app.buttons["add-album"].firstMatch.exists { app.buttons["Show Sidebar"].firstMatch.tap() }
        XCTAssertTrue(app.buttons["add-album"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["select"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["select"].firstMatch.isHittable)
        XCTAssertFalse(app.buttons["TopOverflowBarButtonItem"].exists, "one menu, not two")
        keep("narrow-toolbar")
        if !app.buttons["Info"].firstMatch.exists { app.buttons["more"].firstMatch.tap() }
        XCTAssertTrue(app.buttons["Info"].firstMatch.waitForExistence(timeout: 10))
        keep("narrow-menu")
        app.buttons["Info"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["info-title"].firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor
    func testCreateFillAndDeleteAnAlbum() {
        // (on GitHub's simulators every menu can take a minute)
        executionTimeAllowance = 900
        let app = launch()
        if !app.buttons["add-album"].firstMatch.exists { app.buttons["Show Sidebar"].firstMatch.tap() }
        XCTAssertTrue(app.buttons["add-album"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["add-album"].firstMatch.tap()
        app.buttons["New Album"].firstMatch.tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.typeText("Test Album")
        app.buttons["OK"].firstMatch.tap()
        let album = app.row("album-Test Album", "Test Album")
        XCTAssertTrue(album.waitForExistence(timeout: 10))
        keep("sidebar")

        let photo = app.collectionViews["photo-grid"].cells.element(boundBy: 2)
        // (a hold on a photo that is not chosen would choose more)
        app.buttons["select"].firstMatch.tap()
        photo.tap()
        XCTAssertTrue(app.staticTexts["1 Selected"].firstMatch.waitForExistence(timeout: 10))
        // (near the lower edge the list would scroll under the finger, and the photo would miss the album)
        app.collectionViews["Sidebar"].firstMatch.swipeUp()
        photo.press(forDuration: 1, thenDragTo: album)
        let filled = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'album-Test Album' AND (label CONTAINS '1' OR value CONTAINS '1')"))
        XCTAssertTrue(filled.firstMatch.waitForExistence(timeout: 10), "the photo is in the album: \(album.debugDescription)")
        album.press(forDuration: 1.2)
        app.buttons["Move To"].firstMatch.tap()
        app.buttons["Travel 2026"].firstMatch.tap()
        // (out of sight in its folder, until that is opened)
        XCTAssertTrue(album.waitForNonExistence(timeout: 10))
        app.row("album-Travel 2026", "Travel 2026").press(forDuration: 1.2)
        app.buttons["New Album in Folder"].firstMatch.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.typeText("Other")
        app.buttons["OK"].firstMatch.tap()
        XCTAssertTrue(album.waitForExistence(timeout: 10), "the folder opens for its new album")
        album.press(forDuration: 1.2)
        app.buttons["Delete Album"].firstMatch.tap()
        XCTAssertTrue(album.waitForNonExistence(timeout: 10))
    }

    @MainActor
    func testCullAndCompare() {
        let app = launch()
        app.buttons["cull"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["cull-photo"].firstMatch.waitForExistence(timeout: 30))
        keep("cull")
        app.buttons["cull-pick"].tap()
        app.buttons["cull-compare"].firstMatch.tap()
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "cull-photo").count, 2)
        keep("compare")
        app.buttons["cull-done"].firstMatch.tap()
        XCTAssertTrue(app.collectionViews["photo-grid"].waitForExistence(timeout: 10))
    }

    @MainActor
    private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
