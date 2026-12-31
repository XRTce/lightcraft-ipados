import XCTest

/// Export to Immich, the sync page, the outbox and a second device, with a server in memory that this process runs.
final class SyncUITests: XCTestCase {
    private var server: StandInImmich!

    override func setUpWithError() throws {
        continueAfterFailure = false
        server = try StandInImmich()
    }
    override func tearDown() { server.stop() }

    @MainActor
    func testExportIntoANewAlbumAndShareIt() throws {
        let app = launch(["-demo"])
        openPhoto(app)
        XCTAssertTrue(app.sliders["Exposure"].waitForExistence(timeout: 60))
        openExport(app)
        rename(app, "Wedding")
        app.swipeUp()
        app.swipeUp()
        for _ in 0..<4 { app.swipeDown(velocity: .slow) }
        XCTAssertEqual(app.textFields["export-immich-name"].value as? String, "Wedding", "kept while it was out of sight")
        try audit(app, "immich-export")
        app.buttons["export-start"].tap()
        let sent = app.alerts["Sent to Immich"]
        XCTAssertTrue(sent.waitForExistence(timeout: 60))
        XCTAssertEqual(server.read { $0.album("Wedding")?.assets.count }, 1)
        keep("immich-sent")
        sent.buttons["Copy Link…"].tap()
        XCTAssertTrue(app.buttons["link-copy"].waitForExistence(timeout: 20))
        try audit(app, "immich-link", onGlass: true)
        app.buttons["link-copy"].tap()
        wait("a link") { [server] in server!.read { $0.links.count } == 1 }

        // once more after an edit: it takes the earlier one's place
        XCTAssertTrue(app.buttons["link-copy"].waitForNonExistence(timeout: 10))
        app.sliders["Exposure"].firstMatch.dragThumb(by: 0.2)
        openExport(app)
        let again = any(app, "export-immich-again")
        XCTAssertTrue(again.waitForExistence(timeout: 20), "the app knows that it was exported there")
        let album = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'export-immich-album' AND label CONTAINS 'Wedding'")).firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 20), "into the same album")
        keep("immich-again")
        app.buttons["export-start"].tap()
        XCTAssertTrue(sent.waitForExistence(timeout: 60))
        XCTAssertEqual(server.read { state in state.album("Wedding")?.assets.count { state.assets[$0]?.isTrashed == false } }, 1, "replaced, not added")
        XCTAssertEqual(server.read { $0.assets.values.count { $0.isTrashed } }, 1)
    }

