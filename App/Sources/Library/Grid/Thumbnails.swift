import LightCraftBridge
import UIKit

/// The small pictures of the grid and the filmstrip: kept while memory allows, the newest request first, and never
/// made for a cell that has scrolled away meanwhile.
final class Thumbnails {
    static let shared = Thumbnails()

    private final class Entry {
        let image: UIImage
        let version: Int
        let edge: Int
        init(image: UIImage, version: Int, edge: Int) { (self.image, self.version, self.edge) = (image, version, edge) }

        nonisolated deinit {}
    }

    private let cache = NSCache<NSNumber, Entry>()
    /// Width over height as rendered: crops and turns make it differ from the file's.
    private(set) var aspects: [UInt64: Double] = [:]
    private var engine: ObjectIdentifier?

    private init() { cache.totalCostLimit = 160 << 20 }

    /// The picture as last seen, maybe out of date; for showing until ``load`` answers.
    func last(_ photo: UInt64) -> UIImage? { cache.object(forKey: NSNumber(value: photo))?.image }

    func current(_ photo: UInt64, version: Int, edge: Int) -> UIImage? {
        guard let entry = cache.object(forKey: NSNumber(value: photo)), entry.version == version, entry.edge >= edge else { return nil }
        return entry.image
    }

    /// The sizes that are made, in pixels, so that a pinch does not render every photo anew at each step.
    static func edge(for pixels: CGFloat) -> Int { pixels <= 256 ? 256 : pixels <= 512 ? 512 : 1024 }

    func load(_ photo: UInt64, version: Int, edge: Int, from engine: Engine) async throws -> UIImage {
        if self.engine != ObjectIdentifier(engine) {
            self.engine = ObjectIdentifier(engine)
            cache.removeAllObjects()
            aspects = [:]
        }
        if let image = current(photo, version: version, edge: edge) { return image }
        try await takeTurn()
        defer { endTurn() }
        try Task.checkCancellation()
        if let image = current(photo, version: version, edge: edge) { return image }
        let made = try await engine.thumbnail(photo, longEdge: edge)
        let raw = UIImage(cgImage: made)
        // (decoded for the display off the main thread, so scrolling never waits for it)
        let image = await raw.byPreparingForDisplay() ?? raw
        cache.setObject(Entry(image: image, version: version, edge: edge), forKey: NSNumber(value: photo), cost: made.width * made.height * 4)
        aspects[photo] = Double(made.width) / Double(max(made.height, 1))
        return image
    }

    // MARK: Turns

    private var running = 0
    private var ticket = 0
    private var waiting: [(ticket: Int, go: CheckedContinuation<Bool, Never>)] = []

    private func takeTurn() async throws {
        if running < 4 {
            running += 1
            return
        }
        ticket += 1
        let mine = ticket
        let granted = await withTaskCancellationHandler {
            await withCheckedContinuation { waiting.append((mine, $0)) }
        } onCancel: {
            Task { @MainActor in self.giveUp(mine) }
        }
        if !granted { throw CancellationError() }
    }

    private func endTurn() {
        if let next = waiting.popLast() { next.go.resume(returning: true) } else { running -= 1 }
    }

    private func giveUp(_ ticket: Int) {
        guard let index = waiting.firstIndex(where: { $0.ticket == ticket }) else { return }
        waiting.remove(at: index).go.resume(returning: false)
    }

    nonisolated deinit {}
}
