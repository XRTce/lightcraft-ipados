import CoreGraphics
import Foundation
import LightCraftBridge
import Testing
@testable import LightCraftPad

/// The geometry of the crop, mask and Remove tools, and what they make of the Pencil.
struct ToolGeometryTests {
    private let stage = CGRect(x: 40, y: 30, width: 700, height: 500)
    private let photo = CGSize(width: 3000, height: 2000)

    private func crop(_ r: (Double, Double, Double, Double), angle: Double, flipH: Bool = false, flipV: Bool = false) -> Edits.Crop {
        Edits.Crop(geometry: .init(rect: Edits.Rect(x0: r.0, y0: r.1, x1: r.2, y1: r.3), angle: angle), aspect: nil, flip_h: flipH, flip_v: flipV)
    }
    private func near(_ a: Double, _ b: Double, _ slack: Double = 1e-6) -> Bool { abs(a - b) <= slack }

    // MARK: Crop

    @Test(arguments: [-45.0, -12.5, 0, 7, 45], [(false, false), (true, false), (false, true), (true, true)])
    func theCropFillsTheStageAndPointsComeBack(angle: Double, flips: (Bool, Bool)) {
        let crop = crop((0.2, 0.35, 0.7, 0.8), angle: angle, flipH: flips.0, flipV: flips.1)
        let frame = CropFrame(crop, photo: photo, in: stage)
        let rect = frame.rect(crop.geometry.rect)
        #expect(near(rect.midX, stage.midX) && near(rect.midY, stage.midY))
        #expect(near(rect.width, stage.width) || near(rect.height, stage.height))
        #expect(rect.width <= stage.width + 1e-6 && rect.height <= stage.height + 1e-6)
        let p = frame.crop(frame.point((0.31, 0.77)))
        #expect(near(p.x, 0.31) && near(p.y, 0.77))
    }

    /// To draw a new crop anywhere, all of the turned photo must be on the stage.
    @Test(arguments: [-45.0, -10, 0, 30]) func allOfTheTurnedPhotoIsSeenToDrawACrop(angle: Double) {
        let frame = CropFrame(wholeOf: crop((0.4, 0.4, 0.5, 0.5), angle: angle, flipH: true), photo: photo, in: stage)
        let a = angle * .pi / 180
        for (x, y) in [(-0.5, -0.5), (0.5, -0.5), (0.5, 0.5), (-0.5, 0.5)] {
            let (w, h) = (x * photo.width, y * photo.height)
            let corner = frame.point(((w * cos(a) - h * sin(a)) / photo.width + 0.5, (w * sin(a) + h * cos(a)) / photo.height + 0.5))
            #expect(stage.insetBy(dx: -1e-6, dy: -1e-6).contains(corner))
        }
    }

    /// The photo is drawn turned about its middle and mirrored; the crop's corners must lie where the engine cuts it.
    @Test(arguments: [(false, false), (true, false), (false, true), (true, true)])
    func theTurnedPhotoLiesUnderTheCropAsTheEngineCutsIt(flips: (Bool, Bool)) {
        let angle = 20.0, crop = crop((0.3, 0.3, 0.6, 0.7), angle: angle, flipH: flips.0, flipV: flips.1)
        let frame = CropFrame(crop, photo: photo, in: stage)
        // A place of the photo, turned by the angle as the engine does it…
        let place = (x: 0.42, y: 0.55), a = angle * .pi / 180
        let v = (x: (place.x - 0.5) * photo.width, y: (place.y - 0.5) * photo.height)
        let turned: (x: Double, y: Double) = (x: (v.x * cos(a) - v.y * sin(a)) / photo.width + 0.5, y: (v.x * sin(a) + v.y * cos(a)) / photo.height + 0.5)
        let expected = frame.point(turned)
        // …is where the picture, which already is mirrored, shows it when it is turned on screen.
        let mirrored = (x: v.x * (flips.0 ? -1 : 1) * frame.scale, y: v.y * (flips.1 ? -1 : 1) * frame.scale), s = frame.seen(angle) * .pi / 180
        let seen = CGPoint(x: frame.middle.x + mirrored.x * cos(s) - mirrored.y * sin(s), y: frame.middle.y + mirrored.x * sin(s) + mirrored.y * cos(s))
        #expect(near(seen.x, expected.x) && near(seen.y, expected.y))
    }

