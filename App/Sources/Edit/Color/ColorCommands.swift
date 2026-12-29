import Foundation
import LightCraftBridge

nonisolated extension Call {
    /// `{index}` of the new sample.
    static func addPointColor(_ p: Position) -> Call { Call("pointColor.pick", at(p)) }
    static func deletePointColor(_ index: Int) -> Call { Call("pointColor.delete", ["index": JSON(index)]) }
    /// All samples as they should be.
    static func pointColors(_ samples: [Edits.PointColor]) -> Call {
        merge(["point_colors": .array(samples.map(\.json))], label: "Point Color")
    }
    /// `nil`: all wheels.
    static func resetWheel(_ wheel: String?) -> Call { Call("grading.resetWheel", ["wheel": JSON(wheel ?? "all")]) }
    static func copyWheel(_ wheel: String) -> Call { Call("grading.copyWheel", ["wheel": JSON(wheel)]) }
    static func pasteWheel(_ wheel: String) -> Call { Call("grading.pasteWheel", ["wheel": JSON(wheel)]) }
}

nonisolated extension Edits.PointColor {
    var json: JSON {
        [
            "hue": JSON(hue), "chroma": JSON(chroma), "lum": JSON(lum), "hue_shift": JSON(hue_shift), "sat_shift": JSON(sat_shift),
            "lum_shift": JSON(lum_shift), "variance": JSON(variance), "range": JSON(range), "hue_range": JSON(hue_range),
            "sat_range": JSON(sat_range), "lum_range": JSON(lum_range),
        ]
    }
}
