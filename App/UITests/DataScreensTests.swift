import Network
import XCTest

/// People, map, keywords, settings and the screens for a library or server that fails, on the demo library.
@MainActor
final class DataScreensTests: XCTestCase {
    private func launch(_ arguments: [String] = ["-demo"]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments + ["-photoServers", "none", "-hiddenPeople", "()"]
        app.launch()
        return app
    }

    private func any(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    private func tap(_ element: XCUIElement, _ timeout: TimeInterval = 30, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "\(element)", file: file, line: line)
        element.tap()
    }

    /// Tap once it stands still: a sheet slides when the keyboard comes, and a touch on a moving button is dropped.
    private func tapAtRest(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 20))
        var last = CGRect.null
        let rests = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            MainActor.assumeIsolated {
                let now = element.frame
                defer { last = now }
                return now == last
            }
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [rests], timeout: 20), .completed)
        element.tap()
    }

    private func open(_ place: String, in app: XCUIApplication) {
        XCTAssertTrue(any(app, "photo-cell").waitForExistence(timeout: 60))
        let row = app.row(place, place == "place-people" ? "People" : "Map")
        if !row.exists { app.buttons["Show Sidebar"].firstMatch.tap() }
        tap(row)
    }

    private func openSettings(_ page: String, in app: XCUIApplication) {
        XCTAssertTrue(any(app, "photo-cell").waitForExistence(timeout: 60))
        if !app.buttons["settings"].firstMatch.exists { app.buttons["Show Sidebar"].firstMatch.tap() }
        tap(app.buttons["settings"].firstMatch)
        tap(any(app, page))
    }

    private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testNameAndHidePeople() {
        let app = launch()
        open("place-people", in: app)
        let people = app.buttons.matching(identifier: "person")
        XCTAssertTrue(people.firstMatch.waitForExistence(timeout: 30))
        XCTAssertEqual(people.count, 2)
        keep("people")

        let face = app.buttons["Face without a name"].firstMatch
        tap(face)
        tap(app.buttons["name-faces"])
        let name = app.textFields["person-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.typeText("Carl\n")
        let carl = people.matching(NSPredicate(format: "label CONTAINS 'Carl'")).firstMatch
        XCTAssertTrue(carl.waitForExistence(timeout: 20))
        XCTAssertTrue(face.waitForNonExistence(timeout: 10))

        carl.press(forDuration: 1)
        tap(app.buttons["Hide"].firstMatch)
        XCTAssertTrue(carl.waitForNonExistence(timeout: 10))
    }

    func testMergeTwoPeople() {
        let app = launch()
        open("place-people", in: app)
        let people = app.buttons.matching(identifier: "person")
        tap(people.matching(NSPredicate(format: "label CONTAINS 'Berta'")).firstMatch)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label MATCHES '1 Faces?'")).firstMatch.waitForExistence(timeout: 20))
        keep("person")
        tap(app.buttons["More"].firstMatch)
        tap(app.buttons["Rename or Merge…"].firstMatch)
        tap(app.buttons["Ada"].firstMatch)
        tap(app.buttons["Merge"].firstMatch)
        XCTAssertTrue(app.staticTexts["3 Faces"].firstMatch.waitForExistence(timeout: 20))
    }

    func testPinsShowTheirPhotosInTheGrid() {
        let app = launch()
        open("place-map", in: app)
        let pins = any(app, "photo-map").buttons.matching(NSPredicate(format: "label MATCHES '[0-9]+ photos?'"))
        XCTAssertTrue(pins.firstMatch.waitForExistence(timeout: 30))
        keep("map")
        let cluster = pins.matching(NSPredicate(format: "NOT label BEGINSWITH '1 '")).firstMatch
        let count = Int(cluster.label.prefix { $0.isNumber }) ?? 0
        XCTAssertGreaterThan(count, 1, "close photos share a pin")
        cluster.tap()
        XCTAssertTrue(app.buttons["map-show"].waitForExistence(timeout: 10))
        keep("map-chosen")
        app.buttons["map-show"].tap()
        XCTAssertTrue(app.buttons["map-show"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.buttons["remove-filter-only"].firstMatch.waitForExistence(timeout: 20), "the grid is narrowed to the pin's photos, and says so")
        keep("map-grid")
    }

    func testSaveAPlace() {
        let app = launch()
        open("place-map", in: app)
        tap(app.buttons["map-places"])
        tap(app.buttons["places-add"])
        tap(app.buttons["place-add"])
        let name = app.textFields["place-name"]
        tap(name)
        name.typeText("Home")
        keep("place-form")
        app.buttons["place-save"].tap()
        XCTAssertTrue(app.buttons["place-Home"].waitForExistence(timeout: 20))
        keep("places")
        app.buttons["place-Home"].tap()
        XCTAssertTrue(app.buttons["map-track"].waitForExistence(timeout: 10))
        tap(app.buttons["map-track"])
        XCTAssertTrue(app.buttons["track-choose"].waitForExistence(timeout: 10))
        keep("track")
    }

    func testManageKeywords() {
        let app = launch()
        openSettings("settings-metadata", in: app)
        XCTAssertTrue(any(app, "settings-keywords").waitForExistence(timeout: 20))
        keep("metadata-settings")
        any(app, "settings-keywords").tap()
        tap(app.buttons["keyword-new"])
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.typeText("Zebra")
        app.alerts.buttons["Add"].tap()
        let zebra = app.buttons["keyword-Zebra"]
        XCTAssertTrue(zebra.waitForExistence(timeout: 20))
        keep("keywords")
        zebra.tap()
        let synonyms = any(app, "keyword-synonyms")
        tap(synonyms)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        synonyms.typeText("Quagga")
        keep("keyword-form")
        tapAtRest(app.buttons["keyword-save"])
        XCTAssertTrue(app.buttons["keyword-save"].waitForNonExistence(timeout: 10))

        zebra.swipeLeft()
        // (the row keeps a "Delete" without a place beside the one that shows)
        let delete = app.buttons.matching(identifier: "Delete")
        let shows = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in MainActor.assumeIsolated { delete.allElementsBoundByIndex.contains { $0.isHittable } } }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [shows], timeout: 20), .completed)
        delete.allElementsBoundByIndex.first { $0.isHittable }?.tap()
        XCTAssertTrue(app.staticTexts["Delete “Zebra”?"].waitForExistence(timeout: 10))
        delete.allElementsBoundByIndex.last { $0.isHittable }?.tap()
        XCTAssertTrue(zebra.waitForNonExistence(timeout: 20))
    }

    /// What the engine refuses is told over the sheet it was asked in, in words.
    func testARefusalIsToldOverASheet() {
        let app = launch()
        openSettings("settings-metadata", in: app)
        tap(any(app, "settings-keywords"))
        tap(app.buttons["keyword-new"])
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.typeText("Zebra*")
        app.alerts.buttons["Add"].tap()
        let alert = app.alerts["Something went wrong"]
        XCTAssertTrue(alert.waitForExistence(timeout: 20))
        XCTAssertTrue(alert.staticTexts.allElementsBoundByIndex.contains { $0.label.hasPrefix("Keyword names can't end") })
        keep("refusal")
        alert.buttons["OK"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.buttons["keyword-new"].exists, "the sheet is still open")
    }

    /// Between the map, the editor and People, in every direction: SwiftUI stops the app when a stack is replaced wrongly.
    func testAPhotoIsShownInTheMap() {
        let app = launch()
        open("place-map", in: app)
        let pins = any(app, "photo-map").buttons.matching(NSPredicate(format: "label MATCHES '[0-9]+ photos?'"))
        tap(pins.firstMatch)
        tap(any(app, "map-thumbnail"))
        tap(app.buttons["tool-info"], 60)
        let more = app.buttons["place-more"]
        for _ in 0..<8 where !more.isHittable { app.scrollViews["info-panel"].firstMatch.swipeUp() }
        tap(more)
        tap(app.buttons["place-map"])
        XCTAssertTrue(app.staticTexts["1 photo"].firstMatch.waitForExistence(timeout: 30), "the photo is chosen on the map")
        // (seen from afar the pins gather; close to the photo each stands alone)
        let gathered = pins.matching(NSPredicate(format: "NOT label BEGINSWITH '1 '"))
        let near = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in MainActor.assumeIsolated { gathered.count == 0 && pins.count > 0 } }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [near], timeout: 20), .completed, "the map goes to the photo")
        keep("map-photo")
        // (above a map XCTest calls nothing hittable)
        any(app, "map-thumbnail").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["tool-info"].waitForExistence(timeout: 30))
        tap(app.buttons["Show Sidebar"].firstMatch)
        tap(app.row("place-people", "People"))
        XCTAssertTrue(app.buttons["person"].firstMatch.waitForExistence(timeout: 30))
    }

    /// The boxes of one photo's faces, reached from a person: naming one and removing one.
    func testFaceBoxesOfAPhoto() {
        let app = launch()
        open("place-people", in: app)
        tap(app.buttons.matching(identifier: "person").matching(NSPredicate(format: "label CONTAINS 'Ada'")).firstMatch)
        tap(app.buttons["Show Photos"].firstMatch)
        XCTAssertTrue(app.buttons["remove-filter-person"].firstMatch.waitForExistence(timeout: 20))
        // (of the two photos one has another face as well)
        let boxes = app.descendants(matching: .any).matching(identifier: "face-box")
        tap(any(app, "photo-cell"))
        tap(app.buttons["tool-info"], 60)
        let edit = app.buttons["faces-edit"]
        for _ in 0..<6 where !edit.isHittable { app.scrollViews["info-panel"].firstMatch.swipeUp() }
        keep("info-people")
        tap(edit)
        XCTAssertTrue(boxes.firstMatch.waitForExistence(timeout: 30))
        let count = boxes.count
        boxes.firstMatch.tap()
        XCTAssertTrue(app.buttons["face-name"].waitForExistence(timeout: 10))
        keep("face-boxes")
        app.buttons["face-remove"].tap()
        let fewer = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in MainActor.assumeIsolated { boxes.count == count - 1 } }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [fewer], timeout: 20), .completed)
        app.buttons["faces-done"].tap()
        XCTAssertTrue(app.buttons["faces-done"].waitForNonExistence(timeout: 10))
    }

    func testMakeAKeywordSet() {
        let app = launch()
        openSettings("settings-metadata", in: app)
        tap(app.buttons["Keyword Sets…"].firstMatch)
        tap(any(app, "keyword-set-new"))
        let name = app.textFields["keyword-set-name"]
        tap(name)
        name.typeText("Wedding")
        let first = app.textFields["keyword-slot-1"]
        tapAtRest(first)
        first.typeText("Bride")
        keep("keyword-set-form")
        tapAtRest(app.buttons["keyword-set-save"])
        XCTAssertTrue(app.staticTexts["Wedding"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Bride"].firstMatch.exists)
        keep("keyword-sets")
    }

    func testBackupAndDriveScreens() {
        let app = launch()
        openSettings("settings-backup", in: app)
        XCTAssertTrue(app.buttons["backup-choose"].waitForExistence(timeout: 20))
        keep("backup")
        tap(any(app, "backup-catalog"))
        XCTAssertTrue(app.buttons["catalog-choose"].waitForExistence(timeout: 20))
        keep("catalog")
        app.goBack()
        app.goBack()
        tap(any(app, "settings-storage"))
        XCTAssertTrue(app.buttons["storage-add"].waitForExistence(timeout: 20))
        keep("storage")
    }

    /// An empty grid would look like lost photos.
    func testADamagedLibrarySaysSoAndLetsStartAnew() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "damaged-\(UUID().uuidString)/Library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try Data("{ damaged".utf8).write(to: library.appending(path: "catalog.snap"))
        defer { try? FileManager.default.removeItem(at: library.deletingLastPathComponent()) }
        let app = launch(["-testLibrary", library.path(percentEncoded: false)])
        XCTAssertTrue(app.buttons["library-restore"].waitForExistence(timeout: 60))
        keep("unavailable")
        app.buttons["library-retry"].tap()
        XCTAssertTrue(app.buttons["library-new"].waitForExistence(timeout: 20))
        app.buttons["library-new"].tap()
        tap(app.buttons["Start a New Library"].firstMatch)
        XCTAssertTrue(app.buttons["welcome-photos"].waitForExistence(timeout: 60), "a new library is open")
        let kept = try FileManager.default.contentsOfDirectory(atPath: library.deletingLastPathComponent().path(percentEncoded: false))
        XCTAssertEqual(kept.count, 2, "the damaged library is kept: \(kept)")
    }

    /// A library another program has open is not offered to be replaced, only to be tried again.
    func testALibraryInUseSaysSoAndOpensOnceItIsFree() throws {
        let library = FileManager.default.temporaryDirectory.appending(path: "locked-\(UUID().uuidString)/Library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: library.deletingLastPathComponent()) }
        let lock = Darwin.open(library.appending(path: "catalog.lock").path(percentEncoded: false), O_CREAT | O_RDWR, 0o644)
        defer { close(lock) }
        XCTAssertEqual(flock(lock, LOCK_EX | LOCK_NB), 0)
        let app = launch(["-testLibrary", library.path(percentEncoded: false)])
        XCTAssertTrue(app.buttons["library-retry"].waitForExistence(timeout: 60))
        XCTAssertFalse(app.buttons["library-new"].exists)
        keep("in-use")
        flock(lock, LOCK_UN)
        app.buttons["library-retry"].tap()
        XCTAssertTrue(app.buttons["welcome-photos"].waitForExistence(timeout: 60), "a new library is open")
    }

    func testAnExpiredKeyIsToldAndANewOneShowsTheAlbums() throws {
        let server = try MockServer(key: "test-key")
        defer { server.stop() }
        let app = launch()
        openSettings("settings-servers", in: app)
        tap(app.buttons["server-add"])
        let address = app.textFields["server-address"]
        tap(address)
        address.typeText("http://127.0.0.1:\(server.port)")
        let key = app.secureTextFields["server-key"], byKey = app.buttons["Enter a Key Yourself"].firstMatch
        app.reveal(byKey)
        byKey.tap()
        XCTAssertTrue(key.waitForExistence(timeout: 10))
        key.tap()
        key.typeText("old-key")
        app.reveal(app.buttons["Connect"])
        app.buttons["Connect"].tap()
        let problem = app.staticTexts["server-problem"]
        XCTAssertTrue(problem.waitForExistence(timeout: 30))
        XCTAssertTrue(problem.label.contains("expired"), problem.label)
        keep("server-key")

        key.tap()
        key.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 7) + "test-key")
        // (by the key “Go”: where the button is, the form can move under the finger as the keyboard comes back)
        key.typeText("\n")
        XCTAssertTrue(problem.waitForNonExistence(timeout: 30))
        let row = any(app, "server")
        tap(row)
        XCTAssertTrue(app.staticTexts["Trip"].waitForExistence(timeout: 30))
        keep("server-albums")
        app.goBack()
        row.swipeLeft()
        tap(app.buttons["Remove"].firstMatch)
        tap(app.buttons.matching(identifier: "Remove").allElementsBoundByIndex.last ?? app.buttons["Remove"])
        XCTAssertTrue(row.waitForNonExistence(timeout: 10))
    }
}

