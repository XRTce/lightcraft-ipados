import CoreGraphics

/// Photos chosen by one finger that holds and then moves: all from the first to the one under it, in the grid's order.
nonisolated struct PhotoSweep: Equatable, Sendable {
    let first: Int
    private(set) var last: Int
    var range: ClosedRange<Int> { min(first, last)...max(first, last) }

    init(from first: Int) { (self.first, last) = (first, first) }

    /// The photos that come in and those that go out again. Only these, so that a long range costs no more than a short one.
    mutating func move(to place: Int) -> (added: [Int], removed: [Int]) {
        let old = range
        last = place
        return (Self.places(of: range, notIn: old), Self.places(of: old, notIn: range))
    }

    private static func places(of a: ClosedRange<Int>, notIn b: ClosedRange<Int>) -> [Int] {
        // (both hold `first`, so each side is one piece)
        (a.lowerBound < b.lowerBound ? Array(a.lowerBound..<b.lowerBound) : []) + (a.upperBound > b.upperBound ? Array(b.upperBound + 1...a.upperBound) : [])
    }

    /// How fast the grid scrolls, in points a second, with the finger at `y`: faster the nearer it is to an edge of what is seen.
    static func scrollSpeed(at y: Double, seen: ClosedRange<Double>) -> Double {
        let zone = min(80, (seen.upperBound - seen.lowerBound) / 4)
        guard zone > 0 else { return 0 }
        let up = (seen.lowerBound + zone - y) / zone, down = (y - (seen.upperBound - zone)) / zone
        if up > 0 { return -1400 * min(up, 1) }
        return down > 0 ? 1400 * min(down, 1) : 0
    }
}
