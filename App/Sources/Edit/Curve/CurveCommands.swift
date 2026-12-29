import Foundation
import LightCraftBridge

nonisolated struct CurvePresets: Decodable, Equatable, Sendable {
    nonisolated struct Preset: Decodable, Equatable, Identifiable, Sendable {
        let name: String
        var builtin: Bool?
        var id: String { name }
    }
    let presets: [Preset]
    /// The one the photo's curves are.
    let current: String?
}

nonisolated extension Call {
    static func curve(_ channel: CurveChannel, _ points: [Position]) -> Call {
        Call("develop.curve", ["channel": JSON(channel.rawValue), "points": .array(points.map { .array([JSON($0.x), JSON($0.y)]) })])
    }
    static func resetCurve(_ channel: CurveChannel) -> Call { Call("curve.reset", ["channel": JSON(channel.rawValue)]) }
    static let curvePresets = Call("curve.presets")
    static func applyCurvePreset(_ name: String) -> Call { Call("curve.applyPreset", ["name": JSON(name)]) }
    static func saveCurvePreset(_ name: String) -> Call { Call("curve.savePreset", ["name": JSON(name)]) }
    static func deleteCurvePreset(_ name: String) -> Call { Call("curve.deletePreset", ["name": JSON(name)]) }
    static func exportCurvePresets(to path: String) -> Call { Call("curve.exportPresets", ["path": JSON(path)]) }
    static func importCurvePresets(_ paths: [String]) -> Call { Call("curve.importPresets", ["paths": JSON(paths)]) }
}