/// A photo server on this Mac that knows one key and one album.
private nonisolated final class MockServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "mock server")
    private(set) var port: UInt16 = 0

    init(key: String) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            Self.answer(connection, key: key, head: Data())
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 10) == .success else { throw CocoaError(.featureUnsupported) }
        port = listener.port?.rawValue ?? 0
    }

    func stop() { listener.cancel() }

    private static func answer(_ connection: NWConnection, key: String, head: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isOver, _ in
            let head = head + (data ?? Data())
            let text = String(decoding: head, as: UTF8.self)
            guard text.contains("\r\n\r\n") || isOver else { return answer(connection, key: key, head: head) }
            let path = text.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            let body: String? = switch path {
            case "/api/server/ping": #"{"res":"pong"}"#
            case "/api/server/version": #"{"major":2,"minor":1,"patch":0}"#
            case "/api/albums": #"[{"id":"a","albumName":"Trip","assetCount":2}]"#
            default: nil
            }
            let known = text.contains(key) || path.hasPrefix("/api/server/ping")
            let status = !known ? "401 Unauthorized" : body == nil ? "404 Not Found" : "200 OK"
            let answer = known ? body ?? "" : ""
            let reply = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(answer.utf8.count)\r\nConnection: close\r\n\r\n\(answer)"
            connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
