import Foundation

/// What a double-tap or a squeeze of the Pencil does here.
nonisolated enum PencilAction: String, CaseIterable, Identifiable, Sendable {
    case toggleEraser, previousTool, showPalette, showOriginal, undo, nothing
    var id: String { rawValue }
}

/// How hard one must press for how much paint.
nonisolated struct PressureCurve: Equatable, Sendable {
    /// How much of the brush pressure takes away at most. The engine's own range, down to a tenth of the brush and no
    /// paint at all, makes a light touch look like a fault.
    private static let deepest = 0.85

    /// -1 (a light hand paints fully) to 1 (only a firm hand does).
    var firmness = 0.0
    /// How much pressure changes the brush: 0 (not at all) to 1.
    var amount = 1.0

    /// From no pressure (0) to the full brush (1). `pressure`: a part of the most the Pencil can report, which is about four
    /// times an average touch. Rises fast and levels off, so that ordinary writing is already near the full brush.
    func callAsFunction(_ pressure: Double) -> Double {
        guard pressure.isFinite else { return 1 }
        let left = 1 - min(1, max(0, pressure) / (0.45 * pow(2, firmness)))
        return 1 - left * left
    }

    /// The least the engine is given, for the lightest touch.
    var least: Double { 1 - Self.deepest * amount }
    /// What the engine is given.
    func paint(_ pressure: Double) -> Double { least + (1 - least) * self(pressure) }
}

/// Pressure as the brush follows it: with a little delay, so the width of a stroke never jumps, and beginning thin. The first
/// values the hardware gives are only guesses.
nonisolated struct PressureSmoothing: Sendable {
    /// Seconds until the brush is two thirds of the way to a new pressure.
    private static let delay = 0.04
    private var value: Double
    private var time: Double?

    init(from value: Double) { self.value = value }

    mutating func callAsFunction(_ paint: Double, at now: Double) -> Double {
        // (the Pencil is read 240 times a second; a rest or a missing time counts as no more than a frame)
        let passed = time.map { now - $0 } ?? 0
        time = now
        value += (paint - value) * (1 - exp(-(passed > 0 ? min(passed, 1 / 60) : 1 / 240) / Self.delay))
        return value
    }
}

nonisolated enum PencilTilt {
    /// How much wider a brush is when the Pencil lies `altitude` radians above the glass: not above 50°, double below 20°.
    static func widening(altitude: Double) -> Double {
        let upright = 50 * Double.pi / 180, flat = 20 * Double.pi / 180
        return 1 + ((upright - altitude) / (upright - flat)).clamped(to: 0...1)
    }
}

/// How far the barrel was rolled clockwise since the stroke began, in degrees, past the point where the Pencil's angle starts over.
nonisolated struct PencilRoll: Sendable {
    private var last: Double
    private(set) var degrees = 0.0

    /// `UITouch.rollAngle` as radians clockwise, seen from above the glass. Apple does not document its direction; on an
    /// Apple Pencil Pro it grows counterclockwise.
    static func clockwise(_ rollAngle: Double) -> Double { -rollAngle }

    init(_ radians: Double) { last = radians }

    mutating func moved(to radians: Double) {
        degrees += remainder(radians - last, 2 * .pi) * 180 / .pi
        last = radians
    }
}

/// Values people set once for all windows.
nonisolated enum PencilSettings {
    static let firmnessKey = "pencil.firmness", amountKey = "pencil.amount", tiltKey = "pencil.tiltWidens", rollKey = "pencil.rollTurns", onlyKey = "pencil.onlyDraws"
    static let tapKey = "pencil.tap", squeezeKey = "pencil.squeeze"
    /// What the person chose here for this gesture; `nil`: the system's setting counts.
    static func chosen(_ key: String) -> PencilAction? { store.string(forKey: key).flatMap(PencilAction.init) }
    private static var store: UserDefaults { .standard }

    /// A mask wants an even brush.
    static let usualAmount = 0.4
    static var curve: PressureCurve {
        PressureCurve(firmness: store.double(forKey: firmnessKey), amount: store.object(forKey: amountKey) as? Double ?? usualAmount)
    }
    static var tiltWidens: Bool { store.bool(forKey: tiltKey) }
    static var rollTurns: Bool { store.object(forKey: rollKey) as? Bool ?? true }
}
