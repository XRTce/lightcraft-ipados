import LightCraftBridge

/// How a spot is repaired, and the two eye corrections, which are drawn alike.
nonisolated enum RemoveMode: String, CaseIterable, Identifiable, Sendable {
    case remove, heal, clone, fill, redEye, petEye
    var id: String { rawValue }
    var isEye: Bool { self == .redEye || self == .petEye }
}

nonisolated extension Call {
    private static func pair(_ x: Double, _ y: Double) -> JSON { .array([JSON(x), JSON(y)]) }

    /// `size`: the radius as a part of the long edge.
    static func addSpot(_ mode: RemoveMode, _ points: [Position], size: Double, feather: Double, opacity: Double) -> Call {
        Call(
            "spot.add",
            [
                "mode": JSON(mode.rawValue), "points": .array(points.map { pair($0.x, $0.y) }), "size": JSON(size), "feather": JSON(feather),
                "opacity": JSON(opacity),
            ])
    }
    static func selectSpot(_ index: Int?) -> Call { Call("spot.select", ["index": index.map { JSON($0) } ?? .null]) }
    static func moveSpot(_ index: Int, by x: Double, _ y: Double) -> Call { Call("spot.update", ["index": JSON(index), "move": pair(x, y)]) }
    /// The place the repair is taken from, relative to the spot.
    static func spotSource(_ index: Int, _ x: Double, _ y: Double) -> Call { Call("spot.update", ["index": JSON(index), "source": pair(x, y)]) }
    /// `field`: `size`, `feather`, `opacity` or `mode`.
    static func changeSpot(_ index: Int, _ field: String, _ value: JSON) -> Call { Call("spot.update", ["index": JSON(index), field: value]) }
    static func newSource(_ index: Int) -> Call { Call("spot.refreshSource", ["index": JSON(index)]) }
    static func deleteSpot(_ index: Int) -> Call { Call("spot.delete", ["index": JSON(index)]) }
    static func findDust(_ sensitivity: Double) -> Call { Call("spot.findDust", ["sensitivity": JSON(sensitivity)]) }
    /// Hairs, dust and scratches of a film scan, inside the crop.
    static func findFilmDefects(_ sensitivity: Double) -> Call { Call("spot.findFilmDefects", ["sensitivity": JSON(sensitivity), "area": "crop"]) }
    /// Small dark or red marks on the skin of faces. Needs the model that finds faces.
    static func findBlemishes(_ sensitivity: Double) -> Call { Call("spot.findBlemishes", ["sensitivity": JSON(sensitivity)]) }
    /// Give the other selected photos this photo's spots.
    static let syncSpots = Call("develop.sync", ["groups": ["spots"]])

    static func addEye(_ center: Position, radius: Double, pet: Bool) -> Call {
        Call("redeye.add", ["center": pair(center.x, center.y), "rx": JSON(radius), "ry": JSON(radius), "pet": JSON(pet)])
    }
    static func deleteEye(_ index: Int) -> Call { Call("redeye.delete", ["index": JSON(index)]) }
    static func catchlight(_ index: Int, _ on: Bool) -> Call { Call("redeye.catchlight", ["index": JSON(index), "on": JSON(on)]) }
}
