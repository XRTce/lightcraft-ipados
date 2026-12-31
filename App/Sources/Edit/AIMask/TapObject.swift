import CoreImage
import LightCraftBridge
import Synchronization
import Vision

/// Selects whatever is tapped, and corrects that with more taps, with the system's own model. iPadOS gets the model from Apple
/// once and keeps it for all apps; photos stay on the iPad.
nonisolated enum TapObject {
    /// The model could not be loaded.
    struct NoModel: Error {}

    /// An older Xcode, such as the one of the checks on GitHub, does not know the model: what it builds goes without.
    #if compiler(>=6.4)
        static var isSupported: Bool { if #available(iOS 27, *) { true } else { false } }
    #else
        static let isSupported = false
        static func prepare(within limit: Duration = .seconds(60)) async throws { throw NoModel() }
        static func coverage(of image: CGImage, at points: [Position], excluding excluded: [Position] = []) async throws -> Coverage? { throw NoModel() }
    #endif

    #if compiler(>=6.4)
    /// Have the system load its model, and wait for it, but not for ever: without a network it can take its time. Quick when it is
    /// there: after a launch the system says it is not until it was asked for once.
    static func prepare(within limit: Duration = .seconds(60)) async throws {
        guard #available(iOS 27, *), let request = request([Position(x: 0.5, y: 0.5)]) else { throw NoModel() }
        if await request.assetStatus == .ready { return }
        // (it goes on when nobody waits any more, and is there the next time)
        let loading = Loading()
        Task {
            let worked: Bool
            do { (_, worked) = (try await request.downloadAssets(), true) } catch { worked = false }
            loading.worked.withLock { $0 = worked }
        }
        let end = ContinuousClock.now + limit
        while ContinuousClock.now < end {
            if let worked = loading.worked.withLock({ $0 }) {
                guard worked else { throw NoModel() }
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw NoModel()
    }

    /// What is selected of `image` when `points` lie on it and `excluded` do not, 0 to 1 from the top left. `nil`: nothing.
    static func coverage(of image: CGImage, at points: [Position], excluding excluded: [Position] = []) async throws -> Coverage? {
        guard #available(iOS 27, *), let request = request(points) else { throw NoModel() }
        var found = try await request.perform(on: image)
        // (each corrects the selection before it: all at once, the result is worse)
        for point in points.dropFirst() {
            try request.addIncludedPoint(point.forVision)
            found = try await request.perform(on: image)
        }
        for point in excluded {
            try request.addExcludedPoint(point.forVision)
            found = try await request.perform(on: image)
        }
        return try found.flatMap { Coverage(mask: CIImage(cgImage: try $0.cgImage)) }
    }

    /// `worked`: `nil` while it is loading.
    private final class Loading: Sendable { let worked = Mutex(Bool?.none) }

    @available(iOS 27, *)
    private static func request(_ points: [Position]) -> GenerateIterativeSegmentationRequest? {
        points.first.map { GenerateIterativeSegmentationRequest(seedPoint: $0.forVision) }
    }
    #endif
}

nonisolated private extension Position {
    /// Vision counts from the bottom.
    var forVision: NormalizedPoint { NormalizedPoint(x: x.clamped(to: 0...1), y: 1 - y.clamped(to: 0...1)) }
}

nonisolated extension Coverage {
    /// `nil`: nothing is selected.
    init?(mask: CIImage) {
        let width = Int(mask.extent.width), height = Int(mask.extent.height)
        var values = Data(count: width * height)
        // (a mask is numbers, not colours: no colour management)
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        values.withUnsafeMutableBytes { bytes in
            guard let start = bytes.baseAddress else { return }
            context.render(mask, toBitmap: start, rowBytes: width, bounds: mask.extent, format: .R8, colorSpace: nil)
        }
        guard values.contains(where: { $0 > 127 }) else { return nil }
        self.init(width: UInt32(width), height: UInt32(height), values: values)
    }
}
