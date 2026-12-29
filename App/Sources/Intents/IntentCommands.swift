nonisolated extension Call {
    static let albums = Call("albums.list")
    static func applyPreset(_ id: String, to photos: [UInt64]) -> Call { Call("preset.apply", ["id": JSON(id), "ids": JSON(photos)]) }
    static func showAlbum(_ id: UInt64) -> Call { Call("library.source", ["kind": "album", "id": JSON(id)]) }
    static let selection = Call("library.state")
}
