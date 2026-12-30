import CoreGraphics
import LightCraftBridge
import Testing
import UIKit
@testable import LightCraftPad

/// With the system's model, where the system has it. (No simulator has it yet.)
struct TapObjectTests {
    /// Two balls on grass.
    private var balls: CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 900, height: 600), format: format).image { context in
            UIColor(red: 0.25, green: 0.5, blue: 0.2, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
            for (x, color) in [(200.0, UIColor.red), (700, .blue)] {
                color.setFill()
                context.cgContext.fillEllipse(in: CGRect(x: x - 110, y: 90, width: 220, height: 220))
            }
        }.cgImage!
    }

    private func isSelected(_ found: Coverage, _ x: Double, _ y: Double) -> Bool {
        found.values[Int(y * Double(found.height)) * Int(found.width) + Int(x * Double(found.width))] > 127
    }

    @Test func aTapSelectsWhatIsThereAndMoreTapsCorrectIt() async throws {
        let red = Position(x: 0.222, y: 0.333), blue = Position(x: 0.778, y: 0.333), grass = (x: 0.5, y: 0.9)
        guard (try? await TapObject.prepare()) != nil, let one = try? await TapObject.coverage(of: balls, at: [red]) else { return }
        #expect(isSelected(one, red.x, red.y) && !isSelected(one, blue.x, blue.y) && !isSelected(one, grass.x, grass.y))
        let both = try #require(try await TapObject.coverage(of: balls, at: [red, blue]))
        #expect(isSelected(both, red.x, red.y) && isSelected(both, blue.x, blue.y) && !isSelected(both, grass.x, grass.y))
    }

    @Test func aTapTakesBackAnEarlierOneAtTheSameSpot() {
        let (a, b) = (Position(x: 0.2, y: 0.2), Position(x: 0.7, y: 0.7)), near = Position(x: 0.705, y: 0.7)
        #expect(corrected(on: [a, b], off: [], adds: false, at: near) == ([a], [near]))
        #expect(corrected(on: [a], off: [b], adds: true, at: near) == ([a, near], []))
        #expect(corrected(on: [b], off: [], adds: false, at: near) == ([b], [near]), "an object needs a point on it")
    }
}