    @Test func everyHandleIsFoundAtItsPlaceAndNamedAsTheEngineSeesIt() {
        let rect = CGRect(x: 100, y: 100, width: 400, height: 300)
        for handle in CropHandle.allCases {
            let p = CGPoint(x: rect.midX + handle.side.x * rect.width / 2, y: rect.midY + handle.side.y * rect.height / 2)
            #expect(CropFrame.handle(at: p, of: rect) == handle)
        }
        // A tiny crop can still be moved.
        #expect(CropFrame.handle(at: CGPoint(x: 120, y: 120), of: CGRect(x: 100, y: 100, width: 40, height: 40)) == .move)
        let mirrored = CropFrame(crop((0, 0, 1, 1), angle: 0, flipH: true), photo: photo, in: stage)
        #expect(mirrored.engine(.topLeft) == .topRight && mirrored.engine(.bottom) == .bottom)
    }

    @Test func twoFingersTurnAndZoomAroundTheCropsMiddle() {
        var turn = CropTurn(start: crop((0.2, 0.2, 0.6, 0.8), angle: 3).geometry)
        turn.zoom = 2
        #expect(near(turn.rect.x1 - turn.rect.x0, 0.2) && near(turn.rect.x0 + turn.rect.x1, 0.8))
        turn.zoom = 1000
        #expect(turn.rect.x1 - turn.rect.x0 >= 0.0499)
        turn.degrees = -3.2
        #expect(turn.angle == 0)
        turn.degrees = 80
        #expect(turn.angle == 45)
    }

    // MARK: Gradients

    private let scale = PhotoScale(CGSize(width: 3000, height: 2000))
    private var shapes: [Gradient] {
        [
            .linear(start: Position(x: 0.2, y: 0.3), end: Position(x: 0.5, y: 0.7)),
            .radial(.init(center: Position(x: 0.4, y: 0.6), rx: 0.2, ry: 0.1, angle: 33, feather: 40, invert: true)),
        ]
    }

