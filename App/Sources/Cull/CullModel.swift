import CoreGraphics
import Foundation
import LightCraftBridge
import Observation
import os

/// Going through photos full screen: one after the other, two against each other, or several side by side.
@Observable
final class CullModel {
    enum Mode: Equatable {
        case single
        /// The first stays, the second changes with the arrow keys.
        case compare(UInt64, UInt64)
        case survey([UInt64])
    }

    let library: LibraryModel
    private(set) var mode = Mode.single
    /// The photo that keys and the bar work on.
    private(set) var current: UInt64
    var zoom = LinkedZoom() { didSet { if zoom != oldValue { settle() } } }
    private(set) var pictures: [UInt64: Picture] = [:]
    private(set) var failures: [UInt64: String] = [:]
    /// Of one photo's place on screen, in pixels.
    var pixels = CGSize.zero { didSet { if pixels != oldValue { load() } } }

    struct Picture {
        var image: CGImage
        var version: Int
        var pixels: CGSize
        /// The visible part, sharp.
        var detail: (image: CGImage, part: Part)?
    }

    init(library: LibraryModel, photos: [UInt64]) {
        self.library = library
        current = photos.first ?? 0
        if photos.count == 2 { mode = .compare(photos[0], photos[1]); current = photos[1] }
        if photos.count > 2 { mode = .survey(Array(photos.prefix(Self.most))) }
    }

    /// Once, when the view appears. SwiftUI makes a model each time the view around it is drawn and keeps only the first, so
    /// `init` must change nothing: a command sent from there selected the first photo again and again, and never let go.
    func start() { if mode == .single { select(current) } }

    /// More photos than this side by side are smaller than in the grid.
    static let most = 12

    var shown: [UInt64] {
        switch mode {
        case .single: [current]
        case .compare(let a, let b): [a, b]
        case .survey(let photos): photos
        }
    }

    func marks(of photo: UInt64) -> GridPhotoMarks? { library.photos.first { $0.id == photo }.map(GridPhotoMarks.init) }
    var place: Int? { library.photos.firstIndex { $0.id == current } }

    // MARK: Measuring

    /// `NextPhoto`: from asking for another photo until it is on screen. With the photo loaded ahead that is one frame.
    private static let signposter = OSSignposter(subsystem: "io.github.xrtce.LightCraftPad", category: "culling")
    @ObservationIgnored private var awaited: (photo: UInt64, interval: OSSignpostIntervalState)?

    private func expect(_ photo: UInt64) {
        if let awaited { Self.signposter.endInterval("NextPhoto", awaited.interval, "skipped") }
        awaited = (photo, Self.signposter.beginInterval("NextPhoto", "ready: \(self.pictures[photo] != nil)"))
    }

    /// The view shows this photo's picture now.
    func appeared(_ photo: UInt64) {
        guard let awaited, awaited.photo == photo else { return }
        Self.signposter.endInterval("NextPhoto", awaited.interval)
        self.awaited = nil
    }

    // MARK: Moving

    func step(_ by: Int) {
        dropDetails()
        switch mode {
        case .single:
            guard let next = neighbour(of: current, by) else { return }
            select(next)
        case .compare(let kept, let candidate):
            guard var next = neighbour(of: candidate, by) else { return }
            if next == kept { guard let after = neighbour(of: next, by) else { return }; next = after }
            mode = .compare(kept, next)
            current = next
        case .survey(let photos):
            guard let at = photos.firstIndex(of: current) else { return }
            current = photos[(at + by + photos.count) % photos.count]
            return load()
        }
        expect(current)
        load()
    }

    func neighbour(of photo: UInt64, _ by: Int) -> UInt64? {
        guard let at = library.photos.firstIndex(where: { $0.id == photo }), library.photos.indices.contains(at + by) else { return nil }
        return library.photos[at + by].id
    }

    /// The zoom stays, to compare sharpness from photo to photo; the sharp parts are loaded anew.
    private func dropDetails() { for id in pictures.keys { pictures[id]?.detail = nil } }

    @ObservationIgnored private var selecting = 0

    private func select(_ photo: UInt64) {
        current = photo
        guard library.state.selection.ids != [photo] || library.state.selection.active != photo else { return }
        selecting += 1
        let sent = library.run(.select([photo]))
        Task {
            await sent.value
            selecting -= 1
        }
    }

    /// The engine moved on by itself: after a rating, or because the photo left the view.
    func follow() {
        switch mode {
        case .single:
            guard selecting == 0, let active = library.state.selection.active, active != current else { break }
            dropDetails()
            current = active
        case .compare(let a, let b):
            if place == nil { leave(from: [a, b]) }
        case .survey(let photos):
            leave(from: photos)
        }
        load()
    }

