import CoreGraphics
import Foundation
import LightCraftBridge
import Observation

/// A brush as `mask.brushStroke` takes it.
nonisolated struct Brush: Codable, Equatable, Sendable {
    static let sizes = 0.002...0.25
    /// The radius, as a part of the photo's long edge.
    var size = 0.04
    /// 0 to 100, like the next two.
    var feather = 60.0
    var flow = 100.0
    var density = 100.0
    /// Paint keeps to what looks like the place the stroke began on.
    var autoMask = false

    /// The brush an effect brings, by the engine's names.
    struct Kept: Decodable, Sendable { let size: Double?, feather: Double?, flow: Double?, density: Double?, auto_mask: Bool? }

    func with(_ kept: Kept) -> Brush {
        Brush(
            size: (kept.size ?? size).clamped(to: Self.sizes), feather: (kept.feather ?? feather).clamped(to: 0...100),
            flow: (kept.flow ?? flow).clamped(to: 1...100), density: (kept.density ?? density).clamped(to: 1...100), autoMask: kept.auto_mask ?? autoMask)
    }

    /// Equal steps feel equal at any size.
    static func position(ofSize size: Double) -> Double { log(size / sizes.lowerBound) / log(sizes.upperBound / sizes.lowerBound) }
    static func size(at position: Double) -> Double { sizes.lowerBound * pow(sizes.upperBound / sizes.lowerBound, position) }

    /// The radius of a dab at this pressure, as the engine paints it.
    static func radius(_ radius: Double, pressure: Double?) -> Double { radius * (0.1 + 0.9 * (pressure ?? 1)) }
}

/// One stroke while it is painted: every point the hardware saw, less those too close together to matter.
nonisolated struct StrokeRecorder: Sendable {
    struct Dab: Equatable, Sendable {
        /// On the picture, 0 to 1.
        var position: Position
        var pressure: Double?
    }

    let curve: PressureCurve
    /// All there was, to go over the stroke again when its real pressures are known.
    private var seen: [LoupeTouch.Sample] = []
    private var isCorrected = false
    private var smoothing: PressureSmoothing
    /// Width of the picture over its height, and the least distance of two points in parts of the width.
    private let aspect: Double
    private let spacing: Double
    private(set) var dabs: [Dab] = []
    private var skipped: Dab?

    /// `radius`: the brush's, as a part of the picture's width.
    init(curve: PressureCurve, aspect: Double, radius: Double) {
        self.curve = curve
        smoothing = PressureSmoothing(from: curve.least)
        self.aspect = aspect
        spacing = radius / 12
    }

    /// Without a pressure the brush is full everywhere: for a finger, and where pressure is to change nothing.
    private func dab(_ sample: LoupeTouch.Sample, _ smoothing: inout PressureSmoothing) -> Dab {
        Dab(position: sample.position, pressure: curve.amount > 0 ? sample.pressure.map { smoothing(curve.paint($0), at: sample.time) } : nil)
    }

    /// How the stroke would go on.
    func ahead(_ predicted: [LoupeTouch.Sample]) -> [Dab] {
        var smoothing = smoothing
        return predicted.map { dab($0, &smoothing) }
    }

    /// Returns the dabs to draw.
    mutating func add(_ samples: [LoupeTouch.Sample]) -> ArraySlice<Dab> {
        seen += samples
        return keep(samples)
    }

    private mutating func keep(_ samples: [LoupeTouch.Sample]) -> ArraySlice<Dab> {
        let first = dabs.count
        for sample in samples {
            let dab = dab(sample, &smoothing)
            if let last = dabs.last, distance(last.position, dab.position) < spacing, abs((last.pressure ?? 1) - (dab.pressure ?? 1)) < 0.05 {
                skipped = dab
            } else {
                dabs.append(dab)
                skipped = nil
            }
        }
        return dabs[first...]
    }

    /// The real pressure of a sample that had only an estimate. What is drawn stays; the finished stroke has it.
    mutating func correct(_ update: Int, _ pressure: Double) {
        guard let index = seen.lastIndex(where: { $0.update == update }) else { return }
        seen[index].pressure = pressure
        isCorrected = true
    }

    /// The stroke reaches to where it was lifted.
    mutating func finish() {
        if isCorrected {
            (dabs, skipped, smoothing) = ([], nil, PressureSmoothing(from: curve.least))
            _ = keep(seen)
        }
        if let skipped { dabs.append(skipped) }
        skipped = nil
    }

    private func distance(_ a: Position, _ b: Position) -> Double { hypot(a.x - b.x, (a.y - b.y) / aspect) }
}

/// Draws the running stroke at once, until the engine's picture has it.
protocol StrokeDrawing: AnyObject {
    /// `radius`: on screen. `frame`: the picture's place on screen.
    func begin(radius: Double, feather: Double, erases: Bool, frame: CGRect)
    func draw(_ dabs: ArraySlice<StrokeRecorder.Dab>, predicted: [StrokeRecorder.Dab])
    func finish()
    func clear()
}

/// Follows a finger or the Pencil and gives back the finished stroke. The mask brush and the Remove brush share it.
@Observable
final class StrokePainter {
    @ObservationIgnored weak var canvas: StrokeDrawing?
    /// Where it paints, in the loupe's coordinates.
    private(set) var tip: CGPoint?
    /// The brush's radius as a part of the long edge, wider for a tilted Pencil.
    private(set) var size = 0.0
    /// Where it painted last, on the picture.
    @ObservationIgnored private(set) var last: Position?
    @ObservationIgnored private var recorder: StrokeRecorder?

    var isPainting: Bool { recorder != nil }

    func begin(_ touch: LoupeTouch, brush: Brush, erases: Bool, in editor: EditorModel) {
        guard let map = editor.map, let first = touch.samples.first else { return }
        size = brush.size * (touch.isPencil && PencilSettings.tiltWidens ? PencilTilt.widening(altitude: first.altitude) : 1)
        size = size.clamped(to: Brush.sizes)
        recorder = StrokeRecorder(curve: PencilSettings.curve, aspect: map.aspect(), radius: size / map.widthInLongEdges())
        canvas?.begin(radius: size * editor.longEdgeOnScreen, feather: brush.feather, erases: erases, frame: editor.frame)
        move(touch)
    }

    func move(_ touch: LoupeTouch) {
        guard var recorder else { return }
        self.recorder = nil // (the array inside is changed in place, not copied)
        let new = recorder.add(touch.samples)
        canvas?.draw(new, predicted: recorder.ahead(touch.predicted))
        self.recorder = recorder
        tip = touch.location
        last = touch.position
    }

    func correct(_ update: Int, _ pressure: Double) { recorder?.correct(update, pressure) }

    /// The whole stroke, or `nil` when it was given up.
    func end(_ touch: LoupeTouch) -> [StrokeRecorder.Dab]? {
        guard touch.phase == .ended, recorder != nil else {
            cancel()
            return nil
        }
        move(touch)
        recorder?.finish()
        let dabs = recorder?.dabs
        (recorder, tip) = (nil, nil)
        canvas?.finish()
        return dabs
    }

    func cancel() {
        guard recorder != nil else { return }
        (recorder, tip) = (nil, nil)
        canvas?.clear()
    }

    nonisolated deinit {}
}
