import CoreGraphics
import Foundation
import LightCraftBridge
import Observation

/// How many of the next photos are made ready before the person gets there, and the work of it while editing.
/// (Going through photos keeps finished pictures itself: ``CullModel``.)
@Observable
final class Ahead {
    /// Fewer than on the desktop until the person chooses: each is a picture as large as the screen.
    private(set) var culling = 2
    var editing = 2

    /// `prefs.backgroundPrep`, the part that does something here.
    private nonisolated struct Answer: Decodable, Sendable {
        nonisolated struct Mode: Decodable, Sendable { let ahead: Int }
        nonisolated struct Settings: Decodable, Sendable { let library: Mode; let develop: Mode }
        let own: Bool
        let settings: Settings
    }

    func load(_ library: LibraryModel) async {
        guard let answer = await library.ask(Call("prefs.backgroundPrep"), as: Answer.self), answer.own else { return }
        (culling, editing) = (answer.settings.library.ahead, answer.settings.develop.ahead)
    }

    /// Saved with the library.
    func set(culling: Int? = nil, editing: Int? = nil, _ library: LibraryModel) async {
        let wanted: JSON = ["library": ["ahead": JSON(culling ?? self.culling)], "develop": ["ahead": JSON(editing ?? self.editing)]]
        let call = Call("prefs.setBackgroundPrep", ["settings": wanted, "library": JSON(Engine.libraryFolder != nil)])
        guard let answer = await library.ask(call, as: Answer.self) else { return }
        (self.culling, self.editing) = (answer.settings.library.ahead, answer.settings.develop.ahead)
        last = nil
    }

    // MARK: Editing

    /// How many photos to prepare in the direction the person goes, and behind them. Heat and an empty battery matter more.
    nonisolated static func plan(_ wanted: Int, saving: Bool, heat: ProcessInfo.ThermalState) -> (next: Int, behind: Int) {
        guard wanted > 0, !saving, heat != .serious, heat != .critical else { return (0, 0) }
        return heat == .fair ? (1, 0) : (wanted, 1)
    }

    @ObservationIgnored private var last: RenderedPictures.Key?
    @ObservationIgnored private var work: Task<Void, Never>?

    /// Call once the picture of `key` is on screen: the photos around it are decoded and rendered as the editor will show them,
    /// one after another. Going on to another photo stops it after the one it is at.
    func prepare(around key: RenderedPictures.Key, backward: Bool, _ library: LibraryModel) {
        let process = ProcessInfo.processInfo
        let plan = Self.plan(editing, saving: process.isLowPowerModeEnabled, heat: process.thermalState)
        guard plan.next > 0, key != last, let engine = library.engine else { return }
        last = key
        let before = work
        before?.cancel()
        work = Task {
            await before?.value
            for (back, most) in [(backward, plan.next), (!backward, plan.behind)] where most > 0 && !Task.isCancelled {
                for photo in await engine.prepareAhead(key.photo, backward: back, most: most, pixels: key.pixels) {
                    if Task.isCancelled { return }
                    await render(photo, like: key, engine, library)
                }
            }
        }
    }

    func stop() { work?.cancel(); last = nil }

    private func render(_ photo: UInt64, like key: RenderedPictures.Key, _ engine: Engine, _ library: LibraryModel) async {
        var key = key
        key.photo = photo
        let version = library.version(of: photo)
        guard library.rendered.picture(key, version: version) == nil, let map = try? await engine.photoMap(photo, cropped: true),
            let made = try? await engine.frameAhead(.settled(key), hdr: key.hdr), version == library.version(of: photo)
        else { return }
        library.rendered.keep(.init(picture: made.picture, histogram: made.histogram, map: map, key: made.key), as: key, version: version)
    }

    nonisolated deinit {}
}

nonisolated extension ViewRequest {
    /// The whole photo as the editor shows it once nothing moves any more.
    static func settled(_ key: RenderedPictures.Key) -> ViewRequest {
        ViewRequest(
            photo: key.photo, maxWidth: UInt32(key.pixels.width), maxHeight: UInt32(key.pixels.height), draft: false, cropped: true, before: false,
            overlay: .none, part: nil, proof: nil)
    }
}