    /// Photos that no longer match the view.
    private func leave(from photos: [UInt64]) {
        let left = photos.filter { id in library.photos.contains { $0.id == id } }
        guard left.count < photos.count else { return }
        if left.count > 2 {
            mode = .survey(left)
            if !left.contains(current) { current = left[0] }
        } else if let first = left.first {
            single(first)
        }
    }

    // MARK: Side by side

    func focus(_ photo: UInt64) { current = photo }

    func compare() {
        guard let next = neighbour(of: current, 1) ?? neighbour(of: current, -1) else { return }
        mode = .compare(current, next)
        current = next
        load()
    }

    /// The candidate is better: it stays, and the next photo comes in its place.
    func keepCandidate() {
        guard case .compare(let kept, let candidate) = mode else { return }
        let next = neighbour(of: candidate, 1) ?? kept
        mode = .compare(candidate, next)
        current = next
        load()
    }

    func remove(_ photo: UInt64) {
        guard case .survey(var photos) = mode else { return }
        photos.removeAll { $0 == photo }
        guard photos.count > 1 else { return single(photos.first ?? current) }
        mode = .survey(photos)
        if current == photo { current = photos[0] }
    }

    func single(_ photo: UInt64) {
        mode = .single
        select(photo)
        load()
    }

    // MARK: Pictures

    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var settling: Task<Void, Never>?

    /// What is on screen first, then where the person probably goes next.
    private var wanted: [UInt64] {
        switch mode {
        case .single, .compare:
            let ahead = library.ahead.culling
            return shown + (ahead == 0 ? [] : [1, -1] + (1..<ahead).map { $0 + 1 }).compactMap { neighbour(of: current, $0) }
        case .survey: return shown
        }
    }

    func load() {
        guard loading == nil, pixels.width > 0, let engine = library.engine else { return }
        loading = Task {
            while let id = wanted.first(where: isStale) { await render(id, engine) }
            let near = Set(wanted)
            pictures = pictures.filter { near.contains($0.key) }
            loading = nil
            if wanted.contains(where: isStale) { load() } else { settle() }
        }
    }

    private func isStale(_ id: UInt64) -> Bool {
        guard let picture = pictures[id] else { return failures[id] == nil }
        return picture.version != library.version(of: id) || picture.pixels != pixels
    }

    private func render(_ id: UInt64, _ engine: Engine) async {
        let (version, size) = (library.version(of: id), pixels)
        do {
            let image = try await engine.view(request(id, size)).image
            pictures[id] = Picture(image: image, version: version, pixels: size)
            failures[id] = nil
        } catch {
            pictures[id] = nil
            failures[id] = text(of: error)
        }
    }

    private func request(_ id: UInt64, _ size: CGSize, part: Part? = nil) -> ViewRequest {
        ViewRequest(
            photo: id, maxWidth: UInt32(size.width), maxHeight: UInt32(size.height), draft: false, cropped: true, before: false, overlay: .none, part: part)
    }

    /// Once the zoom rests, the visible part of each photo gets its real pixels.
    private func settle() {
        settling?.cancel()
        guard zoom.isZoomed, let engine = library.engine else { return }
        settling = Task {
            try? await Task.sleep(for: .milliseconds(120))
            for id in shown {
                guard !Task.isCancelled, let picture = pictures[id] else { continue }
                let (zoom, size) = (zoom, pixels)
                let fitted = LinkedZoom.fitted(aspect: Double(picture.image.width) / Double(max(picture.image.height, 1)), in: size)
                let frame = zoom.frame(fitted: fitted, in: size)
                let seen = CGRect(origin: .zero, size: size).intersection(frame)
                guard !seen.isNull, frame.width > 0, frame.height > 0 else { continue }
                let part = Part(
                    x: (seen.minX - frame.minX) / frame.width, y: (seen.minY - frame.minY) / frame.height, width: seen.width / frame.width,
                    height: seen.height / frame.height)
                let scale = min(zoom.scale, max(1, fullScale(id)))
                let image = try? await engine.view(request(id, CGSize(width: size.width * scale, height: size.height * scale), part: part)).image
                if !Task.isCancelled, zoom == self.zoom, let image { pictures[id]?.detail = (image, part) }
            }
        }
    }

    /// The zoom at which one pixel of the photo is one of the screen.
    func fullScale(_ id: UInt64) -> Double {
        guard let photo = library.photos.first(where: { $0.id == id }), let picture = pictures[id] else { return 2 }
        return Double(max(photo.width, photo.height)) / Double(max(picture.image.width, picture.image.height, 1))
    }

    nonisolated deinit {}
}
