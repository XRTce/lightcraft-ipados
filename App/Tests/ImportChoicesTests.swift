import Foundation
import Testing
@testable import LightCraftPad

struct ImportChoicesTests {
    @Test func originalsAreOnlyRemovedWhenAsked() {
        var choices = ImportChoices()
        func mode(_ staged: Bool) -> JSON? { choices.parameters(paths: ["/a"], newAlbum: "", staged: staged, backup: nil)["mode"] }
        #expect(mode(false) == "copy")
        #expect(mode(true) == "move", "our own temporary copies")
        choices.removesOriginals = true
        #expect(mode(false) == "move")
    }

    @Test func onlyWhatWasChosenIsAskedFor() {
        var choices = ImportChoices()
        #expect(Set(choices.parameters(paths: ["/a"], newAlbum: " ", staged: false, backup: nil).keys) == ["paths", "mode", "organize"])
        choices.album = 4
        choices.keywords = "sea, , boats "
        choices.rename = "{event}-{seq:3}"
        #expect(choices.problem != nil, "the event has no name yet")
        choices.event = "Regatta"
        #expect(choices.problem == nil)
        let p = choices.parameters(paths: ["/a"], newAlbum: "", staged: false, backup: "/Drive/Copy")
        #expect(p["album"] == 4 && p["keywords"] == ["sea", "boats"] && p["event"] == "Regatta" && p["renameStart"] == 1 && p["backup"] == "/Drive/Copy")
        #expect(choices.parameters(paths: ["/a"], newAlbum: "New", staged: false, backup: nil)["album"] == nil, "a new album wins")
    }

    @Test func aSourceKeepsItsChoices() {
        let source = "Test \(UUID().uuidString)"
        var choices = ImportChoices()
        choices.rename = "{date}"
        choices.remember(for: source)
        #expect(ImportChoices.remembered(for: source) == choices)
        #expect(ImportChoices.remembered(for: source + "2") == ImportChoices())
    }

    @Test func slidesGoAroundOnlyWhenRepeating() {
        var order = SlideOrder([1, 2, 3])
        #expect(order.move(2, repeats: false) && order.current == 3)
        #expect(!order.move(1, repeats: false) && order.current == 3 && order.photo(1, repeats: true) == 1)
        #expect(order.move(-4, repeats: true) && order.current == 2)
        order.shuffle(true)
        #expect(order.current == 2 && Set(order.photos) == [1, 2, 3])
        order.shuffle(false)
        #expect(order.photos == [1, 2, 3])
    }
}
