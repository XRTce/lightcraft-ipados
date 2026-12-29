import Foundation

nonisolated extension Call {
    static func add(_ ids: [UInt64]?, toAlbum album: UInt64) -> Call { on(ids, "album.addPhotos", ["id": JSON(album)]) }
    static func remove(_ ids: [UInt64]?, fromAlbum album: UInt64) -> Call { on(ids, "album.removePhotos", ["id": JSON(album)]) }
    static func cover(_ photo: UInt64, ofAlbum album: UInt64) -> Call { Call("album.setCover", ["id": JSON(album), "photo": JSON(photo)]) }
    /// Before the photo `before`, or to the end. Sorts the view by the album's own order.
    static func move(_ ids: [UInt64], before: UInt64?, inAlbum album: UInt64) -> Call {
        var p: [String: JSON] = ["album": JSON(album), "ids": JSON(ids)]
        if let before { p["before"] = JSON(before) }
        return Call("album.orderPhotos", p)
    }

    /// One place, in the album on screen.
    static func moveInAlbum(earlier: Bool, _ ids: [UInt64]?) -> Call { on(ids, earlier ? "album.moveEarlier" : "album.moveLater") }
    static func setOrder(_ ids: [UInt64], ofAlbum album: UInt64) -> Call { Call("album.setPhotoOrder", ["album": JSON(album), "ids": JSON(ids)]) }
    /// `nil`: the Quick Collection.
    static func setTarget(_ album: UInt64?) -> Call { Call("album.setTarget", ["id": album.map { JSON($0) } ?? .null]) }
    static func toggleTarget(_ ids: [UInt64]?) -> Call { on(ids, "album.toggleTarget") }
    static let clearQuickCollection = Call("album.clearQuick")

    static func createAlbum(_ name: String, folder: Bool = false, in parent: UInt64? = nil, photos: [UInt64]? = nil) -> Call {
        var p: [String: JSON] = ["name": JSON(name), "folder": JSON(folder)]
        if let parent { p["parent"] = JSON(parent) }
        if let photos { p["ids"] = JSON(photos) }
        return Call("album.create", p)
    }
    /// `rules`: as `library.filter` takes them.
    static func createSmartAlbum(_ name: String, rules: JSON, in parent: UInt64? = nil) -> Call {
        var p: [String: JSON] = ["name": JSON(name), "rules": rules]
        if let parent { p["parent"] = JSON(parent) }
        return Call("album.createSmart", p)
    }
    static func setRules(_ rules: JSON, name: String, ofAlbum id: UInt64) -> Call {
        Call("album.setRules", ["id": JSON(id), "rules": rules, "name": JSON(name)])
    }
    static let ruleFields = Call("album.ruleFields")

    static func renameAlbum(_ id: UInt64, to name: String) -> Call { Call("album.rename", ["id": JSON(id), "name": JSON(name)]) }
    static func duplicateAlbum(_ id: UInt64) -> Call { Call("album.duplicate", ["id": JSON(id)]) }
    static func deleteAlbum(_ id: UInt64) -> Call { Call("album.delete", ["id": JSON(id)]) }
    /// `parent` `nil`: the top level.
    static func moveAlbum(_ id: UInt64, into parent: UInt64?) -> Call { Call("album.move", ["id": JSON(id), "parent": parent.map { JSON($0) } ?? .null]) }
    static func placeAlbum(_ id: UInt64, in parent: UInt64?, before: UInt64) -> Call {
        Call("album.reorder", ["id": JSON(id), "parent": parent.map { JSON($0) } ?? .null, "before": JSON(before)])
    }
    static func sortAlbums(in parent: UInt64?) -> Call { Call("album.sort", ["parent": parent.map { JSON($0) } ?? .null]) }

    static func renameFolder(_ path: String, to name: String) -> Call { Call("folder.rename", ["path": JSON(path), "name": JSON(name)]) }
    static func removeFolder(_ path: String) -> Call { Call("library.removeFolder", ["path": JSON(path)]) }
    /// Import its new files and follow renamed ones.
    static func synchronizeFolder(_ path: String) -> Call { Call("folder.synchronize", ["path": JSON(path)]) }
}

nonisolated extension Album {
    var isSmart: Bool { smart == true }
    /// Photos can be put in and taken out.
    var isOrdinary: Bool { !folder && !isSmart }
}

nonisolated extension [Album] {
    /// Every album and folder with all in them.
    var flattened: [Album] { flatMap { [$0] + $0.children.flattened } }
    var hasSmart: Bool { contains { $0.isSmart || $0.children.hasSmart } }
    func find(_ id: UInt64) -> Album? { flattened.first { $0.id == id } }
    /// The folder `id` is in; `nil` at the top level.
    func parent(of id: UInt64) -> UInt64? { flattened.first { $0.children.contains { $0.id == id } }?.id }
}
