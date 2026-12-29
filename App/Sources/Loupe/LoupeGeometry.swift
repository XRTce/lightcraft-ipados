import CoreGraphics
import LightCraftBridge

/// Where a photo's picture lies in the loupe. All in the loupe's points, except where pixels are named.
nonisolated struct LoupeGeometry: Equatable, Sendable {
    static let maximumZoom = 16.0

    let bounds: CGSize
    /// The picture's width over its height, as it is shown: turned and cropped.
    let aspect: Double

    /// The picture's size at zoom 1: all of it is seen.
    var fitted: CGSize {
        guard aspect > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let height = bounds.width / aspect
        return height > bounds.height ? CGSize(width: bounds.height * aspect, height: bounds.height) : CGSize(width: bounds.width, height: height)
    }

    /// The zoom at which one pixel of the photo is one of the screen. `native`: the photo's pixels along the picture's long side.
    func actualSize(native: Double, displayScale: Double) -> Double {
        native / max(max(fitted.width, fitted.height) * displayScale, 1)
    }

    /// Where a double-tap goes from the whole picture: to actual size, or closer where that would hardly be larger.
    func closeUp(native: Double, displayScale: Double) -> Double {
        let actual = actualSize(native: native, displayScale: displayScale)
        return actual > 1.2 ? min(actual, Self.maximumZoom) : 2
    }

    /// How many times the pixels of the loupe a sharp part needs: those of the screen, but never more than the photo has.
    func sharpness(zoom: Double, native: Double, displayScale: Double) -> Double {
        min(zoom, max(1, actualSize(native: native, displayScale: displayScale)))
    }

    /// The part of a picture lying at `frame` that is seen, or `nil` when it is not in the loupe.
    func part(of frame: CGRect) -> Part? {
        let seen = CGRect(origin: .zero, size: bounds).intersection(frame)
        guard frame.width > 0, frame.height > 0, !seen.isNull, seen.width > 0, seen.height > 0 else { return nil }
        return Part(
            x: (seen.minX - frame.minX) / frame.width, y: (seen.minY - frame.minY) / frame.height, width: seen.width / frame.width,
            height: seen.height / frame.height)
    }

    static func place(_ part: Part, in frame: CGRect) -> CGRect {
        CGRect(x: frame.minX + part.x * frame.width, y: frame.minY + part.y * frame.height, width: part.width * frame.width, height: part.height * frame.height)
    }

    /// The point of the picture in the middle of the loupe, 0 to 1.
    func middle(of frame: CGRect) -> CGPoint {
        guard frame.width > 0, frame.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        return CGPoint(x: (bounds.width / 2 - frame.minX) / frame.width, y: (bounds.height / 2 - frame.minY) / frame.height)
    }

    /// The picture at `zoom` with `point` of it as near to the middle as its edges allow: no gap beside a picture that is larger
    /// than the loupe, and one that is smaller is centred.
    func frame(zoom: Double, middle point: CGPoint) -> CGRect {
        let size = CGSize(width: fitted.width * zoom, height: fitted.height * zoom)
        func start(_ length: Double, _ room: Double, _ at: Double) -> Double {
            length <= room ? (room - length) / 2 : (room / 2 - at * length).clamped(to: room - length...0)
        }
        return CGRect(x: start(size.width, bounds.width, point.x), y: start(size.height, bounds.height, point.y), width: size.width, height: size.height)
    }

    /// The zoom at which the photo keeps its size when the loupe gets another one: the iPad was turned, a window resized.
    func zoom(keeping zoom: Double, from old: LoupeGeometry) -> Double {
        guard zoom > 1.01, fitted.width > 0 else { return 1 }
        return (zoom * old.fitted.width / fitted.width).clamped(to: 1...Self.maximumZoom)
    }

    /// A picture that is nearly as many pixels as it covers is put on whole ones: drawn between them it would blur.
    static func onPixels(_ frame: CGRect, texture: CGSize, displayScale s: Double) -> CGRect {
        guard abs(frame.width * s - texture.width) < 1.5, abs(frame.height * s - texture.height) < 1.5 else { return frame }
        return CGRect(x: (frame.minX * s).rounded() / s, y: (frame.minY * s).rounded() / s, width: texture.width / s, height: texture.height / s)
    }

    /// Left, top, right and bottom of `frame` in Metal's coordinates: -1 to 1, y up.
    func clip(_ frame: CGRect) -> SIMD4<Float> {
        SIMD4(
            Float(frame.minX / bounds.width * 2 - 1), Float(1 - frame.minY / bounds.height * 2), Float(frame.maxX / bounds.width * 2 - 1),
            Float(1 - frame.maxY / bounds.height * 2))
    }
}
