import Foundation
import LightCraftBridge

/// The masks that are drawn with handles, as the engine keeps them: points are 0 to 1 of the photo, lengths parts of its
/// long edge, angles clockwise degrees.
nonisolated enum Gradient: Equatable, Sendable {
    /// Full at `start`, nothing at `end`.
    case linear(start: Position, end: Position)
    case radial(Radial)

    struct Radial: Equatable, Sendable {
        var center: Position
        var rx: Double
        var ry: Double
        var angle = 0.0
        var feather = 50.0
        var invert = false
    }

    enum Handle: CaseIterable, Sendable { case start, end, right, bottom, left, top, turn, body }

    init?(_ shape: JSON) {
        func point(_ key: String) -> Position? {
            guard let x = shape[key]["x"].double, let y = shape[key]["y"].double else { return nil }
            return Position(x: x, y: y)
        }
        switch shape["kind"].string {
        case "linear":
            guard let start = point("start"), let end = point("end") else { return nil }
            self = .linear(start: start, end: end)
        case "radial":
            guard let center = point("center"), let rx = shape["rx"].double, let ry = shape["ry"].double else { return nil }
            self = .radial(
                Radial(
                    center: center, rx: rx, ry: ry, angle: shape["angle"].double ?? 0, feather: shape["feather"].double ?? 50,
                    invert: shape["invert"].bool ?? false))
        default: return nil
        }
    }

    var json: JSON {
        func point(_ p: Position) -> JSON { ["x": JSON(p.x), "y": JSON(p.y)] }
        switch self {
        case .linear(let start, let end): return ["kind": "linear", "start": point(start), "end": point(end)]
        case .radial(let r):
            return [
                "kind": "radial", "center": point(r.center), "rx": JSON(r.rx), "ry": JSON(r.ry), "angle": JSON(r.angle), "feather": JSON(r.feather),
                "invert": JSON(r.invert),
            ]
        }
    }

    var middle: Position {
        switch self {
        case .linear(let a, let b): Position(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        case .radial(let r): r.center
        }
    }
}

/// Lengths and angles on a photo of these proportions: the engine's `long-edge units`.
nonisolated struct PhotoScale: Equatable, Sendable {
    /// The photo's sides as parts of its long edge.
    let width: Double
    let height: Double

    init(_ size: CGSize) {
        let long = max(size.width, size.height, 1)
        (width, height) = (max(size.width, 1) / long, max(size.height, 1) / long)
    }

    typealias Vector = (x: Double, y: Double)
    func vector(_ a: Position, _ b: Position) -> Vector { ((b.x - a.x) * width, (b.y - a.y) * height) }
    func moved(_ p: Position, by v: Vector) -> Position { Position(x: p.x + v.x / width, y: p.y + v.y / height) }
}

nonisolated extension Gradient {
    /// Directions along the ellipse's own axes.
    private static func axes(_ degrees: Double) -> (x: PhotoScale.Vector, y: PhotoScale.Vector) {
        let a = degrees * .pi / 180
        return ((cos(a), sin(a)), (-sin(a), cos(a)))
    }

    /// Where a handle is on the photo. `gap`: how far outside the ellipse the turning handle stands.
    func position(_ handle: Handle, on scale: PhotoScale, gap: Double) -> Position? {
        switch (self, handle) {
        case (.linear(let start, _), .start): return start
        case (.linear(_, let end), .end): return end
        case (_, .body): return middle
        case (.radial(let r), .right), (.radial(let r), .left), (.radial(let r), .top), (.radial(let r), .bottom), (.radial(let r), .turn):
            let axes = Self.axes(r.angle)
            let (axis, length) =
                switch handle {
                case .right: (axes.x, r.rx)
                case .left: (axes.x, -r.rx)
                case .bottom: (axes.y, r.ry)
                case .top: (axes.y, -r.ry)
                default: (axes.y, -r.ry - gap)
                }
            return scale.moved(r.center, by: (axis.x * length, axis.y * length))
        default: return nil
        }
    }

    /// This shape after its handle went from one point of the photo to another. `snapped`: an angle clicked into place.
    func dragged(_ handle: Handle, from: Position, to: Position, on scale: PhotoScale) -> (shape: Gradient, snapped: Bool) {
        let by = (x: to.x - from.x, y: to.y - from.y)
        func moved(_ p: Position) -> Position { Position(x: p.x + by.x, y: p.y + by.y) }
        switch self {
        case .linear(let start, let end):
            switch handle {
            case .start:
                let (p, snapped) = Self.snap(moved(start), around: end, on: scale)
                return (.linear(start: p, end: end), snapped)
            case .end:
                let (p, snapped) = Self.snap(moved(end), around: start, on: scale)
                return (.linear(start: start, end: p), snapped)
            default: return (.linear(start: moved(start), end: moved(end)), false)
            }
        case .radial(var r):
            let axes = Self.axes(r.angle), d = scale.vector(r.center, to)
            switch handle {
            case .right, .left: r.rx = max(0.003, abs(d.x * axes.x.x + d.y * axes.x.y))
            case .top, .bottom: r.ry = max(0.003, abs(d.x * axes.y.x + d.y * axes.y.y))
            case .turn:
                let angle = atan2(d.x, -d.y) * 180 / .pi, right = (angle / 45).rounded() * 45
                r.angle = abs(angle - right) < 2 ? right : angle
                return (.radial(r), r.angle == right)
            default: r.center = moved(r.center)
            }
            return (.radial(r), false)
        }
    }

    /// Turned around its middle, as the Pencil's barrel is rolled.
    func turned(by degrees: Double, on scale: PhotoScale) -> Gradient {
        switch self {
        case .radial(var r):
            r.angle = remainder(r.angle + degrees, 360)
            return .radial(r)
        case .linear(_, let end):
            let v = scale.vector(middle, end), axes = Self.axes(degrees)
            let turned = (x: v.x * axes.x.x + v.y * axes.y.x, y: v.x * axes.x.y + v.y * axes.y.y)
            return .linear(start: scale.moved(middle, by: (-turned.x, -turned.y)), end: scale.moved(middle, by: turned))
        }
    }

    /// The new shape a drag draws: a gradient from where it began to where it is, or an ellipse around where it began.
    static func drawn(radial: Bool, from: Position, to: Position, on scale: PhotoScale) -> Gradient {
        guard radial else { return .linear(start: from, end: snap(to, around: from, on: scale).0) }
        let d = scale.vector(from, to), length = max(hypot(d.x, d.y), 0.01)
        return .radial(Radial(center: from, rx: max(abs(d.x), length * 0.3), ry: max(abs(d.y), length * 0.3)))
    }

    private static func snap(_ p: Position, around middle: Position, on scale: PhotoScale) -> (Position, Bool) {
        let v = scale.vector(middle, p), length = hypot(v.x, v.y)
        let angle = atan2(v.y, v.x), right = (angle / (.pi / 4)).rounded() * .pi / 4
        guard length > 0.02, abs(angle - right) < 0.035 else { return (p, false) }
        return (scale.moved(middle, by: (cos(right) * length, sin(right) * length)), true)
    }

    /// Lines to draw, as points of the photo: a gradient's three bands or an ellipse; `soft` ones are only half there.
    func outlines(on scale: PhotoScale) -> [(points: [Position], soft: Bool)] {
        switch self {
        case .linear(let start, let end):
            let v = scale.vector(start, end), length = max(hypot(v.x, v.y), 1e-6)
            let across = (x: -v.y / length, y: v.x / length)
            func band(_ p: Position) -> [Position] { stride(from: -1.5, through: 1.5, by: 0.125).map { scale.moved(p, by: (across.x * $0, across.y * $0)) } }
            return [(band(start), false), (band(middle), true), (band(end), false)]
        case .radial(let r):
            let axes = Self.axes(r.angle)
            func ellipse(_ share: Double) -> [Position] {
                (0...72).map { i in
                    let t = Double(i) / 36 * .pi, x = cos(t) * r.rx * share, y = sin(t) * r.ry * share
                    return scale.moved(r.center, by: (axes.x.x * x + axes.y.x * y, axes.x.y * x + axes.y.y * y))
                }
            }
            let inner = 1 - r.feather / 100
            return [(ellipse(1), false)] + (inner > 0.05 && inner < 0.98 ? [(ellipse(inner), true)] : [])
        }
    }
}
