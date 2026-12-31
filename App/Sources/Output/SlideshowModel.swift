import CoreGraphics
import Foundation
import LightCraftBridge
import Observation

/// `slideshow.playback`: how long slides stay and how they change. Saved with the library.
nonisolated struct SlideshowPlayback: Decodable, Equatable, Sendable {
    var slideDuration = 4.0
    var fadeDuration = 1.0
    /// `#rrggbb`: fade out to it and in from it. `nil`: from slide to slide.
    var fadeColor: String?
    var randomOrder = false
    var `repeat` = true
    var manual = false
    var panAndZoom = false
    /// 0 to 1.
    var panAndZoomAmount = 0.5
}

/// `slideshow.titles`: the screens before the first slide and after the last.
nonisolated struct SlideshowTitles: Decodable, Equatable, Sendable {
    nonisolated struct Screen: Decodable, Equatable, Sendable {
        var enabled = false
        /// `nil`: as long as a slide.
        var duration: Double?
    }
    var intro = Screen()
    var ending = Screen()
}

/// The order of the slides and where the show is.
nonisolated struct SlideOrder: Equatable, Sendable {
    nonisolated enum Item: Hashable, Sendable { case intro, photo(UInt64), ending }

    private(set) var photos: [UInt64]
    private(set) var index = 0
    /// A title screen is up instead of a photo.
    private(set) var title: Item?
    var hasEnding = false
    private let original: [UInt64]

    init(_ photos: [UInt64]) {
        self.photos = photos
        original = photos
    }

    var current: UInt64? { photos.indices.contains(index) ? photos[index] : nil }
    var item: Item? { title ?? current.map(Item.photo) }

    /// Before the first slide.
    mutating func showIntro() { if index == 0 { title = .intro } }

    /// What comes `steps` later; `nil` past the end of a show that does not repeat.
    func item(_ steps: Int, repeats: Bool) -> Item? {
        var later = self
        return later.move(steps, repeats: repeats) ? later.item : nil
    }

    /// The slide `steps` away; `nil` past the end of a show that does not repeat.
    func photo(_ steps: Int, repeats: Bool) -> UInt64? { place(steps, repeats).map { photos[$0] } }

    /// `false`: the show is over.
    mutating func move(_ steps: Int, repeats: Bool) -> Bool {
        if let title {
            // (between a title and the photo beside it)
            guard title == .intro ? steps > 0 : steps < 0 else { return false }
            self.title = nil
            return true
        }
        if let new = place(steps, repeats) {
            index = new
            return true
        }
        guard steps > 0, hasEnding, !photos.isEmpty else { return false }
        title = .ending
        return true
    }

    private func place(_ steps: Int, _ repeats: Bool) -> Int? {
        guard !photos.isEmpty else { return nil }
        let new = index + steps
        if photos.indices.contains(new) { return new }
        return repeats ? ((new % photos.count) + photos.count) % photos.count : nil
    }

    /// The slide on screen stays.
    mutating func shuffle(_ on: Bool) {
        let shown = current
        photos = on ? original.shuffled() : original
        index = shown.flatMap(photos.firstIndex(of:)) ?? 0
    }
}

/// Time a slide has been moving; it stands still while the show is paused.
nonisolated struct SlideClock: Equatable, Sendable {
    private var before = 0.0
    private var since: Date?

    mutating func run(_ on: Bool, at now: Date = .now) {
        if on, since == nil { since = now }
        if !on, let since {
            before += now.timeIntervalSince(since)
            self.since = nil
        }
    }
    func seconds(at now: Date) -> Double { before + (since.map { max(0, now.timeIntervalSince($0)) } ?? 0) }
}

/// The library's slideshow layout, overlays and title screens, as the engine's JSON. A change shows at once and is sent
/// after a moment, only what changed.
@Observable
final class SlideStyle {
    nonisolated enum Area: String, CaseIterable { case layout, overlays, titles }

    private(set) var values: [Area: [String: JSON]] = [:]
    /// What the engine could not use, in words.
    private(set) var warnings: [Area: [String]] = [:]
    private var waiting: [Area: [String: JSON]] = [:]
    private var sending: Task<Void, Never>?
    private let library: LibraryModel
    private let changed: () -> Void

    init(library: LibraryModel, changed: @escaping () -> Void) {
        self.library = library
        self.changed = changed
    }

    func load() async { for area in Area.allCases { take(await library.ask(.slideshowStyle(area.rawValue)), area) } }

    subscript(area: Area) -> SlideValues {
        get { SlideValues(values: values[area] ?? [:]) }
        set {
            let before = values[area] ?? [:]
            let new = newValue.values.filter { before[$0.key] != $0.value }
            guard !new.isEmpty else { return }
            values[area] = newValue.values
            waiting[area, default: [:]].merge(new) { $1 }
            guard sending == nil else { return }
            sending = Task {
                while !waiting.isEmpty {
                    try? await Task.sleep(for: .milliseconds(150))
                    await send()
                }
                sending = nil
                changed()
            }
        }
    }

    /// Returns when everything is with the engine.
    func finish() async { await sending?.value }

    private func send() async {
        for (area, change) in waiting {
            waiting[area] = nil
            let answer = await library.ask(.slideshowStyle(area.rawValue, change), as: JSON.self)
            // (a later change is on screen already)
            if waiting[area] == nil {
                // (refused: show what the engine has)
                if let answer { take(answer, area) } else { take(await library.ask(.slideshowStyle(area.rawValue)), area) }
            }
        }
    }

    private func take(_ answer: JSON?, _ area: Area) {
        guard case .object(var all) = answer else { return }
        warnings[area] = all.removeValue(forKey: "warnings")?.array.compactMap(\.string) ?? []
        values[area] = all
    }

    nonisolated deinit {}
}

nonisolated struct SlideValues: EngineSettings, Equatable, Sendable {
    var values: [String: JSON] = [:]

    /// An object inside this one.
    subscript(part key: String) -> SlideValues {
        get { if case .object(let inside) = values[key] { SlideValues(values: inside) } else { SlideValues() } }
        set { values[key] = .object(newValue.values) }
    }
    subscript(list key: String) -> [SlideValues] {
        get { (values[key]?.array ?? []).map { if case .object(let inside) = $0 { SlideValues(values: inside) } else { SlideValues() } } }
        set { values[key] = .array(newValue.map { .object($0.values) }) }
    }
    subscript(color key: String) -> CGColor {
        get { hexColor(self[text: key, default: "#000000"]) }
        set { self[text: key, default: ""] = hexText(newValue) }
    }
}

/// `#rrggbb` in sRGB.
nonisolated func hexColor(_ text: String) -> CGColor {
    let number = UInt32(text.drop { $0 == "#" }, radix: 16) ?? 0
    func part(_ shift: UInt32) -> CGFloat { CGFloat(number >> shift & 0xff) / 255 }
    return CGColor(srgbRed: part(16), green: part(8), blue: part(0), alpha: 1)
}

nonisolated func hexText(_ color: CGColor) -> String {
    let srgb = CGColorSpace(name: CGColorSpace.sRGB).flatMap { color.converted(to: $0, intent: .defaultIntent, options: nil) }
    let parts = (srgb?.components ?? [0, 0, 0]).prefix(3).map { Int(($0.clamped(to: 0...1) * 255).rounded()) }
    return "#" + parts.map { String(format: "%02x", $0) }.joined()
}
