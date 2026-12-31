import XCTest

/// Filters, albums and work on many photos, on the demo library, with screenshots.
final class LibraryActionsTests: XCTestCase {
    /// (another test may have left the iPad on its side, where fewer photos are on screen)
    override func setUp() async throws { await MainActor.run { XCUIDevice.shared.orientation = .portrait } }

    @MainActor
    private func launch(_ arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-cull.hint", "NO", "-grid.size", "200", "-grid.style", "justified"] + arguments
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["photo-cell"].firstMatch.waitForExistence(timeout: 60))
        // (a slow simulator still turns while the app opens, and the sidebar goes when it is upright)
        let upright = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            MainActor.assumeIsolated { app.windows.firstMatch.frame.height > app.windows.firstMatch.frame.width }
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [upright], timeout: 30), .completed, "the iPad is upright")
        return app
    }

    @MainActor
    private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// The bar with the active filters must not lie over the first photos or their date.
    @MainActor
    func testTheGridStartsBelowTheFilterBar() {
        let app = launch()
        app.buttons["filter"].firstMatch.tap()
        XCTAssertTrue(app.buttons["filter-flag-none"].waitForExistence(timeout: 10))
        app.buttons["filter-flag-none"].tap()
        app.buttons["filter-done"].tap()
        let clear = app.buttons["clear-filters"]
        XCTAssertTrue(clear.waitForExistence(timeout: 10))
        let cell = app.collectionViews["photo-grid"].cells.firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 10))
        keep("filter-bar")
        XCTAssertGreaterThanOrEqual(cell.frame.minY, clear.frame.maxY)
        let date = app.collectionViews["photo-grid"].staticTexts.firstMatch
        XCTAssertGreaterThanOrEqual(date.frame.minY, clear.frame.maxY, "nor over the date")

        app.buttons["filter-off"].tap()
        XCTAssertTrue(app.buttons["filter-on"].waitForExistence(timeout: 10))
        app.buttons["filter-on"].tap()
        XCTAssertTrue(clear.waitForExistence(timeout: 10))
    }

    @MainActor
    func testFilterByCameraAndDate() {
        let app = launch()
        let cells = app.collectionViews["photo-grid"].cells
        let all = cells.count
        app.buttons["filter"].firstMatch.tap()
        let form = app.collectionViews["filter-form"].firstMatch
        XCTAssertTrue(form.waitForExistence(timeout: 10))
        let camera = app.buttons["facet-camera"]
        for _ in 0..<6 where !camera.isHittable { form.swipeUp(velocity: .slow) }
        keep("filter-lists")
        camera.tap()
        let value = app.buttons.matching(identifier: "facet-value").element(boundBy: 1)
        XCTAssertTrue(value.waitForExistence(timeout: 10))
        keep("cameras")
        value.tap()
        let year = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'timeline-2'")).firstMatch
        for _ in 0..<6 where !year.isHittable { form.swipeUp(velocity: .slow) }
        year.tap()
        XCTAssertTrue(app.buttons["timeline-all"].waitForExistence(timeout: 10))
        keep("timeline")
        app.buttons["filter-done"].tap()
        XCTAssertTrue(app.buttons["remove-filter-camera"].waitForExistence(timeout: 10))
        XCTAssertLessThan(cells.count, all)
    }

    @MainActor
    func testContextMenuOffersThePhotoCommands() {
        let app = launch()
        app.collectionViews["photo-grid"].cells.element(boundBy: 1).press(forDuration: 1.2)
        for title in ["Edit", "Rating", "Flag", "Color Label", "Settings", "Rotate and Flip", "File", "Delete"] {
            XCTAssertTrue(app.buttons[title].firstMatch.waitForExistence(timeout: 10), title)
        }
        keep("context-menu")
        let stars = app.buttons["★★★★★"].firstMatch
        // (a tap while the menu still opens is lost)
        for _ in 0..<3 where !stars.exists {
            app.buttons["Rating"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1)
            _ = stars.waitForExistence(timeout: 10)
            keep("context-rating")
        }
        XCTAssertTrue(stars.exists)
        stars.tap()
        let rated = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'photo-cell' AND value CONTAINS '5 stars'"))
        XCTAssertTrue(rated.firstMatch.waitForExistence(timeout: 10))
    }

    /// Choosing by a mark, adjusting all of them, and the choice outliving a new sort.
    @MainActor
    func testAdjustChosenPhotosTogether() {
        let app = launch()
        app.buttons["select"].firstMatch.tap()
        let cells = app.collectionViews["photo-grid"].cells
        cells.element(boundBy: 0).tap()
        cells.element(boundBy: 1).tap()
        cells.element(boundBy: 2).tap()
        XCTAssertTrue(app.staticTexts["3 Selected"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["quick-adjust"].firstMatch.tap()
        let brighter = app.buttons["quick-light.exposure-up-large"]
        XCTAssertTrue(brighter.waitForExistence(timeout: 10))
        brighter.tap()
        keep("quick-adjust")
        app.descendants(matching: .any)["PopoverDismissRegion"].firstMatch.tap()

        app.buttons["sort-menu"].firstMatch.tap()
        app.buttons["File Name"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["3 Selected"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(app.collectionViews["photo-grid"].cells.matching(NSPredicate(format: "selected == YES")).count, 3)
        keep("selection-after-sort")
    }

    /// The menu opens at its top, with what several photos are chosen for.
    @MainActor
    func testTheActionsMenuShowsMergingAtOnce() {
        let app = launch()
        app.buttons["select"].firstMatch.tap()
        for i in 0..<3 { app.collectionViews["photo-grid"].cells.element(boundBy: i).tap() }
        app.buttons["actions"].firstMatch.tap()
        let merge = app.buttons["Merge Photos"].firstMatch
        XCTAssertTrue(merge.waitForExistence(timeout: 10))
        keep("actions-menu")
        XCTAssertTrue(merge.isHittable)
        merge.tap()
        XCTAssertTrue(app.buttons["HDR…"].firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor
    private func selected(_ app: XCUIApplication) -> Int {
        app.collectionViews["photo-grid"].cells.matching(NSPredicate(format: "selected == YES")).count
    }

    /// The photos of an open stack say which one they are in; a closed one says how many it has.
    @MainActor
    func testStacksShowWhatBelongsTogether() {
        let app = launch(), cells = app.collectionViews["photo-grid"].cells
        func stack(_ photos: ClosedRange<Int>) {
            app.buttons["select"].firstMatch.tap()
            for i in photos { cells.element(boundBy: i).tap() }
            app.buttons["actions"].firstMatch.tap()
            let menu = app.buttons["Stack"].firstMatch
            XCTAssertTrue(menu.waitForExistence(timeout: 10))
            menu.tap()
            app.buttons["Group into Stack"].firstMatch.tap()
            app.buttons["select"].firstMatch.tap()
        }
        // (from the back: a closed stack moves the photos after it)
        stack(3...5)
        stack(0...1)
        app.buttons["more"].firstMatch.tap()
        app.buttons["Stacks"].firstMatch.tap()
        app.buttons["Expand All"].firstMatch.tap()
        let open = cells.matching(NSPredicate(format: "value CONTAINS 'in a stack'"))
        XCTAssertTrue(open.element(boundBy: 4).waitForExistence(timeout: 10))
        XCTAssertEqual(open.count, 5)
        keep("stacks-open")
        app.buttons["more"].firstMatch.tap()
        app.buttons["Stacks"].firstMatch.tap()
        app.buttons["Collapse All"].firstMatch.tap()
        XCTAssertTrue(cells.matching(NSPredicate(format: "value CONTAINS 'Closed stack of 3'")).firstMatch.waitForExistence(timeout: 10))
        keep("stacks-closed")
    }

    /// Hold, then move: everything passed is chosen, also when the menu was open already.
    @MainActor
    func testHoldAndDragSelectsARange() {
        let app = launch()
        let cells = app.collectionViews["photo-grid"].cells
        // (around half a second the menu is about to open)
        for hold in [0.45, 0.55, 0.65, 0.75, 1.3] {
            cells.element(boundBy: 1).press(forDuration: hold, thenDragTo: cells.element(boundBy: 5), withVelocity: .slow, thenHoldForDuration: 0.5)
            XCTAssertTrue(app.staticTexts["5 Selected"].firstMatch.waitForExistence(timeout: 10), "after a hold of \(hold) s")
            XCTAssertEqual(selected(app), 5)
            XCTAssertFalse(app.buttons["Color Label"].exists, "no menu")
            keep("sweep-\(hold)")
            app.buttons["select"].firstMatch.tap()
            XCTAssertTrue(app.staticTexts["5 Selected"].firstMatch.waitForNonExistence(timeout: 10))
        }
    }

    /// What was chosen stays, and a drag from a chosen photo takes it out.
    @MainActor
    func testDragsWhileSelecting() {
        let app = launch()
        app.buttons["select"].firstMatch.tap()
        let cells = app.collectionViews["photo-grid"].cells
        cells.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["1 Selected"].firstMatch.waitForExistence(timeout: 10))
        cells.element(boundBy: 2).press(forDuration: 0.6, thenDragTo: cells.element(boundBy: 4), withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(app.staticTexts["4 Selected"].firstMatch.waitForExistence(timeout: 10))
        // (chosen are 0, 2, 3 and 4)
        cells.element(boundBy: 3).press(forDuration: 0.05, thenDragTo: cells.element(boundBy: 4), withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(app.staticTexts["2 Selected"].firstMatch.waitForExistence(timeout: 10), "from a chosen photo it takes out")
        cells.element(boundBy: 3).press(forDuration: 0.05, thenDragTo: cells.element(boundBy: 4), withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(app.staticTexts["4 Selected"].firstMatch.waitForExistence(timeout: 10), "from another one it chooses")
        // Within one photo.
        let photo = cells.element(boundBy: 1)
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).press(
            forDuration: 0.05, thenDragTo: photo.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(app.staticTexts["5 Selected"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(selected(app), 5)
        keep("sweep-sideways")
    }

    /// Scrolling, pinching and the menu stay what they are, also after a hold that ended in the menu.
    @MainActor
    func testScrollingPinchingAndMenuBesideTheSweep() {
        // (without the size of `launch`, which would stay whatever the pinch does)
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-grid.style", "justified", "-photos", "200"]
        app.launch()
        XCTAssertTrue(app.staticTexts["200 photos"].firstMatch.waitForExistence(timeout: 60))
        let grid = app.collectionViews["photo-grid"]
        let first = grid.cells.element(boundBy: 0)
        func scrolls(_ when: String) {
            let name = first.label, top = first.frame.minY
            grid.swipeUp()
            XCTAssertTrue(!first.exists || first.label != name || first.frame.minY < top - 50, "scrolls \(when)")
            for _ in 0..<3 { grid.swipeDown(velocity: .fast) }
        }
        scrolls("at first")
        grid.cells.element(boundBy: 1).press(forDuration: 1.3)
        XCTAssertTrue(app.buttons["Color Label"].firstMatch.waitForExistence(timeout: 10), "the menu opens")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.6)).tap()
        XCTAssertTrue(app.buttons["Color Label"].firstMatch.waitForNonExistence(timeout: 10))
        scrolls("after the menu")

        app.buttons["select"].firstMatch.tap()
        first.tap()
        XCTAssertTrue(app.staticTexts["1 Selected"].firstMatch.waitForExistence(timeout: 10))
        scrolls("while choosing")
        XCTAssertTrue(app.staticTexts["1 Selected"].firstMatch.exists, "scrolling chooses nothing")
        let before = first.frame.height
        // (in the middle: the grid goes on under the sidebar, and so would a finger)
        grid.cells.element(boundBy: 1).pinch(withScale: 0.5, velocity: -1)
        XCTAssertLessThan(grid.cells.firstMatch.frame.height, before * 0.9, "a pinch makes the photos smaller")
        grid.cells.element(boundBy: 1).pinch(withScale: 2, velocity: 1)
        XCTAssertTrue(app.staticTexts["1 Selected"].firstMatch.exists, "nor does a pinch")
        scrolls("after a pinch")
        keep("beside-the-sweep")
    }

    /// At the lower edge the grid moves on under the finger.
    @MainActor
    func testSweepScrollsAtTheEdge() {
        let app = launch(["-photos", "400"])
        XCTAssertTrue(app.staticTexts["400 photos"].firstMatch.waitForExistence(timeout: 60))
        let grid = app.collectionViews["photo-grid"]
        let onScreen = grid.cells.count
        // (held for long: a slow simulator draws, and so scrolls, less often)
        grid.cells.element(boundBy: 1).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
            forDuration: 0.6, thenDragTo: grid.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.97)), withVelocity: .default, thenHoldForDuration: 10)
        let title = app.staticTexts.matching(NSPredicate(format: "label MATCHES '[0-9]+ Selected'")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(Int(title.label.prefix { $0.isNumber }) ?? 0, onScreen + 10)
        keep("sweep-scrolled")
    }

    @MainActor
    func testChosenPhotosGoIntoAnAlbum() {
        let app = launch()
        app.openSidebarByKey()
        let add = app.buttons["add-album"].firstMatch
        app.reveal(add)
        XCTAssertTrue(add.waitForExistence(timeout: 20), "on screen: \(app.debugDescription)")
        add.tap()
        app.buttons["New Album"].firstMatch.tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.typeText("Swept")
        app.buttons["OK"].firstMatch.tap()
        let album = app.row("album-Swept", "Swept")
        XCTAssertTrue(album.waitForExistence(timeout: 10))
        app.buttons["select"].firstMatch.tap()
        let cells = app.collectionViews["photo-grid"].cells
        cells.element(boundBy: 1).tap()
        cells.element(boundBy: 2).tap()
        XCTAssertTrue(app.staticTexts["2 Selected"].firstMatch.waitForExistence(timeout: 10))
        app.collectionViews["Sidebar"].firstMatch.swipeUp()
        // (slowly: a simulator that lags has the finger up before the photos follow it)
        cells.element(boundBy: 2).press(forDuration: 1, thenDragTo: album, withVelocity: .slow, thenHoldForDuration: 2)
        let filled = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'album-Swept' AND (label CONTAINS '2' OR value CONTAINS '2')"))
        XCTAssertTrue(filled.firstMatch.waitForExistence(timeout: 10), "both photos are in the album: \(album.debugDescription)")
    }

    /// A chosen photo goes before the one it is dropped on.
    @MainActor
    func testPhotosOfAnAlbumArePutInOrder() {
        let app = launch()
        if !app.buttons["add-album"].firstMatch.exists { app.buttons["Show Sidebar"].firstMatch.tap() }
        app.row("album-Garden", "Garden").tap()
        XCTAssertTrue(app.staticTexts["3 photos"].firstMatch.waitForExistence(timeout: 10))
        let cells = app.collectionViews["photo-grid"].cells
        let (first, last) = (cells.element(boundBy: 0).label, cells.element(boundBy: 2).label)
        app.buttons["select"].firstMatch.tap()
        cells.element(boundBy: 2).tap()
        XCTAssertTrue(app.staticTexts["1 Selected"].firstMatch.waitForExistence(timeout: 10))
        cells.element(boundBy: 2).press(forDuration: 1, thenDragTo: cells.element(boundBy: 0), withVelocity: .slow, thenHoldForDuration: 0.5)
        let moved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in cells.element(boundBy: 0).label == last }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [moved], timeout: 10), .completed, "was \(first), \(last); is \(cells.allElementsBoundByIndex.map(\.label))")
        keep("album-order")
    }

    @MainActor
    func testDeletedAlbumComesBackWithUndo() {
        let app = launch()
        if !app.buttons["add-album"].firstMatch.exists { app.buttons["Show Sidebar"].firstMatch.tap() }
        let album = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'album-'")).firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 10))
        let name = album.identifier
        album.press(forDuration: 1.2)
        keep("album-menu")
        let delete = app.buttons.matching(NSPredicate(format: "label IN {'Delete Album', 'Delete Folder'}")).firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 10))
        // (a tap while the menu still opens is lost)
        for _ in 0..<3 where delete.exists {
            delete.tap()
            _ = delete.waitForNonExistence(timeout: 10)
        }
        XCTAssertTrue(app.descendants(matching: .any)[name].firstMatch.waitForNonExistence(timeout: 10))
        // (beside the sidebar of an upright iPad mini, the system puts it into a menu of its own)
        if !app.buttons["more"].firstMatch.exists { app.navigationBars.buttons["TopOverflowBarButtonItem"].firstMatch.tap() }
        keep("more-in-a-narrow-window")
        app.buttons.matching(NSPredicate(format: "identifier == 'more' OR label == 'More'")).allElementsBoundByIndex.last?.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Undo'")).firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)[name].firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor
    func testSmartAlbum() {
        let app = launch()
        if !app.buttons["add-album"].firstMatch.exists { app.buttons["Show Sidebar"].firstMatch.tap() }
        app.buttons["add-album"].firstMatch.tap()
        app.buttons["New Smart Album…"].firstMatch.tap()
        let name = app.textFields["smart-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText("Good Ones")
        keep("smart-album")
        app.buttons["smart-save"].tap()
        XCTAssertTrue(app.row("album-Good Ones", "Good Ones").waitForExistence(timeout: 10))
    }

    @MainActor
    func testLabelNames() {
        let app = launch()
        app.buttons["more"].firstMatch.tap()
        app.buttons["Color Label Names…"].firstMatch.tap()
        let blue = app.textFields["label-name-blue"]
        XCTAssertTrue(blue.waitForExistence(timeout: 10))
        blue.tap()
        blue.typeText("Print")
        keep("label-names")
        app.buttons["label-names-done"].tap()
        app.collectionViews["photo-grid"].cells.element(boundBy: 0).press(forDuration: 1.2)
        app.buttons["Color Label"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Print"].firstMatch.waitForExistence(timeout: 10))
    }

    /// Into the editor and back to the same place, in portrait too.
    @MainActor
    func testOpenAPhotoAndComeBack() {
        let app = launch()
        let cell = app.collectionViews["photo-grid"].cells.element(boundBy: 4)
        let place = cell.frame
        cell.tap()
        XCTAssertTrue(app.collectionViews["filmstrip"].waitForExistence(timeout: 30))
        // (dragging down on the photo belongs to the editor: it must not close it)
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.3))
        middle.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.8)))
        XCTAssertTrue(app.collectionViews["filmstrip"].exists)
        keep("editor-from-grid")
        app.goBack()
        XCTAssertTrue(app.collectionViews["photo-grid"].waitForExistence(timeout: 10))
        XCTAssertEqual(cell.frame.midY, place.midY, accuracy: 60)
    }

    @MainActor
    func testPortrait() {
        XCUIDevice.shared.orientation = .portrait
        let app = launch()
        app.buttons["select"].firstMatch.tap()
        let cells = app.collectionViews["photo-grid"].cells
        cells.element(boundBy: 0).tap()
        cells.element(boundBy: 1).tap()
        XCTAssertTrue(app.buttons["quick-adjust"].firstMatch.waitForExistence(timeout: 10))
        keep("portrait-selecting")
        app.buttons["compare"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["cull-photo"].firstMatch.waitForExistence(timeout: 30))
        keep("portrait-compare")
    }
}
