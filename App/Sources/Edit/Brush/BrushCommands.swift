import LightCraftBridge

nonisolated extension Call {
    /// `points`: of the photo, in the masks' coordinates, one per dab.
    static func brushStroke(mask: Int?, _ dabs: [StrokeRecorder.Dab], at points: [Position], brush: Brush, erase: Bool) -> Call {
        var p: [String: JSON] = [
            "points": .array(points.map { .array([JSON($0.x), JSON($0.y)]) }), "size": JSON(brush.size), "feather": JSON(brush.feather),
            "flow": JSON(brush.flow), "density": JSON(brush.density), "erase": JSON(erase), "autoMask": JSON(brush.autoMask),
        ]
        if let mask { p["id"] = JSON(mask) }
        if dabs.contains(where: { $0.pressure != nil }) { p["pressure"] = .array(dabs.map { JSON($0.pressure ?? 1) }) }
        return Call("mask.brushStroke", p)
    }
}
