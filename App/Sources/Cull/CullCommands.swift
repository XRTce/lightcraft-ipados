import Foundation

nonisolated extension Call {
    /// Scores focus, finds look-alike shots and marks the best of each. `rejectBelow`: focus from 0 to 100.
    static func analyze(_ ids: [UInt64], rejectBelow: Double?, pickBest: Bool, stack: Bool) -> Call {
        var p: [String: JSON] = ["pickBest": JSON(pickBest), "stackGroups": JSON(stack), "burstGap": JSON(CullPlan.burstGap)]
        if let rejectBelow { p["rejectBelow"] = JSON(rejectBelow) }
        return on(ids, "photo.analyze", p)
    }

    // Look-alike shots, put right by hand:
    static func makeBestOfBurst(_ ids: [UInt64]?) -> Call { on(ids, "photo.moveToBurst", ["index": 0]) }
    static func newBurst(_ ids: [UInt64]?) -> Call { on(ids, "photo.moveToBurst", ["burst": "new"]) }
    static func takeOutOfBurst(_ ids: [UInt64]?) -> Call { on(ids, "photo.moveToBurst", ["burst": .null]) }
}

nonisolated enum CullPlan {
    /// Seconds between two shots of one burst.
    static let burstGap = 10

    /// The engine looks at photos while everything else waits, so it gets few at a time; but never half a burst.
    /// `taken`: seconds, `nil` when unknown.
    static func batches(_ photos: [(id: UInt64, taken: Double?)], size: Int = 12) -> [[UInt64]] {
        let sorted = photos.sorted { ($0.taken ?? .infinity, $0.id) < ($1.taken ?? .infinity, $1.id) }
        var batches: [[UInt64]] = []
        var last: Double?
        for (id, taken) in sorted {
            let isBurst = if let last, let taken { taken - last <= Double(burstGap) } else { false }
            if let count = batches.last?.count, count < size || isBurst { batches[batches.count - 1].append(id) } else { batches.append([id]) }
            last = taken
        }
        return batches
    }

    /// How many columns show `count` photos largest.
    static func columns(for count: Int, width: Double, height: Double, aspect: Double = 1.5) -> Int {
        guard count > 1, width > 0, height > 0 else { return 1 }
        func photoWidth(_ columns: Int) -> Double {
            let rows = (Double(count) / Double(columns)).rounded(.up)
            return min(width / Double(columns), height / rows * aspect)
        }
        return (1...count).max { photoWidth($0) < photoWidth($1) } ?? 1
    }
}

/// Zoom and place shared by all photos being compared.
nonisolated struct LinkedZoom: Equatable, Sendable {
    var scale = 1.0
    /// The part of the picture, 0 to 1, in the middle of the view.
    var x = 0.5
    var y = 0.5

    var isZoomed: Bool { scale > 1.01 }

    /// The picture's frame in a view, for a picture that is `fitted` there at scale 1. Never leaves a gap it need not.
    func frame(fitted: CGSize, in view: CGSize) -> CGRect {
        let size = CGSize(width: fitted.width * scale, height: fitted.height * scale)
        func start(_ size: Double, _ view: Double, _ at: Double) -> Double {
            size <= view ? (view - size) / 2 : min(0, max(view - size, view / 2 - at * size))
        }
        return CGRect(x: start(size.width, view.width, x), y: start(size.height, view.height, y), width: size.width, height: size.height)
    }

    /// Move the picture by so many points.
    func moved(by d: CGSize, fitted: CGSize, in view: CGSize) -> LinkedZoom {
        let frame = frame(fitted: fitted, in: view)
        guard frame.width > 0, frame.height > 0 else { return self }
        var next = self
        next.x = ((view.width / 2 - frame.minX - d.width) / frame.width).clampedToUnit
        next.y = ((view.height / 2 - frame.minY - d.height) / frame.height).clampedToUnit
        return next
    }

    static func fitted(aspect: Double, in view: CGSize) -> CGSize {
        guard aspect > 0, view.width > 0, view.height > 0 else { return .zero }
        return view.width / view.height > aspect
            ? CGSize(width: view.height * aspect, height: view.height) : CGSize(width: view.width, height: view.width / aspect)
    }
}

private nonisolated extension Double {
    var clampedToUnit: Double { min(max(self, 0), 1) }
}