    @Test func gradientsSurviveTheEnginesForm() { for shape in shapes { #expect(Gradient(shape.json) == shape) } }

    /// A handle that was pulled somewhere is there afterwards, or on the line through it that its axis allows.
    @Test func aHandleFollowsTheFinger() throws {
        for shape in shapes {
            for handle in Gradient.Handle.allCases {
                guard let from = shape.position(handle, on: scale, gap: 0.05) else { continue }
                let to = Position(x: from.x + 0.03, y: from.y - 0.05)
                let after = shape.dragged(handle, from: from, to: to, on: scale)
                let there = try #require(after.shape.position(handle, on: scale, gap: 0.05))
                let miss = scale.vector(to, there), was = scale.vector(to, from)
                #expect(hypot(miss.x, miss.y) < hypot(was.x, was.y), "\(handle)")
                if handle == .body || handle == .start || handle == .end { #expect(hypot(miss.x, miss.y) < 0.02) }
            }
        }
    }

    @Test func rollingTurnsAroundTheMiddleAndKeepsTheLength() throws {
        guard case .linear(let a, let b) = shapes[0], case .linear(let c, let d) = shapes[0].turned(by: 90, on: scale) else {
            Issue.record("not linear")
            return
        }
        let before = scale.vector(a, b), after = scale.vector(c, d)
        #expect(near(hypot(before.x, before.y), hypot(after.x, after.y)) && near(before.x * after.x + before.y * after.y, 0))
        #expect(near(a.x + b.x, c.x + d.x) && near(a.y + b.y, c.y + d.y))
        #expect(after.y * before.x - after.x * before.y > 0, "clockwise, as y points down")
    }

    @Test func theNearestHandleWinsWithinReach() {
        let all = [("a", CGPoint(x: 0, y: 0)), ("b", CGPoint(x: 20, y: 0))]
        #expect(nearest(CGPoint(x: 13, y: 0), all) == "b")
        #expect(nearest(CGPoint(x: 100, y: 0), all) == nil)
    }

    // MARK: Strokes

    private func sample(_ x: Double, _ pressure: Double? = nil) -> LoupeTouch.Sample {
        LoupeTouch.Sample(position: Position(x: x, y: 0.5), pressure: pressure, altitude: .pi / 2, azimuth: 0, roll: 0)
    }

    /// The same samples make the same stroke however the system bundles them, from where it began to where it was lifted.
    @Test func aRecordedStrokeReplaysTheSame() {
        let samples = (0...200).map { sample(0.1 + Double($0) * 0.0007, 0.2 + 0.1 * sin(Double($0) / 9)) }
        func record(by size: Int) -> [StrokeRecorder.Dab] {
            var recorder = StrokeRecorder(curve: PressureCurve(), aspect: 1.5, radius: 0.04)
            var drawn: [StrokeRecorder.Dab] = []
            for start in stride(from: 0, to: samples.count, by: size) { drawn += recorder.add(Array(samples[start..<min(start + size, samples.count)])) }
            #expect(drawn == recorder.dabs, "what is drawn is what is kept")
            recorder.finish()
            return recorder.dabs
        }
        let one = record(by: 1)
        #expect(one == record(by: 7) && one == record(by: 201))
        #expect(one.count < samples.count / 3)
        #expect(one.first?.position == samples.first?.position && one.last?.position == samples.last?.position)
    }

    @Test func aBrushSizeComesBackFromItsPlaceOnTheSlider() {
        for size in [0.002, 0.01, 0.04, 0.25] { #expect(near(Brush.size(at: Brush.position(ofSize: size)), size)) }
        #expect(Brush.radius(1, pressure: nil) == 1 && Brush.radius(1, pressure: 0.2) < Brush.radius(1, pressure: 0.8))
    }

    // MARK: Pencil

    @Test func aFirmerSettingNeedsMorePressure() {
        let light = PressureCurve(firmness: -1), plain = PressureCurve(), firm = PressureCurve(firmness: 1)
        for p in [0.1, 0.25, 0.4] { #expect(light(p) > plain(p) && plain(p) > firm(p)) }
        for curve in [light, plain, firm] {
            #expect(curve(0) == 0 && curve(1) == 1 && curve(.nan) == 1)
            #expect((1...50).allSatisfy { curve(Double($0) / 50) >= curve(Double($0 - 1) / 50) })
        }
    }

    @Test func aFlatPencilWidensAndABarrelRollsPastHalfATurn() {
        #expect(PencilTilt.widening(altitude: .pi / 2) == 1 && PencilTilt.widening(altitude: 0.1) == 2)
        var roll = PencilRoll(3)
        roll.moved(to: -3) // (over the seam at pi)
        #expect(roll.degrees > 0 && roll.degrees < 20)
        roll.moved(to: 3)
        #expect(near(roll.degrees, 0))
    }

    /// Writing presses with about a quarter of what the Pencil can report.
    @Test func ordinaryPressureIsNearlyTheFullBrushAndALightTouchStillPaints() {
        let soft = PressureCurve(amount: PencilSettings.usualAmount), full = PressureCurve(amount: 1)
        func width(_ curve: PressureCurve, _ pressure: Double) -> Double { Brush.radius(1, pressure: curve.paint(pressure)) }
        #expect(width(soft, 0.25) > 0.9 && width(soft, 0.01) > 0.6 && width(soft, 1) == 1)
        #expect(width(full, 0.25) > 0.75 && width(full, 0.01) > 0.2)
        for p in [0.02, 0.1, 0.25] { #expect(width(full, p) < width(soft, p)) }
    }

    private func stroke(_ pressures: [Double?], _ curve: PressureCurve, every seconds: Double = 1 / 240) -> StrokeRecorder {
        var recorder = StrokeRecorder(curve: curve, aspect: 1.5, radius: 0.001)
        for (i, pressure) in pressures.enumerated() {
            var next = sample(0.1 + Double(i) * 0.002, pressure)
            (next.time, next.update) = (100 + Double(i) * seconds, i)
            _ = recorder.add([next])
        }
        return recorder
    }

    /// From nearly nothing to all at once and back: the width gets there, but gradually.
    @Test func theWidthOfAStrokeNeverJumps() throws {
        let jump = Array(repeating: 0.02, count: 60) + Array(repeating: 0.9, count: 120) + Array(repeating: 0.02, count: 120)
        for seconds in [1.0 / 240, 1.0 / 60, 0.5, 0] {
            let widths = stroke(jump, PressureCurve(amount: 1), every: seconds).dabs.map { Brush.radius(1, pressure: $0.pressure) }
            #expect(widths.count == jump.count)
            let most = try #require(zip(widths, widths.dropFirst()).map { abs($1 - $0) }.max())
            #expect(most < 0.35 && widths[179] > 0.95 && widths[299] < 0.4, "\(seconds)")
        }
        // It begins thin however hard the first sample says it is.
        let first = try #require(stroke([1, 1, 1], PressureCurve(amount: 1)).dabs.first)
        #expect(Brush.radius(1, pressure: first.pressure) < 0.4)
    }

    @Test func withPressureOffABrushIsTheSameEverywhere() {
        #expect(stroke([0.01, 0.3, 1], PressureCurve(amount: 0)).dabs.allSatisfy { $0.pressure == nil })
        #expect(stroke([nil, nil], PressureCurve(amount: 1)).dabs.allSatisfy { $0.pressure == nil })
    }

    /// The hardware guesses first and tells later: the finished stroke is the one with the real pressures.
    @Test func aPressureThatArrivesLateIsInTheFinishedStroke() {
        let real = (0..<40).map { 0.1 + 0.3 * sin(Double($0) / 9) * sin(Double($0) / 9) }
        var right = stroke(real, PressureCurve()), guessed = stroke(Array(repeating: 0.33, count: 40), PressureCurve())
        #expect(right.dabs != guessed.dabs)
        for (update, pressure) in real.enumerated() { guessed.correct(update, pressure) }
        guessed.correct(4711, 1)
        right.finish()
        guessed.finish()
        #expect(right.dabs == guessed.dabs)
    }

    // MARK: The brush's preview

    @Test func thePreviewIsWhereItCanBeSeen() {
        let photo = CGRect(x: 0, y: 0, width: 800, height: 600), tip = CGPoint(x: 420, y: 300)
        #expect(BrushPreview.place(radius: 50, near: tip, visible: photo, palette: nil) == tip)
        #expect(BrushPreview.place(radius: 50, near: CGPoint(x: -5, y: 9), visible: photo, palette: nil) == CGPoint(x: 400, y: 300))
        for tip in [tip, CGPoint(x: 10, y: 10), CGPoint(x: 790, y: 590), CGPoint(x: 320, y: 590)] {
            let palette = PalettePlace.frame(at: tip, in: photo.size)
            #expect(photo.contains(palette))
            for radius in [4.0, 40, 120] {
                let at = BrushPreview.place(radius: radius, near: tip, visible: photo, palette: palette)
                #expect(photo.contains(at))
                #expect(!CGRect(x: at.x - radius, y: at.y - radius, width: radius * 2, height: radius * 2).insetBy(dx: radius * 0.3, dy: radius * 0.3).intersects(palette))
            }
        }
    }

    @Test func aSofterBrushFallsOffFromFurtherInside() {
        for feather in [0.0, 30, 100] {
            #expect(BrushPreview.falloff(0, feather: feather) == 1 && BrushPreview.falloff(1.01, feather: feather) == 0)
        }
        #expect(BrushPreview.falloff(0.8, feather: 10) == 1 && BrushPreview.falloff(0.8, feather: 90) < 0.5)
    }
}
