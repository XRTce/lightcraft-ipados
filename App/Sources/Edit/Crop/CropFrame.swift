import CoreGraphics
import Foundation
import LightCraftBridge

/// A side or corner of the crop, or all of it.
nonisolated enum CropHandle: String, CaseIterable, Sendable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left, move

    /// -1 left or top, 1 right or bottom, 0 neither.
    var side: (x: Double, y: Double) {
        switch self {
        case .topLeft: (-1, -1)
        case .top: (0, -1)
        case .topRight: (1, -1)
        case .right: (1, 0)
        case .bottomRight: (1, 1)
        case .bottom: (0, 1)
        case .bottomLeft: (-1, 1)
        case .left: (-1, 0)
        case .move: (0, 0)
        }
    }

    init(x: Double, y: Double) { self = Self.allCases.first { $0.side == (x, y) } ?? .move }
}

/// How the crop tool shows a photo: the crop upright, the photo turned under it.
///
/// The engine's crop is a rectangle in the frame of the photo turned by the crop's angle around its middle (y down),
/// 0 to 1 of the photo's size. The photo's flips turn the finished picture over, so on screen they mirror all of it.
nonisolated struct CropFrame: Equatable, Sendable {
    /// Any size of the photo's proportions.
    let photo: CGSize
    let flipH: Bool
    let flipV: Bool
    /// The photo's middle on screen, and points of the screen for one of `photo`.
    var middle: CGPoint
    var scale: Double

    /// The crop as large as `stage` allows, in its middle.
    init(_ crop: Edits.Crop, photo: CGSize, in stage: CGRect) {
        (self.photo, flipH, flipV) = (photo, crop.flip_h, crop.flip_v)
        let r = crop.geometry.rect
        let width = max((r.x1 - r.x0) * photo.width, 1e-6), height = max((r.y1 - r.y0) * photo.height, 1e-6)
        scale = max(1e-6, min(stage.width / width, stage.height / height))
        middle = .zero
        let at = point(((r.x0 + r.x1) / 2, (r.y0 + r.y1) / 2))
        middle = CGPoint(x: stage.midX - at.x, y: stage.midY - at.y)
    }

    /// The whole turned photo as large as `stage` allows, for drawing a new crop on it.
    init(wholeOf crop: Edits.Crop, photo: CGSize, in stage: CGRect) {
        let a = abs(crop.geometry.angle) * .pi / 180
        let width = max(photo.width * cos(a) + photo.height * sin(a), 1e-6), height = max(photo.width * sin(a) + photo.height * cos(a), 1e-6)
        (self.photo, flipH, flipV) = (photo, crop.flip_h, crop.flip_v)
        middle = CGPoint(x: stage.midX, y: stage.midY)
        scale = max(1e-6, min(stage.width / width, stage.height / height))
    }

    /// A point of the turned photo on screen, and back.
    func point(_ p: (x: Double, y: Double)) -> CGPoint {
        CGPoint(x: middle.x + (p.x - 0.5) * photo.width * scale * (flipH ? -1 : 1), y: middle.y + (p.y - 0.5) * photo.height * scale * (flipV ? -1 : 1))
    }
    func crop(_ p: CGPoint) -> (x: Double, y: Double) {
        ((p.x - middle.x) / (photo.width * scale) * (flipH ? -1 : 1) + 0.5, (p.y - middle.y) / (photo.height * scale) * (flipV ? -1 : 1) + 0.5)
    }

    /// The crop on screen.
    func rect(_ crop: Edits.Rect) -> CGRect {
        let a = point((crop.x0, crop.y0)), b = point((crop.x1, crop.y1))
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    var photoSize: CGSize { CGSize(width: photo.width * scale, height: photo.height * scale) }

    /// Clockwise degrees by which a photo with these flips is seen turned. One flip turns the other way.
    func seen(_ angle: Double) -> Double { flipH != flipV ? -angle : angle }

    /// The engine's handle for the one at that place on screen.
    func engine(_ handle: CropHandle) -> CropHandle {
        CropHandle(x: handle.side.x * (flipH ? -1 : 1), y: handle.side.y * (flipV ? -1 : 1))
    }

    /// The handle under a finger. Corners win over sides; between them the photo itself is moved.
    static func handle(at p: CGPoint, of rect: CGRect) -> CropHandle {
        // (a small crop keeps its middle to be moved by)
        let reach = (x: min(30, rect.width / 4), y: min(30, rect.height / 4))
        func side(_ v: Double, _ low: Double, _ high: Double, _ inner: Double) -> Double? {
            if v > low - 30, v < low + inner { return -1 }
            if v < high + 30, v > high - inner { return 1 }
            return v > low && v < high ? 0 : nil
        }
        guard let x = side(p.x, rect.minX, rect.maxX, reach.x), let y = side(p.y, rect.minY, rect.maxY, reach.y) else { return .move }
        return CropHandle(x: x, y: y)
    }
}

/// Where a two-finger gesture has turned and scaled the crop it began with.
nonisolated struct CropTurn: Equatable, Sendable {
    let start: Edits.Crop.Geometry
    /// Clockwise degrees on the photo, and how much larger the photo is seen.
    var degrees = 0.0
    var zoom = 1.0

    var angle: Double {
        let a = (start.angle + degrees).clamped(to: -45...45)
        // (level is easy to find again)
        return abs(a) < 0.4 ? 0 : a
    }

    /// Never smaller than a twentieth of the photo.
    var rect: Edits.Rect {
        let r = start.rect, width = r.x1 - r.x0, height = r.y1 - r.y0
        let factor = max(1 / max(zoom, 1e-3), 0.05 / max(min(width, height), 1e-6)).clamped(to: 0.01...20)
        let x = (r.x0 + r.x1) / 2, y = (r.y0 + r.y1) / 2
        return Edits.Rect(x0: x - width / 2 * factor, y0: y - height / 2 * factor, x1: x + width / 2 * factor, y1: y + height / 2 * factor)
    }
}

/// Lines over the crop that help to compose, in parts of its size.
nonisolated enum CropGuide: String, CaseIterable, Identifiable, Sendable {
    case none, thirds, grid, golden, diagonals, triangles
    var id: String { rawValue }

    typealias Line = (from: CGPoint, to: CGPoint)

    func lines(_ size: CGSize) -> [Line] {
        func at(_ parts: [Double]) -> [Line] {
            parts.flatMap { [(CGPoint(x: $0, y: 0), CGPoint(x: $0, y: 1)), (CGPoint(x: 0, y: $0), CGPoint(x: 1, y: $0))] }
        }
        guard size.width > 0, size.height > 0 else { return [] }
        switch self {
        case .none: return []
        case .thirds: return at([1.0 / 3, 2.0 / 3])
        case .grid: return at((1..<8).map { Double($0) / 8 })
        case .golden: return at([0.382, 0.618])
        case .diagonals:
            let short = min(size.width, size.height), x = short / size.width, y = short / size.height
            return [
                (CGPoint(x: 0, y: 0), CGPoint(x: x, y: y)), (CGPoint(x: 1, y: 0), CGPoint(x: 1 - x, y: y)),
                (CGPoint(x: 0, y: 1), CGPoint(x: x, y: 1 - y)), (CGPoint(x: 1, y: 1), CGPoint(x: 1 - x, y: 1 - y)),
            ]
        case .triangles:
            // The diagonal, and from the other corners the lines square to it.
            let w = size.width * size.width / (size.width * size.width + size.height * size.height)
            return [
                (CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1)), (CGPoint(x: 1, y: 0), CGPoint(x: w, y: w)),
                (CGPoint(x: 0, y: 1), CGPoint(x: 1 - w, y: 1 - w)),
            ]
        }
    }
}
