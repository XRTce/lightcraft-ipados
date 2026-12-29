import Foundation

/// The part of a clip between two handles, in seconds.
nonisolated struct VideoTrim: Equatable, Sendable {
    let duration: Double
    private(set) var start: Double
    private(set) var end: Double
    /// Shorter clips can't be made.
    var shortest: Double { min(0.1, duration) }

    init(duration: Double) {
        self.duration = duration.isFinite ? max(0, duration) : 0
        start = 0
        end = self.duration
    }

    var isWhole: Bool { start <= 0 && end >= duration }
    mutating func moveStart(to time: Double) { start = min(max(0, time), end - shortest) }
    mutating func moveEnd(to time: Double) { end = max(min(duration, time), start + shortest) }

    /// `1:02.5`
    static func text(_ seconds: Double) -> String {
        let tenths = Int((seconds * 10).rounded())
        return String(format: "%d:%02d.%d", tenths / 600, tenths / 10 % 60, tenths % 10)
    }
}
