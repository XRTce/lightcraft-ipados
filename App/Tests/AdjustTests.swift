import Foundation
import LightCraftBridge
import Testing
@testable import LightCraftPad

struct AdjustTests {
    /// A slider the engine gains must get a place, not end up under More.
    @Test func everySliderHasASection() async throws {
        let engine = try await Engine.open()
        let develop = try #require(try await engine.develop())
        #expect(!develop.controls.isEmpty)
        #expect(develop.controls(.other).map(\.id) == [])
    }

    /// `ControlList` shows sliders by part, so one in a part no view asks for could not be reached.
    @Test func partsOfTheSameSectionDoNotOverlap() {
        #expect(AdjustPlace(of: "detail.nrLum").part == .noise)
        #expect(AdjustPlace(of: "detail.sharpenAmount").part == .sharpening)
        #expect(AdjustPlace(of: "optics.aiDefringe").part == .defringe)
        #expect(AdjustPlace(of: "something.new").section == .other)
    }

    @Test func curvePointsStayInOrder() throws {
        var curve = CurvePoints([])
        // (outside the macros: they cannot expand a mutating call)
        let inserted = curve.insert(Position(x: 0.5, y: 0.5))
        let middle = try #require(inserted)
        curve.move(middle, to: Position(x: 2, y: -1))
        #expect(curve.points[middle].x < curve.points[middle + 1].x)
        #expect(curve.points[middle].y == 0)
        let second = curve.insert(Position(x: curve.points[middle].x, y: 0.9))
        #expect(second == nil)
        curve.remove(0)
        #expect(curve.points.count == 3, "the ends stay")
        curve.remove(middle)
        #expect(curve.points.count == 2)
    }

    @Test func histogramZonesCoverTheWholeWidth() {
        #expect(HistogramZone(at: -0.1) == .blacks)
        #expect(HistogramZone(at: 1.2) == .whites)
        for (left, right) in zip(HistogramZone.allCases, HistogramZone.allCases.dropFirst()) { #expect(left.range.upperBound == right.range.lowerBound) }
    }
}
