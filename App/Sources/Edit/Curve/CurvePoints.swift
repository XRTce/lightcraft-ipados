import Foundation
import LightCraftBridge

/// The points of one curve while a finger changes them: always in order, never two in one place.
nonisolated struct CurvePoints: Equatable, Sendable {
    private(set) var points: [Position]
    /// Closer points would make the curve jump.
    static let gap = 0.01

    /// As the engine stores them; fewer than two are the straight line.
    init(_ stored: [Edits.Point]) {
        points = stored.map { Position(x: $0.x, y: $0.y) }.sorted { $0.x < $1.x }
        if points.count < 2 { points = [Position(x: 0, y: 0), Position(x: 1, y: 1)] }
    }

    /// The point within `reach` of `p`, both measured in parts of the graph.
    func nearest(_ p: Position, within reach: Double) -> Int? {
        let far = points.indices.map { (index: $0, distance: hypot(points[$0].x - p.x, points[$0].y - p.y)) }
        return far.min { $0.distance < $1.distance }.flatMap { $0.distance <= reach ? $0.index : nil }
    }

    /// Its index; `nil` where there is no room beside another point.
    mutating func insert(_ p: Position) -> Int? {
        let p = Position(x: p.x.clamped(to: 0...1), y: p.y.clamped(to: 0...1))
        guard points.allSatisfy({ abs($0.x - p.x) >= Self.gap }) else { return nil }
        let index = points.firstIndex { $0.x > p.x } ?? points.count
        points.insert(p, at: index)
        return index
    }

    /// Stops at the neighbours.
    mutating func move(_ index: Int, to p: Position) {
        guard points.indices.contains(index) else { return }
        let low = index == 0 ? 0 : points[index - 1].x + Self.gap
        let high = index == points.count - 1 ? 1 : points[index + 1].x - Self.gap
        points[index] = Position(x: p.x.clamped(to: low...max(low, high)), y: p.y.clamped(to: 0...1))
    }

    /// The first and last point stay.
    func canRemove(_ index: Int) -> Bool { index > 0 && index < points.count - 1 }
    mutating func remove(_ index: Int) { if canRemove(index) { points.remove(at: index) } }
}
