import Foundation
import Testing
@testable import LightCraftPad

@Suite(.serialized) @MainActor
struct AppliedPresetTests {
    private func opened() async throws -> (LibraryModel, Engine, UInt64) {
        let library = LibraryModel(folder: nil)
        library.start()
        try await TestMedia.wait { library.photos.count > 4 && library.develop != nil }
        let engine = try #require(library.engine), photo = library.photos[0].id
        try await engine.run(.select([photo]))
        try await TestMedia.wait { library.develop?.photo == photo }
        return (library, engine, photo)
    }

    @Test func takingOffTheLastPresetLeavesTheOneBefore() async throws {
        let (library, engine, photo) = try await opened()
        try await engine.setControl("light.exposure", to: 0.5)
        let plain = try await engine.settingsText(photo)
        await AppliedPreset.apply(id: "lc.bw-soft", name: "A", 100, to: photo, library)
        let first = try await engine.settingsText(photo)
        await AppliedPreset.apply(id: "lc.bw-soft", name: "A", 40, to: photo, replacing: false, library)
        #expect(library.presets[photo]?.count == 2)
        await library.presets[photo]?.last?.takeOut(library)
        #expect(try await engine.settingsText(photo) == first && library.presets[photo]?.count == 1)
        await library.presets[photo]?.last?.takeOut(library)
        #expect(try await engine.settingsText(photo) == plain && library.presets[photo]?.isEmpty == true)
        #expect(library.failure == nil)
    }

    @Test func undoTakesAPresetOffToo() async throws {
        let (library, engine, photo) = try await opened()
        await AppliedPreset.apply(id: "lc.bw-soft", name: "A", 100, to: photo, library)
        await AppliedPreset.forgetUndone(of: photo, library)
        #expect(library.presets[photo]?.count == 1)
        try await engine.run(.undo)
        await AppliedPreset.forgetUndone(of: photo, library)
        #expect(library.presets[photo]?.isEmpty == true)

        await AppliedPreset.apply(id: "lc.bw-soft", name: "A", 100, to: photo, library)
        try await engine.setControl("light.exposure", to: 0.5)
        await AppliedPreset.forgetUndone(of: photo, library)
        #expect(library.presets[photo]?.count == 1, "another edit leaves it in")
        try await engine.run(.resetSettings([photo]))
        await AppliedPreset.forgetUndone(of: photo, library)
        #expect(library.presets[photo]?.isEmpty == true, "a reset takes it off")
    }

    /// A tap on Delete can come before the grid has told the engine about the last photos chosen.
    @Test func aCommandWorksOnWhatWasJustChosen() async throws {
        let (library, _, _) = try await opened()
        let chosen = library.photos.prefix(4).map(\.id), count = library.photos.count
        library.sendChoice = { [weak library] in
            library?.sendChoice = nil
            library?.run(.select(chosen))
        }
        library.perform([.delete(nil)])
        try await TestMedia.wait { library.photos.count == count - chosen.count }
        #expect(library.photos.allSatisfy { !chosen.contains($0.id) })
    }
}
