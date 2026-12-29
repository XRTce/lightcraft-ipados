import Foundation

/// The parts of the histogram and the slider each one moves when it is dragged sideways.
nonisolated enum HistogramZone: String, CaseIterable, Identifiable, Sendable {
    case blacks, shadows, exposure, highlights, whites

    var id: String { rawValue }
    var control: String { "light.\(rawValue)" }
    /// Of the histogram's width.
    var range: Range<Double> {
        switch self {
        case .blacks: 0..<0.15
        case .shadows: 0.15..<0.35
        case .exposure: 0.35..<0.65
        case .highlights: 0.65..<0.85
        case .whites: 0.85..<1
        }
    }

    init(at x: Double) { self = Self.allCases.first { x < $0.range.upperBound } ?? .whites }
}

nonisolated enum CompareMode: String, CaseIterable, Identifiable, Sendable {
    case off, sideBySide, split
    var id: String { rawValue }
}

/// Lines over the photo that help to compose.
nonisolated enum GuideGrid: String, CaseIterable, Identifiable, Sendable {
    case none, thirds, golden, squares, diagonals, center

    var id: String { rawValue }

    /// Where vertical and horizontal lines are, 0 to 1.
    var lines: [Double] {
        switch self {
        case .none, .diagonals: []
        case .thirds: [1.0 / 3, 2.0 / 3]
        case .golden: [0.381966, 0.618034]
        case .squares: (1..<8).map { Double($0) / 8 }
        case .center: [0.5]
        }
    }
}
