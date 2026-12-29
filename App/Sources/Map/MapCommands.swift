import Foundation

nonisolated extension Call {
    /// The photos of the current view that have a place.
    static let placedPhotos = Call("map.filterPhotos", ["mode": "tagged"])
    static func showOnly(_ ids: [UInt64]) -> Call { Call("library.filter", ["only": JSON(ids)]) }

    // MARK: Saved places

    static let savedPlaces = Call("map.locations")
    static func addPlace(_ p: SavedPlace) -> Call { Call("map.location.add", p.parameters) }
    static func updatePlace(_ p: SavedPlace) -> Call { Call("map.location.update", p.parameters.merging(["id": JSON(p.id)]) { $1 }) }
    static func removePlace(_ id: UInt64) -> Call { Call("map.location.remove", ["id": JSON(id)]) }
    static func photosInPlace(_ id: UInt64) -> Call { Call("map.location.photos", ["id": JSON(id)]) }
    /// After entries of the list were unreadable: the list is right as it is now.
    static let confirmPlaces = Call("map.locations.confirm")
    static func addPlaceFolder(_ name: String, inside parent: UInt64?) -> Call { Call("map.folder.add", ["name": JSON(name), "parent": JSON(parent)]) }
    static func renamePlaceFolder(_ id: UInt64, _ name: String) -> Call { Call("map.folder.update", ["id": JSON(id), "name": JSON(name)]) }
    static func openPlaceFolder(_ id: UInt64, _ open: Bool) -> Call { Call("map.folder.update", ["id": JSON(id), "open": JSON(open)]) }
    /// What it holds moves up.
    static func removePlaceFolder(_ id: UInt64) -> Call { Call("map.folder.remove", ["id": JSON(id)]) }
    static func photosInPlaceFolder(_ id: UInt64) -> Call { Call("map.folder.photos", ["id": JSON(id)]) }

    // MARK: GPS track

    static let track = Call("map.trackLog")
    static func loadTrack(_ gpx: String) -> Call { Call("map.trackLog", ["gpx": JSON(gpx)]) }
    /// `nil`: all tracks of the file.
    static func useTrack(_ index: Int?) -> Call { Call("map.trackLog", ["active": index.map { JSON($0) } ?? "all"]) }
    /// The camera clock's distance to UTC, as `+02:00`.
    static func setTrackOffset(_ offset: String) -> Call { Call("map.trackLog", ["offset": JSON(offset)]) }
    static let clearTrack = Call("map.trackLog", ["clear": true])
    /// Places by capture time, one undo step. `trying`: only counts.
    static func placeFromTrack(_ ids: [UInt64], replacing: Bool, trying: Bool) -> Call {
        Call("photo.autoTagTracklog", ["loaded": true, "ids": JSON(ids), "replace": JSON(replacing), "dryRun": JSON(trying)])
    }
}

nonisolated extension JSON {
    init(_ id: UInt64?) { self = id.map { JSON($0) } ?? .null }
}
