import Foundation
import LightCraftBridge
import Testing
import UIKit
import os
@testable import LightCraftPad

/// The editor's model on a real library, without a screen.
@Suite(.serialized) @MainActor
struct EditorTests {
    private let folder = URL.temporaryDirectory.appending(path: "Editor \(UUID().uuidString)", directoryHint: .isDirectory)

    private func wait(_ what: Comment = "", until condition: () -> Bool) async throws {
        for _ in 0..<1500 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        try #require(condition(), what)
    }

    /// The demo library with a photo open in an editor of 400 × 400 pixels.
    private func editing() async throws -> (LibraryModel, EditorModel) {
        let library = LibraryModel(folder: nil)
        library.start()
        try await wait("the library opens") { !library.photos.isEmpty }
        let editor = EditorModel(library: library)
        editor.loupeChanged(pixels: CGSize(width: 400, height: 400), visible: nil)
        editor.show(library.photos[0].id)
        try await wait("the photo is shown") { editor.picture != nil && library.develop?.photo == editor.photo && !editor.histogram.isEmpty }
        return (library, editor)
    }

    /// Each finished picture is shown, though the slider has moved on: or nothing changes until the finger rests.
    @Test func aPresetsAmountIsSeenWhileItIsDragged() async throws {
        let (library, editor) = try await editing()
        let clock = ContinuousClock()
        editor.beginAmount(of: .preset(id: "lc.bw-soft", amount: 100))
        var seen: [ObjectIdentifier] = [], amount = 0.0
        let start = clock.now
        while clock.now - start < .seconds(3) {
            amount = (amount + 1).truncatingRemainder(dividingBy: 200)
            editor.trial = .preset(id: "lc.bw-soft", amount: amount)
            if let picture = editor.picture.map(ObjectIdentifier.init), seen.last != picture { seen.append(picture) }
            try await Task.sleep(for: .milliseconds(8))
        }
        Attachment.record("\(seen.count) pictures in 3 s", named: "preset-amount.txt")
        #expect(seen.count > 5)
        editor.endAmount()
        let plain = editor.picture
        try await wait("the photo as it is") { editor.picture !== plain }
        #expect(library.history.undo == nil)
    }

    @Test func holdingThePhotoShowsItUneditedUntilTheFingerLifts() async throws {
        let (library, editor) = try await editing()
        let photo = editor.photo
        editor.holdsBefore = true
        #expect(editor.showsBefore)
        editor.holdsBefore = false
        #expect(!editor.showsBefore)
        editor.showsBefore = true
        editor.holdsBefore = true
        editor.holdsBefore = false
        #expect(editor.showsBefore, "the button was on")
        #expect(editor.step(1) && editor.photo != photo && !editor.showsBefore)
        editor.show(library.photos[0].id)
        #expect(!editor.step(-1), "there is none before the first")
    }

    @Test func theHistogramFollowsADragWhichIsOneUndoStep() async throws {
        let (library, editor) = try await editing()
        let start = editor.histogram
        library.beginDrag()
        for step in 1...4 { library.set("light.exposure", to: Double(step) * 0.5) }
        try await wait("the slider follows") { library.develop?.control("light.exposure")?.value == 2 }
        editor.invalidate()
        try await wait("the histogram changes before the finger lifts") { editor.histogram != start }
        #expect(library.isDragging)
        for step in 1...4 { library.set("light.exposure", to: 2 + Double(step) * 0.25) }
        await library.endDrag().value
        try await wait("the drag is in the history") { library.history.undo != nil }
        await library.run(.undo).value
        try await wait("one undo takes all of it back") { library.develop?.control("light.exposure")?.value == 0 }
        try await wait("and nothing is left to undo") { library.history.undo == nil }
    }

    /// After a slider only the edited photo is read again, not the library. All that shows the edit still follows.
    @Test func anEditReachesTheGridAndSmartAlbums() async throws {
        let (library, editor) = try await editing()
        let rules: JSON = ["edited": true]
        await library.run(.createSmartAlbum("Edited", rules: rules)).value
        func count() -> Int? { library.albums.flattened.first { $0.name == "Edited" }?.count }
        try await wait("the album is there") { count() != nil }
        let (edited, others) = (count() ?? 0, library.photos.map(\.id))
        #expect(library.photos[0].edited == false)
        library.beginDrag()
        library.set("light.contrast", to: 20)
        await library.endDrag().value
        try await wait("the photo is marked as edited") { library.photos[0].edited }
        try await wait("the smart album counts it") { count() == edited + 1 }
        #expect(library.photos.map(\.id) == others && library.photos[0].id == editor.photo)
        await library.run(.undo).value
        try await wait("undo takes the mark back") { !library.photos[0].edited }
        try await wait { count() == edited }
    }

