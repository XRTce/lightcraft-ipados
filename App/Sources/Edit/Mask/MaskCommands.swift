import LightCraftBridge

/// The kinds of selection a mask is made of.
nonisolated enum MaskKind: String, CaseIterable, Identifiable, Sendable {
    case brush, linear, radial, subject, background, people, sky, object, colorRange, luminanceRange
    var id: String { rawValue }
}

/// How a component changes the mask so far.
nonisolated enum MaskOp: String, CaseIterable, Identifiable, Sendable {
    case add, subtract, intersect
    var id: String { rawValue }
}

nonisolated extension Call {
    /// A new mask, or with `op` a new component of the selected one.
    static func addMask(_ kind: MaskKind, op: MaskOp?, _ shape: [String: JSON] = [:]) -> Call {
        var p = shape.filter { $0.key != "kind" && $0.key != "center" && $0.key != "start" && $0.key != "end" }
        // (points go in as lists here and as objects in `mask.update`)
        for key in ["center", "start", "end"] { if let q = shape[key] { p[key] = .array([q["x"], q["y"]]) } }
        p["kind"] = JSON(kind.rawValue)
        guard let op else { return Call("mask.add", p) }
        p["op"] = JSON(op.rawValue)
        return Call("mask.addComponent", p)
    }
    static func addMask(_ gradient: Gradient, op: MaskOp?) -> Call {
        guard case .object(let shape) = gradient.json else { return Call("mask.add") }
        return addMask(shape["kind"] == "radial" ? .radial : .linear, op: op, shape)
    }
    /// `mask`: the selected one if `nil`.
    static func updateMask(_ mask: Int?, component: Int, shape: JSON) -> Call {
        var p: [String: JSON] = ["component": JSON(component), "shape": shape]
        if let mask { p["id"] = JSON(mask) }
        return Call("mask.update", p)
    }
    static func adjustMask(_ mask: Int, _ values: [String: JSON]) -> Call { Call("mask.adjust", ["id": JSON(mask), "values": .object(values)]) }
    static func refineMask(_ mask: Int, _ value: Double) -> Call { Call("mask.refine", ["id": JSON(mask), "value": JSON(value)]) }
    static func maskSection(_ mask: Int, _ section: String, on: Bool) -> Call {
        Call("mask.sectionEnabled", ["id": JSON(mask), "section": JSON(section), "enabled": JSON(on)])
    }

    static func selectMask(_ mask: Int?) -> Call { Call("mask.select", ["id": mask.map { JSON($0) } ?? .null]) }
    static func renameMask(_ mask: Int, _ name: String) -> Call { Call("mask.rename", ["id": JSON(mask), "name": JSON(name)]) }
    static func invertMask(_ mask: Int) -> Call { Call("mask.invert", ["id": JSON(mask)]) }
    static func showMask(_ mask: Int, _ on: Bool) -> Call { Call("mask.visible", ["id": JSON(mask), "visible": JSON(on)]) }
    static func duplicateMask(_ mask: Int, inverted: Bool = false) -> Call { Call("mask.duplicate", ["id": JSON(mask), "invert": JSON(inverted)]) }
    static func moveMask(_ mask: Int, by delta: Int) -> Call { Call("mask.move", ["id": JSON(mask), "delta": JSON(delta)]) }
    static func deleteMask(_ mask: Int) -> Call { Call("mask.delete", ["id": JSON(mask)]) }
    static let deleteAllMasks = Call("mask.deleteAll")

    /// `action`: `invert`, `duplicate`, `delete`, `rename` (with `name`) or `op` (with `op`).
    static func maskComponent(_ mask: Int?, _ component: Int, _ action: String, _ more: [String: JSON] = [:]) -> Call {
        var p = more
        p["component"] = JSON(component)
        p["action"] = JSON(action)
        if let mask { p["id"] = JSON(mask) }
        return Call("mask.component", p)
    }

    /// The colour at a point of the photo, or the colours of the area to `corner`.
    static func sampleMaskColor(_ mask: Int, component: Int, at p: Position, to corner: Position?, add: Bool) -> Call {
        var q: [String: JSON] = ["id": JSON(mask), "component": JSON(component), "x": JSON(p.x), "y": JSON(p.y), "add": JSON(add)]
        if let corner { (q["x2"], q["y2"]) = (JSON(corner.x), JSON(corner.y)) }
        return Call("mask.sampleColor", q)
    }

    static func pickMaskPointColor(_ mask: Int, at p: Position) -> Call {
        Call("mask.pointColor.pick", ["id": JSON(mask), "x": JSON(p.x), "y": JSON(p.y)])
    }
    static func setMaskPointColor(_ mask: Int, _ index: Int, _ field: String, _ value: Double) -> Call {
        Call("mask.pointColor.set", ["id": JSON(mask), "index": JSON(index), field: JSON(value)])
    }
    static func deleteMaskPointColor(_ mask: Int, _ index: Int) -> Call {
        Call("mask.pointColor.delete", ["id": JSON(mask), "index": JSON(index)])
    }

    static func clearMaskPointColors(_ mask: Int) -> Call { Call("mask.pointColor.clear", ["id": JSON(mask)]) }

    static let maskEffects = Call("mask.effects")
    /// `alike`: also the masks of the same name on the other selected photos.
    static func applyMaskEffect(_ name: String, _ mask: Int, alike: Bool = false) -> Call {
        var p: [String: JSON] = ["name": JSON(name), "id": JSON(mask)]
        if alike { p["photos"] = "selected" }
        return Call("mask.applyEffect", p)
    }
    static func applyMaskEffectToAll(_ name: String) -> Call { Call("mask.applyEffect", ["name": JSON(name), "all": true]) }
    /// `all`: every slider, so it also resets those at rest; else only those that were moved.
    static func saveMaskEffect(_ name: String, _ mask: Int, all: Bool, amount: Bool, brush: Brush?) -> Call {
        var p: [String: JSON] = ["name": JSON(name), "id": JSON(mask), "fields": all ? "all" : "changed", "amount": JSON(amount)]
        if let brush {
            p["brush"] = [
                "size": JSON(brush.size), "feather": JSON(brush.feather), "flow": JSON(brush.flow), "density": JSON(brush.density),
                "auto_mask": JSON(brush.autoMask),
            ]
        }
        return Call("mask.saveEffect", p)
    }
    static func updateMaskEffect(_ name: String, _ mask: Int) -> Call { Call("mask.updateEffect", ["name": JSON(name), "id": JSON(mask)]) }
    static func deleteMaskEffects(_ names: [String]) -> Call { Call("mask.deleteEffect", ["names": JSON(names)]) }
    static func renameMaskEffect(_ name: String, _ to: String) -> Call { Call("mask.renameEffect", ["name": JSON(name), "to": JSON(to)]) }
    static func duplicateMaskEffect(_ name: String) -> Call { Call("mask.duplicateEffect", ["name": JSON(name)]) }
    static func starMaskEffect(_ name: String, _ on: Bool) -> Call { Call("mask.favoriteEffect", ["name": JSON(name), "favorite": JSON(on)]) }
    /// An empty group: none.
    static func groupMaskEffect(_ name: String, _ group: String) -> Call { Call("mask.setEffectGroup", ["name": JSON(name), "group": JSON(group)]) }
    static func renameMaskEffectGroup(_ group: String, _ to: String) -> Call { Call("mask.renameEffectGroup", ["group": JSON(group), "to": JSON(to)]) }
    /// What new masks of a kind start with.
    static func newMaskEffect(_ kind: MaskKind, _ name: String?) -> Call {
        Call("mask.toolEffect", ["tool": JSON(kind == .people ? "prompt" : kind.rawValue), "name": name.map { JSON($0) } ?? .null])
    }
    static func importMaskEffects(_ paths: [String]) -> Call { Call("mask.importEffects", ["paths": JSON(paths)]) }
    /// `names`: all if `nil`.
    static func exportMaskEffects(_ names: [String]?, to path: String) -> Call {
        var p: [String: JSON] = ["path": JSON(path)]
        if let names { p["names"] = JSON(names) }
        return Call("mask.exportEffects", p)
    }
}

/// `mask.effects`.
nonisolated struct MaskEffects: Decodable, Sendable {
    nonisolated struct Effect: Decodable, Identifiable, Sendable {
        let name: String
        let group: String?
        let favorite: Bool?
        var id: String { name }
        /// People pad names to line them up in other apps' menus.
        var title: String { name.split(separator: " ").joined(separator: " ") }
    }
    nonisolated struct Group: Decodable, Identifiable, Sendable {
        let name: String
        let effects: [String]
        var id: String { name }
    }
    let effects: [Effect]
    let groups: [Group]
    let current: String?
    let toolEffects: [String: String]
}
