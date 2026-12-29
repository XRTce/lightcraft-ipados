import LightCraftBridge

nonisolated extension Call {
    private static func list(_ p: (x: Double, y: Double)) -> JSON { .array([JSON(p.x), JSON(p.y)]) }
    private static func list(_ r: Edits.Rect) -> JSON { .array([r.x0, r.y0, r.x1, r.y1].map { JSON($0) }) }

    static func cropDrag(_ handle: CropHandle, from: (x: Double, y: Double), to: (x: Double, y: Double), start: Edits.Rect) -> Call {
        Call("crop.drag", ["handle": JSON(handle.rawValue), "from": list(from), "to": list(to), "start": list(start)])
    }
    /// A new crop between two points, inside the photo and in the locked aspect.
    static func cropBox(from: (x: Double, y: Double), to: (x: Double, y: Double)) -> Call { Call("crop.box", ["from": list(from), "to": list(to)]) }
    static func straighten(_ angle: Double, from start: Edits.Crop.Geometry) -> Call {
        Call("crop.straighten", ["angle": JSON(angle), "from": ["rect": list(start.rect), "angle": JSON(start.angle)]])
    }
    static func crop(_ rect: Edits.Rect, angle: Double) -> Call { Call("crop.set", ["rect": list(rect), "angle": JSON(angle)]) }
    /// `aspect`: one of the engine's names, or `[width, height]`.
    static func cropAspect(_ aspect: JSON) -> Call { Call("crop.aspect", ["aspect": aspect]) }
    static let cropAspects = Call("crop.aspects")
    static func saveAspect(_ name: String, _ width: Double, _ height: Double) -> Call {
        Call("crop.customAspect.save", ["name": JSON(name), "aspect": .array([JSON(width), JSON(height)])])
    }
    static func deleteAspect(_ name: String) -> Call { Call("crop.customAspect.delete", ["name": JSON(name)]) }
    /// To a place among the saved ones.
    static func moveAspect(_ name: String, to place: Int) -> Call { Call("crop.customAspect.move", ["name": JSON(name), "to": JSON(place)]) }
    /// The engine's own ratios can be hidden, but not deleted.
    static func hideAspect(_ aspect: JSON, _ hidden: Bool) -> Call { Call("crop.builtinAspect.hide", ["aspect": aspect, "hidden": JSON(hidden)]) }
    static let cropToFilmFrame = Call("crop.toFilmFrame")
    static let turnCrop = Call("crop.rotateAspect")
    static let resetCrop = Call("crop.reset")
    static let autoStraighten = Call("crop.autoStraighten")
    static let suggestCrops = Call("crop.suggest")
    static func applyCrop(_ suggestion: CropSuggestions.Suggestion) -> Call {
        Call("crop.applySuggestion", ["rect": suggestion.rect, "suggestionFor": suggestion.suggestionFor])
    }

    static func rotateLeft(_ photo: UInt64) -> Call { Call("photo.rotateLeft", ["ids": JSON([photo])]) }
    static func rotateRight(_ photo: UInt64) -> Call { Call("photo.rotateRight", ["ids": JSON([photo])]) }
    static func flipHorizontal(_ photo: UInt64) -> Call { Call("photo.flipHorizontal", ["ids": JSON([photo])]) }
    static func flipVertical(_ photo: UInt64) -> Call { Call("photo.flipVertical", ["ids": JSON([photo])]) }

    static func perspective(_ mode: String) -> Call { Call("geometry.upright", ["mode": JSON(mode)]) }
    /// Lines that should be level or plumb, in the guides' coordinates.
    static func guides(_ lines: [(Position, Position)]) -> Call {
        Call("geometry.guides", ["guides": .array(lines.map { .array([$0.0.x, $0.0.y, $0.1.x, $0.1.y].map { JSON($0) }) })])
    }
    static func constrainCrop(_ on: Bool) -> Call { Call("geometry.constrainCrop", ["enabled": JSON(on)]) }

    static let history = Call("history.list")
    static func goToStep(_ index: Int) -> Call { Call("history.restore", ["index": JSON(index)]) }
}

nonisolated struct CropSuggestions: Decodable, Sendable {
    nonisolated struct Suggestion: Decodable, Equatable, Sendable { let rect: JSON; let kept: Double?; let suggestionFor: JSON }
    let suggestions: [Suggestion]
    let reason: String?
}

/// `crop.aspects`.
nonisolated struct CropAspects: Decodable, Sendable {
    nonisolated struct Aspect: Decodable, Identifiable, Equatable, Sendable {
        let name: String
        let aspect: JSON
        let builtin: Bool
        let hidden: Bool
        var id: String { name }
    }
    let aspects: [Aspect]
}