    @Test func aDragRightAfterAnotherIsAStepOfItsOwn() async throws {
        let (library, _) = try await editing()
        for value in [1.0, 2.0] {
            library.beginDrag()
            library.set("light.exposure", to: value - 0.5)
            library.set("light.exposure", to: value)
            library.endDrag()
        }
        try await wait("both are in") { !library.isDragging && library.develop?.control("light.exposure")?.value == 2 }
        await library.run(.undo).value
        try await wait("the second is taken back") { library.develop?.control("light.exposure")?.value == 1 }
        await library.run(.undo).value
        try await wait("then the first") { library.develop?.control("light.exposure")?.value == 0 }
        try await wait { library.history.undo == nil }
    }

    /// As the color wheel, the curve and the sliders do it, with a pause the test ends instead of half a second.
    @Test func keysPressedInARowAreOneUndoStep() async throws {
        let (library, _) = try await editing()
        let hasStopped = OSAllocatedUnfairLock(initialState: false)
        let keys = KeyRun { while !hasStopped.withLock({ $0 }), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) } }
        func press(_ value: Double) {
            keys.press { library.beginDrag() } ended: { library.endDrag() }
            library.set("light.exposure", to: value)
        }
        func exposure() -> Double? { library.develop?.control("light.exposure")?.value }
        for value in [0.1, 0.2, 0.3, 0.4] {
            press(value)
            // (each has its turn, as with a person's keys)
            try await wait("the key works") { exposure() == value }
        }
        #expect(keys.isOn && library.isDragging)
        hasStopped.withLock { $0 = true }
        try await wait("the run ends with the pause") { !keys.isOn && !library.isDragging }
        press(0.5)
        keys.end()
        try await wait("the next press is in") { exposure() == 0.5 && !library.isDragging }
        await library.run(.undo).value
        try await wait("the press after the pause is a step of its own") { exposure() == 0.4 }
        await library.run(.undo).value
        try await wait("the four before it are one") { exposure() == 0 }
        try await wait("and nothing is left to undo") { library.history.undo == nil }
    }

    @Test func beforeIsShownAtTheSameZoomAndPlace() async throws {
        let (library, editor) = try await editing()
        library.set("light.exposure", to: 1.5)
        try await wait { library.history.undo != nil }
        editor.compare = .sideBySide
        editor.zoom = 3
        editor.loupeChanged(pixels: CGSize(width: 400, height: 400), visible: Part(x: 0.25, y: 0.4, width: 0.3, height: 0.3))
        try await wait("both sharp parts arrive") { editor.beforeDetail != nil && editor.detail != nil }
        let before = try #require(editor.beforeDetail), after = try #require(editor.detail)
        #expect(before.part == after.part)
        #expect(CGSize(width: before.image.width, height: before.image.height) == after.image.size)
        // (both fill the same frame on screen; rounding may differ by a pixel)
        #expect(abs(Double(editor.before?.width ?? 0) - Double(editor.picture?.size.width ?? 0)) <= 1)
    }

    /// What the engine writes for an edit must be what the app reads, or the whole panel stops following.
    @Test func curvePointsComeBackFromTheEngine() async throws {
        let (library, _) = try await editing()
        let points = [Position(x: 0, y: 0), Position(x: 0.5, y: 0.7), Position(x: 1, y: 1)]
        for channel in [CurveChannel.master, .red, .green, .blue] {
            await library.run(.curve(channel, points)).value
            try await wait("\(channel)") { library.edits?.curve.points(channel).count == 3 }
            #expect(library.edits?.curve.points(channel)[1].y == 0.7)
        }
        #expect(library.failure == nil)
    }

    @Test func steppingThroughChosenPhotosKeepsThemChosen() async throws {
        let (library, editor) = try await editing()
        let ids = library.photos.prefix(3).map(\.id)
        await library.run(.select(ids, active: ids[0])).value
        try await wait { library.state.selection.ids.count == 3 }
        editor.step(1)
        try await wait { library.state.selection.active == ids[1] }
        #expect(Set(library.state.selection.ids) == Set(ids))
        editor.show(library.photos[5].id)
        try await wait("another photo is a new selection") { library.state.selection.ids == [library.photos[5].id] }
    }

    // MARK: Eyedropper

    /// Patches of known colours: reading one beside the crosshair would give another colour.
    private func chart(columns: Int, rows: Int, side: Int) throws -> (data: Data, colors: [[Double]]) {
        var colors: [[Double]] = []
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let picture = UIGraphicsImageRenderer(size: CGSize(width: columns * side, height: rows * side), format: format).image { context in
            for row in 0..<rows {
                for column in 0..<columns {
                    let color = [Double(column + 1) / Double(columns + 1), Double(row + 1) / Double(rows + 1), (column + row).isMultiple(of: 2) ? 0.3 : 0.7]
                    colors.append(color)
                    UIColor(red: color[0], green: color[1], blue: color[2], alpha: 1).setFill()
                    context.fill(CGRect(x: column * side, y: row * side, width: side, height: side))
                }
            }
        }
        return (try #require(picture.pngData()), colors)
    }

    private nonisolated struct Sampled: Decodable, Sendable { let rgb: [Double] }

    @Test func theEyedropperReadsThePixelUnderTheCrosshair() async throws {
        let (columns, rows, side) = (12, 8, 50)
        let (data, colors) = try chart(columns: columns, rows: rows, side: side)
        let card = folder.appending(path: "Card")
        try FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try data.write(to: card.appending(path: "chart.png"))
        let library = LibraryModel(folder: folder.appending(path: "Library"))
        library.start()
        try await wait { library.engine != nil }
        let engine = try #require(library.engine)
        _ = try await engine.importPhotos(["paths": JSON([card.path(percentEncoded: false)])])
        try await wait { library.photos.count == 1 }
        let editor = EditorModel(library: library)
        editor.show(library.photos[0].id)
        try await wait { library.develop?.photo == editor.photo }
        // Zoomed in and moved, with the left third cropped away.
        try await engine.run(Call("crop.set", ["rect": [0.3333333, 0, 1, 1]]))
        editor.loupeChanged(pixels: CGSize(width: 800, height: 800), visible: nil)
        try await wait { library.develop?.photo == editor.photo && (editor.map?.aspect() ?? 9) < 1.2 }
        editor.frame = CGRect(x: -313, y: -171, width: 1600, height: 1600)

        for (column, row) in [(4, 0), (6, 3), (9, 5), (11, 7)] {
            // Near a corner of the patch, where being off by a little shows.
            for (dx, dy) in [(0.1, 0.1), (0.9, 0.9)] {
                let x = ((Double(column) + dx) / Double(columns) - 1.0 / 3) * 1.5, y = (Double(row) + dy) / Double(rows)
                let finger = editor.onScreen(Position(x: x, y: y))
                let place = try #require(editor.onPhoto([editor.onPicture(finger)], .image).first)
                let read = try await engine.ask(.sampleWhiteBalance(place), as: Sampled.self).rgb
                let wanted = colors[row * columns + column]
                for channel in 0..<3 { #expect(abs(read[channel] / 100 - wanted[channel]) < 0.03, "patch \(column), \(row): \(read) for \(wanted)") }
            }
        }
    }

    // MARK: Presets

    @Test func presetsComeFromAZip() async throws {
        let engine = try await Engine.open(nil)
        let presets = folder.appending(path: "Looks")
        try FileManager.default.createDirectory(at: presets, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await engine.run(.setLight(exposure: 1))
        for name in ["Harbour", "Quarry"] {
            try await engine.run(.createPreset(name, in: "Trips", [.light]))
        }
        let own: [LookItem] = try await engine.ask(.presets)
        for look in own where look.group == "Trips" {
            try await engine.run(.exportPresets(ids: [look.id], to: presets.appending(path: "\(look.name).lcpreset").path(percentEncoded: false)))
            try await engine.run(.deletePreset(look.id))
        }
        // (the system zips a folder it is asked to upload)
        let zip = folder.appending(path: "Looks.zip")
        var failure: NSError?
        NSFileCoordinator().coordinate(readingItemAt: presets, options: .forUploading, error: &failure) { try? FileManager.default.copyItem(at: $0, to: zip) }
        #expect(failure == nil)
        let result: LookImport = try await engine.ask(.importPresets([zip.path(percentEncoded: false)]))
        #expect(result.imported.count == 2, "\(result.report)")
        let after: [LookItem] = try await engine.ask(.presets)
        #expect(Set(after.filter(\.isOwnPreset).map(\.name)) == ["Harbour", "Quarry"])
    }

    /// The two kinds of preset files people have from other apps, chosen under Presets or under Profiles.
    @Test(arguments: [false, true]) func presetsOfOtherAppsAreRead(asProfiles: Bool) async throws {
        let engine = try await Engine.open(nil)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = folder.appending(path: "Old Pier.lrtemplate"), new = folder.appending(path: "New Pier.xmp")
        try Data("""
            s = { id = "1", internalName = "Old Pier", title = "Old Pier", type = "Develop",
                value = { settings = { Exposure2012 = 0.5, CameraProfile = "Some Camera", ToneCurvePV2012 = { 0, 10, 255, 240, }, }, uuid = "1", }, version = 0, }
            """.utf8).write(to: old)
        try Data("""
            <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:PresetType="Normal"
              crs:UUID="00112233445566778899AABBCCDDEEFF" crs:ProcessVersion="11.0" crs:Exposure2012="+0.25" crs:HasSettings="True">
            <crs:Name><rdf:Alt><rdf:li xml:lang="x-default">New Pier</rdf:li></rdf:Alt></crs:Name></rdf:Description></rdf:RDF></x:xmpmeta>
            """.utf8).write(to: new)
        let paths = [old, new].map { $0.path(percentEncoded: false) }
        func bringIn() async throws -> [LookImport] {
            var results: [LookImport] = []
            for call in LookImport.calls(for: paths, asProfiles: asProfiles) { results.append(try await engine.ask(call)) }
            return results
        }
        let first = try await bringIn()
        #expect(first.flatMap(\.imported).count == 2, "\(first.map(\.report))")
        #expect(first.flatMap(\.leftOut) == ["CameraProfile"], "the person is told")
        let all: [LookItem] = try await engine.ask(.presets)
        #expect(Set(all.filter(\.isOwnPreset).map(\.name)) == ["Old Pier", "New Pier"])
        // (again: the answer that says so has another form)
        #expect(try await bringIn().flatMap(\.imported).isEmpty)
    }

    /// Fifty pictures are made while a slider is dragged; the slider must not wait for them.
    @Test func fiftyPresetPicturesDoNotHoldUpASlider() async throws {
        let (library, editor) = try await editing()
        let engine = try #require(library.engine), photo = try #require(editor.photo)
        let clock = ContinuousClock()
        func slide() async throws -> Duration {
            var worst = Duration.zero
            for step in 1...20 { worst = max(worst, try await clock.measure { try await engine.setControl("light.contrast", to: Double(step)) }) }
            return worst
        }
        let alone = try await slide()
        let looks: [LookItem] = try await engine.ask(.presets)
        let fifty = (0..<50).map { looks[$0 % looks.count].id }
        let start = clock.now
        let pictures = Task {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for (n, id) in fifty.enumerated() {
                    // (the amount makes each its own picture, so none comes from a cache)
                    group.addTask { _ = try await engine.tryLook(.preset(id: id, amount: 50 + Double(n)), on: photo, width: 240, height: 240, small: true) }
                }
                try await group.waitForAll()
            }
        }
        var longestPause = Duration.zero, busy = Duration.zero
        for _ in 0..<5 {
            busy = max(busy, try await slide())
            longestPause = max(longestPause, await clock.measure { await Task.yield() })
        }
        try await pictures.value
        let report = ("50 preset pictures: \(clock.now - start); a slider step takes at most \(busy), alone \(alone); main actor held \(longestPause)")
        Attachment.record(report, named: "preset-pictures.txt")
        #expect(busy < .milliseconds(250))
        #expect(longestPause < .milliseconds(100))
    }

    @Test func favoriteGroupsComeFirstAndEmptyOnesStay() {
        func look(_ id: String, _ group: String, favorite: Bool = false) -> LookItem { LookItem(id: id, name: id, group: group, favorite: favorite) }
        let looks = [look("a", "One"), look("b", "Two", favorite: true)]
        let groups = LookGroup.groups(of: looks, favorites: "Favorites", starred: ["Two"], empty: ["Three", "One"])
        #expect(groups.map(\.name) == ["Favorites", "Two", "One", "Three"])
        #expect(LookGroup.groups(of: looks, favorites: "Favorites", matching: "a", empty: ["Three"]).map(\.name) == ["One"])
        #expect(Set(LookGroup.groups(of: looks, favorites: "Two").map(\.id)).count == 3, "a group may be called like the favorites")
    }

    @Test func numbersAreReadInThePersonsLanguage() {
        #expect(ValueSlider.parse("1,25", locale: Locale(identifier: "de_DE")) == 1.25)
        #expect(ValueSlider.parse("+0.5", locale: Locale(identifier: "en_US")) == 0.5)
        #expect(ValueSlider.parse(" -20 ", locale: Locale(identifier: "en_US")) == -20)
        #expect(ValueSlider.parse("bright", locale: Locale(identifier: "en_US")) == nil)
    }
}

private extension Call {
    static func setLight(exposure: Double) -> Call { Call("develop.set", ["control": "light.exposure", "value": JSON(exposure)]) }
}
