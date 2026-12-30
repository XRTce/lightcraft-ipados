import Foundation

/// Which photos the grid shows.
nonisolated enum PhotoSource: Hashable, Sendable {
    case all, recentlyAdded, picks, missing, recentlyDeleted
    /// Also a folder of albums: the photos of every album in it.
    case album(UInt64)
    /// Where the files are, by path.
    case folder(String)

    /// `nil` for a source the app does not offer.
    init?(_ state: LibraryState) {
        switch state.source["kind"].string {
        case "all": self = .all
        case "recentlyAdded": self = .recentlyAdded
        case "picks": self = .picks
        case "missing": self = .missing
        case "recentlyDeleted": self = .recentlyDeleted
        case "album":
            guard let id = state.source["id"].double else { return nil }
            self = .album(UInt64(id))
        case "libraryFolder":
            guard let path = state.libraryFolder else { return nil }
            self = .folder(path)
        default: return nil
        }
    }

    var parameters: [String: JSON] {
        switch self {
        case .all: ["kind": "all"]
        case .recentlyAdded: ["kind": "recentlyAdded"]
        case .picks: ["kind": "picks"]
        case .missing: ["kind": "missing"]
        case .recentlyDeleted: ["kind": "recentlyDeleted"]
        case .album(let id): ["kind": "album", "id": JSON(id)]
        case .folder(let path): ["kind": "libraryFolder", "path": JSON(path)]
        }
    }
}

nonisolated extension Call {
    static func show(_ source: PhotoSource) -> Call { Call("library.source", source.parameters) }
    static let selectAll = Call("library.selectAll")
    /// (the engine's own `library.selectNone` keeps the active photo selected: the first tap on it would take it away)
    static let selectNone = Call("library.select", ["ids": []])

    /// `ids` `nil`: the selection.
    static func on(_ ids: [UInt64]?, _ id: String, _ parameters: [String: JSON] = [:]) -> Call {
        var p = parameters
        if let ids { p["ids"] = JSON(ids) }
        return Call(id, p)
    }

    // MARK: Culling

    /// `advance`: then go to the next photo.
    static func rate(_ rating: Int, _ ids: [UInt64]? = nil, advance: Bool = false) -> Call {
        on(ids, "photo.rate", ["rating": JSON(rating), "advance": JSON(advance)])
    }
    /// `pick`, `reject` or `none`.
    static func flag(_ flag: String, _ ids: [UInt64]? = nil, advance: Bool = false) -> Call {
        on(ids, "photo.flag", ["flag": JSON(flag), "advance": JSON(advance)])
    }
    /// `red`, `yellow`, `green`, `blue`, `purple` or `none`.
    static func label(_ label: String, _ ids: [UInt64]? = nil, advance: Bool = false) -> Call {
        on(ids, "photo.label", ["label": JSON(label), "advance": JSON(advance)])
    }

    /// None, pick, reject, none.
    static func cycleFlag(_ ids: [UInt64]? = nil, advance: Bool = false) -> Call { on(ids, "photo.cycleFlag", ["advance": JSON(advance)]) }
    static func stepFlag(up: Bool, _ ids: [UInt64]? = nil, advance: Bool = false) -> Call {
        on(ids, up ? "photo.increaseFlag" : "photo.decreaseFlag", ["advance": JSON(advance)])
    }
    static func stepRating(up: Bool, _ ids: [UInt64]? = nil, advance: Bool = false) -> Call {
        on(ids, up ? "photo.increaseRating" : "photo.decreaseRating", ["advance": JSON(advance)])
    }
    /// Among the photos in view.
    static func selectBy(_ what: [String: JSON]) -> Call { Call("library.selectBy", what) }

    // MARK: Photos

    /// A closed stack goes whole: it is one photo in the grid.
    static func delete(_ ids: [UInt64]?) -> Call {
        var call = on(ids, "photo.delete")
        call.parameters["stacks"] = true
        return call
    }
    static func restore(_ ids: [UInt64]?) -> Call { on(ids, "photo.restore") }
    /// Afterwards nothing is chosen: the engine would choose the next photo, which nobody did, and a tap on it would leave it out.
    static let deleteChosen = [delete(nil), selectNone]
    static func deletePermanently(_ ids: [UInt64]?) -> Call { on(ids, "photo.deletePermanently") }
    static let emptyRecentlyDeleted = Call("library.emptyRecentlyDeleted")
    static func rotate(right: Bool, _ ids: [UInt64]?) -> Call { on(ids, right ? "photo.rotateRight" : "photo.rotateLeft") }
    static func flip(vertically: Bool, _ ids: [UInt64]?) -> Call { on(ids, vertically ? "photo.flipVertical" : "photo.flipHorizontal") }
    static func virtualCopy(_ ids: [UInt64]?) -> Call { on(ids, "photo.virtualCopy") }
    /// Photos whose file is not where it was: `[{id, path}]`.
    static let missingPhotos = Call("library.missing")

    // MARK: Stacks

    /// The active photo comes on top.
    static func stack(_ ids: [UInt64]?) -> Call { on(ids, "stack.group") }
    static func unstack(_ ids: [UInt64]?) -> Call { on(ids, "stack.ungroup") }
    static func takeOutOfStack(_ ids: [UInt64]?) -> Call { on(ids, "stack.remove") }
    static func toggleStack(_ ids: [UInt64]?) -> Call { on(ids, "stack.toggle") }
    /// These two: the active photo.
    static let topOfStack = Call("stack.setTop")
    static let splitStack = Call("stack.split")
    static let moveUpInStack = Call("stack.moveUp")
    static let moveDownInStack = Call("stack.moveDown")
    /// Photos taken at most `gap` seconds apart.
    static func autoStack(gap: Int) -> Call { Call("stack.auto", ["gap": JSON(gap)]) }
    static let expandStacks = Call("stack.expandAll")
    static let collapseStacks = Call("stack.collapseAll")

    // MARK: Sort

    static func sort(key: String? = nil, ascending: Bool? = nil, group: String? = nil) -> Call {
        var p: [String: JSON] = [:]
        if let key { p["key"] = JSON(key) }
        if let ascending { p["ascending"] = JSON(ascending) }
        if let group { p["group"] = JSON(group) }
        return Call("library.sort", p)
    }
    static let shuffle = Call("library.shuffle")
}