    @MainActor
    func testSignInMakesAKeyOfItsOwn() throws {
        let app = launch(["-demo"], knowsServer: false)
        openSettings(app, "settings-sync")
        app.buttons["sync-sign-in"].tap()
        let address = app.textFields["server-address"], go = app.buttons["server-sign-in"]
        XCTAssertTrue(address.waitForExistence(timeout: 20))
        XCTAssertFalse(go.isEnabled, "not without an address")
        address.tap()
        address.typeText(server.address)
        XCTAssertTrue(any(app, "server-unprotected").waitForExistence(timeout: 10))
        app.reveal(go)
        try audit(app, "sign-in", onGlass: true)
        go.tap()
        let enter = app.links["Sign In as Anna"].firstMatch
        XCTAssertTrue(enter.waitForExistence(timeout: 60), "the page of the sign-in service")
        keep("sign-in-page")
        enter.tap()
        XCTAssertTrue(app.buttons["sync-on"].firstMatch.waitForExistence(timeout: 60))
        XCTAssertEqual(server.read { $0.keys.values.map { $0.rights.contains("asset.delete") } }, [true])
        XCTAssertEqual(server.read { $0.keys.values.first?.name.hasPrefix("LightCraft iP") }, true)
        XCTAssertEqual(server.read { $0.sessions.count }, 0, "signed out")

        // again, on a server without a sign-in service, and without the right to delete
        server.change { $0.hasBrowser = false }
        app.goBack()
        openPage(app, "settings-servers")
        any(app, "server").press(forDuration: 1.2)
        app.buttons["Sign In Again…"].firstMatch.tap()
        XCTAssertTrue(go.waitForExistence(timeout: 20))
        any(app, "server-may-replace").switches.firstMatch.tap()
        go.tap()
        let email = app.textFields["server-email"], password = app.secureTextFields["server-password"]
        XCTAssertTrue(email.waitForExistence(timeout: 20))
        email.tap()
        email.typeText("anna@example.com")
        password.tap()
        password.typeText("wrong")
        go.tap()
        XCTAssertTrue(any(app, "server-problem").waitForExistence(timeout: 20))
        try audit(app, "sign-in-password", onGlass: true)
        password.tap()
        password.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5) + "right")
        go.tap()
        XCTAssertTrue(go.waitForNonExistence(timeout: 30))
        XCTAssertEqual(server.read { $0.keys.values.map { $0.rights.contains("asset.delete") } }, [false], "one key, the new one")
        XCTAssertEqual(server.read { $0.sessions.count }, 0)
    }

    @MainActor
    func testAnExportWaitsForTheServer() throws {
        server.fail("POST /assets", .status(503, "Busy"), times: 100)
        let app = launch(["-demo"])
        openPhoto(app)
        XCTAssertTrue(app.sliders["Exposure"].waitForExistence(timeout: 60))
        openExport(app)
        rename(app, "Later")
        app.buttons["export-start"].tap()
        XCTAssertTrue(app.buttons["export-start"].waitForNonExistence(timeout: 60))
        app.typeKey("g", modifierFlags: [])
        openSettings(app, "settings-outbox")
        XCTAssertTrue(app.staticTexts["Later"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["0 of 1 sent"].firstMatch.waitForExistence(timeout: 20), "kept until the server takes it")
        XCTAssertEqual(server.read { $0.assets.count }, 0)
        try audit(app, "immich-outbox")
        server.change { $0.failures = [] }
        // (it is tried again by itself, or at once by hand)
        if any(app, "outbox-retry").waitForExistence(timeout: 5) { any(app, "outbox-retry").tap() }
        wait("arrived", 90) { [server] in server!.read { $0.album("Later")?.assets.count } == 1 }
        keep("immich-outbox-done")
    }

    @MainActor
    func testTurnOnSyncAndGoOnOnASecondDevice() throws {
        let home = try TestMedia.folder("Sync")
        defer { try? FileManager.default.removeItem(at: home) }
        func library(_ name: String) -> [String] { ["-testLibrary", home.appending(path: name).path(percentEncoded: false)] }
        let card = home.appending(path: "Card")
        try FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
        for n in 0..<4 { try TestMedia.photo(n, in: card) }

        var app = launch(library("First") + ["-importFrom", card.path(percentEncoded: false)], cells: false)
        XCTAssertTrue(app.buttons["Import 4"].waitForExistence(timeout: 90))
        app.buttons["import-start"].tap()
        XCTAssertTrue(app.alerts["Import"].waitForExistence(timeout: 90))
        app.alerts.buttons["OK"].tap()
        openSettings(app, "settings-sync")
        XCTAssertTrue(app.buttons["sync-on"].firstMatch.waitForExistence(timeout: 20))
        try audit(app, "sync-off")
        app.buttons["sync-on"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Send All"].firstMatch.waitForExistence(timeout: 20))
        keep("sync-question")
        app.buttons["Send All"].firstMatch.tap()
        XCTAssertTrue(any(app, "sync-there").waitForExistence(timeout: 20))
        wait("all originals", 60) { [server] in server!.read { $0.assets.values.count { $0.name.hasPrefix("IMG_") } } == 4 }
        XCTAssertTrue(app.staticTexts["In Immich, 4"].firstMatch.waitForExistence(timeout: 30))
        try audit(app, "sync-on")
        app.goBack()
        app.buttons["settings-done"].tap()
        openPhoto(app)
        let exposure = app.sliders["Exposure"].firstMatch
        XCTAssertTrue(exposure.waitForExistence(timeout: 60))
        let untouched = exposure.value as? String
        exposure.dragThumb(by: 0.2)
        let edited = exposure.value as? String
        XCTAssertNotEqual(edited, untouched)
        wait("the edit", 30) { [server] in server!.read { $0.assets.values.contains { $0.metadata.keys.contains { $0.hasSuffix(".develop") } } } }
        app.buttons["tool-info"].firstMatch.tap()
        XCTAssertTrue(any(app, "info-sync").waitForExistence(timeout: 20))
        keep("sync-info")
        app.terminate()

        // (a Mac with LightCraft Link, as Immich tells of it; that it is connected is said by the argument)
        server.change { state in
            guard let board = state.named("LightCraft-sync.png").first?.id else { return }
            state.assets[board]?.metadata["io.github.xrtce.lightcraft.device.mac"] = ["v": 1, "name": "MacBook", "kind": "Mac", "time": Date.now.formatted(.iso8601), "count": 0, "complete": 0, "changes": [String: Any]()]
        }
        app = launch(library("Second") + ["-testSync", "YES", "-testConnected", "YES"], cells: false)
        app.openSidebarByKey()
        let mac = any(app, "connected-device")
        XCTAssertTrue(mac.waitForExistence(timeout: 30), "the sidebar shows who is connected")
        XCTAssertTrue(mac.label.contains("MacBook") && mac.label.contains("Connected"), mac.label)
        keep("connected-sidebar")
        openSettings(app, "settings-sync")
        let device = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'sync-device' AND label CONTAINS 'MacBook'")).firstMatch
        app.reveal(device)
        XCTAssertTrue(device.label.contains("Connected"), device.label)
        XCTAssertFalse(any(app, "sync-none-near").exists)
        try audit(app, "sync-connected", onGlass: true)
        app.goBack()
        app.buttons["settings-done"].tap()
        app.openSidebarByKey()
        let place = app.row("place-immich", "In Immich")
        XCTAssertTrue(place.waitForExistence(timeout: 30))
        place.tap()
        let remote = app.buttons.matching(identifier: "remote-photo")
        XCTAssertTrue(remote.element(boundBy: 3).waitForExistence(timeout: 30))
        app.buttons["Select All"].firstMatch.tap()
        // (the names come one after another)
        XCTAssertTrue(remote.matching(NSPredicate(format: "label BEGINSWITH 'IMG_'")).element(boundBy: 3).waitForExistence(timeout: 20))
        try audit(app, "immich-place", onGlass: true)
        app.buttons["remote-download"].firstMatch.tap()
        app.buttons["remote-originals"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Everything Is Here"].waitForExistence(timeout: 60))
        app.openSidebarByKey()
        let all = app.staticTexts["All Photos"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 20))
        all.tap()
        openPhoto(app)
        XCTAssertTrue(exposure.waitForExistence(timeout: 60))
        keep("sync-second-device")
        XCTAssertEqual(exposure.value as? String, edited, "the edit came with it")
    }

    /// Photos that were here before the sync: some chosen in the library, then the rest from the settings.
    @MainActor
    func testPhotosThatWereHereBeforeAreSentTogether() throws {
        let home = try TestMedia.folder("Before")
        defer { try? FileManager.default.removeItem(at: home) }
        let card = home.appending(path: "Card")
        try FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
        for n in 0..<5 { try TestMedia.photo(n, in: card) }
        let app = launch(["-testLibrary", home.appending(path: "Library").path(percentEncoded: false), "-importFrom", card.path(percentEncoded: false)], cells: false)
        XCTAssertTrue(app.buttons["Import 5"].waitForExistence(timeout: 90))
        app.buttons["import-start"].tap()
        XCTAssertTrue(app.alerts["Import"].waitForExistence(timeout: 90))
        app.alerts.buttons["OK"].tap()
        openSettings(app, "settings-sync")
        app.buttons["sync-on"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Only New Ones"].firstMatch.waitForExistence(timeout: 20))
        app.buttons["Only New Ones"].firstMatch.tap()
        let rest = app.buttons["sync-send-left"].firstMatch
        XCTAssertTrue(rest.waitForExistence(timeout: 30))
        // (longer than the screen: what its edges hide is looked at in the other place)
        try audit(app, "sync-left", cutAtEdges: true)
        app.reveal(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Immich alone is no backup'")).firstMatch)
        app.collectionViews.allElementsBoundByIndex.last?.swipeUp()
        try audit(app, "sync-left-end", cutAtEdges: true)
        app.reveal(rest, down: true)
        app.goBack()
        app.buttons["settings-done"].tap()
        if app.buttons["settings"].firstMatch.exists { app.typeKey("l", modifierFlags: [.command, .shift]) }
        XCTAssertTrue(app.buttons["settings"].firstMatch.waitForNonExistence(timeout: 10))

        app.buttons["select"].firstMatch.tap()
        let cells = app.descendants(matching: .any).matching(identifier: "photo-cell")
        for n in 0..<3 { cells.element(boundBy: n).tap() }
        app.buttons["actions"].firstMatch.tap()
        let send = app.buttons["Send to Immich"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 20))
        keep("send-chosen")
        send.tap()
        // (the server also has the sync's own pictures)
        func sent() -> Int { server.read { $0.assets.values.count { !$0.name.hasPrefix("LightCraft-") } } }
        for _ in 0..<60 where sent() < 3 { sleep(1) }
        XCTAssertEqual(sent(), 3, "only the chosen ones")

        openSettings(app, "settings-sync")
        XCTAssertTrue(rest.waitForExistence(timeout: 20))
        rest.tap()
        app.buttons["Send All"].firstMatch.tap()
        XCTAssertTrue(rest.waitForNonExistence(timeout: 30))
        for _ in 0..<90 where sent() < 5 { sleep(1) }
        XCTAssertEqual(sent(), 5)
    }

    /// Asked where to delete: only the original, the photo here, or in Immich too.
    @MainActor
    func testTheRingShowsHowFarTheUploadsAre() throws {
        let home = try TestMedia.folder("Ring")
        defer { try? FileManager.default.removeItem(at: home) }
        let card = home.appending(path: "Card")
        try FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
        let names = try (0..<4).map { try TestMedia.photo($0, in: card).lastPathComponent }
        server.change { ($0.isSlow, $0.passes) = (true, names[0]) }
        let app = launch(["-testLibrary", home.appending(path: "Library").path(percentEncoded: false), "-importFrom", card.path(percentEncoded: false), "-testSync", "YES"], cells: false)
        XCTAssertTrue(app.buttons["Import 4"].waitForExistence(timeout: 90))
        app.buttons["import-start"].tap()
        XCTAssertTrue(app.alerts["Import"].waitForExistence(timeout: 90))
        app.alerts.buttons["OK"].tap()
        let ring = app.buttons["activity"].firstMatch
        if !ring.waitForExistence(timeout: 5) { app.buttons["Show Sidebar"].firstMatch.tap() }
        XCTAssertTrue(ring.waitForExistence(timeout: 60))
        wait("three left") { (ring.value as? String)?.contains("3 photos left") == true }
        XCTAssertEqual((ring.value as? String)?.contains("100"), false, "not full before all are there")
        keep("activity-ring")
        ring.tap()
        XCTAssertTrue(app.staticTexts["Sending originals: 3 photos left"].waitForExistence(timeout: 20))
        keep("activity-list")
        app.descendants(matching: .any)["PopoverDismissRegion"].firstMatch.tap()
        server.change { $0.isSlow = false }
        XCTAssertTrue(ring.waitForNonExistence(timeout: 60), "gone when all are there")
    }

    @MainActor
    func testDeletingAsksWhere() throws {
        let home = try TestMedia.folder("Where")
        defer { try? FileManager.default.removeItem(at: home) }
        let card = home.appending(path: "Card")
        try FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
        for n in 0..<4 { try TestMedia.photo(n, in: card) }
        let app = launch(["-testLibrary", home.appending(path: "Library").path(percentEncoded: false), "-importFrom", card.path(percentEncoded: false), "-testSync", "YES"], cells: false)
        XCTAssertTrue(app.buttons["Import 4"].waitForExistence(timeout: 90))
        app.buttons["import-start"].tap()
        XCTAssertTrue(app.alerts["Import"].waitForExistence(timeout: 90))
        app.alerts.buttons["OK"].tap()
        let cells = app.descendants(matching: .any).matching(identifier: "photo-cell")
        func marked(_ text: String) -> Int { cells.matching(NSPredicate(format: "value CONTAINS %@", text)).count }
        for _ in 0..<60 where marked("Here and in Immich") < 4 { sleep(1) }
        XCTAssertEqual(marked("Here and in Immich"), 4)
        func trashed() -> Int { server.read { $0.assets.values.count { $0.isTrashed } } }
        func delete(_ choice: String) {
            app.buttons["select"].firstMatch.tap()
            cells.element(boundBy: 0).tap()
            app.buttons["delete-selected"].firstMatch.tap()
            let alert = app.alerts.firstMatch
            XCTAssertTrue(alert.waitForExistence(timeout: 20))
            keep("delete-where")
            alert.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", choice)).firstMatch.tap()
            XCTAssertTrue(alert.waitForNonExistence(timeout: 10))
            if app.buttons["select"].firstMatch.label == "Done" { app.buttons["select"].firstMatch.tap() }
        }
        delete("Cancel")
        XCTAssertEqual(cells.count, 4)
        delete("Free Up Space")
        for _ in 0..<60 where marked("Only in Immich") < 1 { sleep(1) }
        XCTAssertEqual(marked("Only in Immich"), 1)
        XCTAssertEqual(cells.count, 4, "the photo stays")
        keep("three-places")
        // opened: the small copy at once, then the original
        // (it waits at the server until the notice was seen: a slow Mac looks too late otherwise)
        server.change { $0.holdsOriginals = true }
        cells.matching(NSPredicate(format: "value CONTAINS 'Only in Immich'")).firstMatch.tap()
        XCTAssertTrue(any(app, "offline-notice").waitForExistence(timeout: 30))
        server.change { $0.holdsOriginals = false }
        XCTAssertTrue(any(app, "offline-notice").waitForNonExistence(timeout: 60))
        app.goBack()
        for _ in 0..<30 where marked("Here and in Immich") < 4 { sleep(1) }
        XCTAssertEqual(marked("Here and in Immich"), 4)

        delete(UIDevice.current.userInterfaceIdiom == .phone ? "Delete on iPhone and in Immich" : "Delete on iPad and in Immich")
        for _ in 0..<60 where trashed() < 1 { sleep(1) }
        XCTAssertEqual(trashed(), 1)
        XCTAssertEqual(cells.count, 3)
        app.buttons["select"].firstMatch.tap()
        cells.element(boundBy: 0).tap()
        app.buttons["delete-selected"].firstMatch.tap()
        app.alerts.buttons[UIDevice.current.userInterfaceIdiom == .phone ? "Delete on iPhone" : "Delete on iPad"].tap()
        for _ in 0..<30 where cells.count > 2 { sleep(1) }
        sleep(5)
        XCTAssertEqual(trashed(), 1, "the other one stays in Immich")
    }

    /// Pictures of other apps that are in Immich already: seen under “Everything”, and here by themselves once that is chosen.
    @MainActor
    func testALibraryThatIsInImmichAlreadyComesByItself() throws {
        let home = try TestMedia.folder("Existing")
        defer { try? FileManager.default.removeItem(at: home) }
        for n in 0..<3 {
            let data = try Data(contentsOf: TestMedia.photo(n, in: home))
            server.change { $0.assets[UUID().uuidString.lowercased()] = .init(name: "Phone \(n).jpg", data: data) }
        }
        let app = launch(["-testLibrary", home.appending(path: "Library").path(percentEncoded: false), "-testSync", "YES"], cells: false)
        app.openSidebarByKey()
        let place = app.row("place-immich", "In Immich")
        XCTAssertTrue(place.waitForExistence(timeout: 30))
        place.tap()
        XCTAssertTrue(app.staticTexts["Everything Is Here"].waitForExistence(timeout: 60), "none of them is of another device")
        any(app, "remote-scope").buttons["Everything"].tap()
        XCTAssertTrue(app.buttons.matching(identifier: "remote-photo").matching(NSPredicate(format: "label BEGINSWITH 'Phone'")).element(boundBy: 2).waitForExistence(timeout: 30))
        try audit(app, "immich-everything", onGlass: true)

        openSettings(app, "settings-sync")
        let gets = any(app, "sync-gets")
        app.reveal(gets)
        gets.tap()
        app.buttons["Everything in Immich"].firstMatch.tap()
        XCTAssertTrue(app.switches["sync-gets-originals"].firstMatch.waitForExistence(timeout: 20))
        try audit(app, "sync-gets")
        app.goBack()
        app.buttons["settings-done"].tap()
        app.openSidebarByKey()
        let all = app.staticTexts["All Photos"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 20))
        all.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "photo-cell").element(boundBy: 2).waitForExistence(timeout: 90), "all three came by themselves")
        keep("immich-came")
    }

    @MainActor
    func testTheNewScreensInGerman() {
        let app = launch(["-demo", "-testSync", "YES", "-AppleLanguages", "(de)", "-AppleLocale", "de_DE"])
        openSettings(app, "settings-sync")
        XCTAssertTrue(any(app, "sync-there").waitForExistence(timeout: 20))
        keep("de-sync-on")
        for n in 1...3 { app.swipeUp(); keep("de-sync-below-\(n)") }
        app.goBack()
        app.buttons["settings-done"].tap()
        openPhoto(app)
        XCTAssertTrue(app.sliders["Belichtung"].waitForExistence(timeout: 60))
        openExport(app)
        keep("de-immich-export")
    }

    // MARK: Helpers

    @MainActor private func any(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    @MainActor
    private func launch(_ arguments: [String], cells: Bool = true, knowsServer: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments + ["-photoServers", "none"] + (knowsServer ? ["-testServer", server.address] : [])
        app.launch()
        if cells { XCTAssertTrue(any(app, "photo-cell").waitForExistence(timeout: 60)) }
        return app
    }

    @MainActor
    private func openSettings(_ app: XCUIApplication, _ page: String) {
        app.openSidebarByKey()
        XCTAssertTrue(app.buttons["settings"].firstMatch.waitForExistence(timeout: 20))
        app.buttons["settings"].firstMatch.tap()
        openPage(app, page)
    }

    @MainActor
    private func openPage(_ app: XCUIApplication, _ page: String) {
        let row = app.buttons[page].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        app.reveal(row)
        row.tap()
    }

    /// (an open sidebar lies over the first photo when the iPad is upright)
    @MainActor
    private func openPhoto(_ app: XCUIApplication) {
        if app.buttons["settings"].firstMatch.exists { app.typeKey("l", modifierFlags: [.command, .shift]) }
        XCTAssertTrue(app.buttons["settings"].firstMatch.waitForNonExistence(timeout: 10))
        any(app, "photo-cell").tap()
    }

    @MainActor
    private func openExport(_ app: XCUIApplication) {
        app.openExportByKey()
        app.segmentedControls["export-destination"].buttons["Immich"].tap()
        XCTAssertTrue(any(app, "export-immich-album").waitForExistence(timeout: 20))
    }

    @MainActor
    private func rename(_ app: XCUIApplication, _ name: String) {
        let field = app.textFields["export-immich-name"]
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        field.tap()
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: (field.value as? String ?? "").count) + name + "\n")
        // (the field can be a moment behind the keys, but no letter may be lost)
        _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in field.value as? String == name }, object: nil)], timeout: 10)
        XCTAssertEqual(field.value as? String, name)
    }

    @MainActor
    private func wait(_ what: String, _ seconds: TimeInterval = 20, _ isTrue: @escaping @Sendable () -> Bool) {
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in isTrue() }, object: nil)], timeout: seconds), .completed, what)
    }

    @MainActor
    private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// All findings of a screen at once. How large text fares is left to AccessibilityTests: iPadOS 27 reports the system's own buttons, rows and fields.
    /// `cutAtEdges`: leaves out what lies under the upper or lower edge of the list, where nobody can read it. The caller scrolls and looks again.
    /// `onGlass`: the audit takes the black titles of the system's glass buttons and sidebar for too pale. These screens were looked at instead.
    @MainActor
    private func audit(_ app: XCUIApplication, _ screen: String, onGlass: Bool = false, cutAtEdges: Bool = false) throws {
        // (contrast is measured on the screen: not while something still slides or fades)
        sleep(2)
        keep(screen)
        var found: [String] = []
        let height = app.frame.height
        try app.performAccessibilityAudit(for: XCUIAccessibilityAuditType.all.subtracting(onGlass ? [.dynamicType, .textClipped, .contrast, .elementDetection] : [.dynamicType, .textClipped])) { issue in
            // (the export sheet's other rows are AccessibilityTests' matter)
            if screen == "immich-export", issue.element?.identifier.hasPrefix("export-immich") != true { return true }
            if cutAtEdges, let element = issue.element, element.frame.minY < 120 || element.frame.maxY > height - 60, !element.isHittable { return true }
            if issue.auditType == .sufficientElementDescription, ["JPG", "JPEG"].contains(issue.element?.label.uppercased().split(separator: ".").last) { return true }
            found.append("\(issue.compactDescription): \(issue.element.map { "'\($0.label)' '\($0.identifier)' \($0.frame)" } ?? "?") \(issue.detailedDescription)")
            return true
        }
        XCTAssert(found.isEmpty, "\(screen):\n\(found.joined(separator: "\n"))")
    }
}
