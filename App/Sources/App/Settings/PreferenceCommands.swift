import Foundation

nonisolated extension Call {
    /// Without parameters: as they are.
    static func preferences(_ changed: [String: JSON] = [:]) -> Call { Call("library.preferences", changed) }
    static let stopAllTasks = Call("activity.cancel", ["all": true])
    static func stopTask(_ id: UInt64) -> Call { Call("activity.cancel", ["id": JSON(id)]) }
}

/// `library.preferences`: what new photos get, and how much space thumbnails may take.
nonisolated struct LibraryPreferences: Decodable, Equatable, Sendable {
    nonisolated struct Import: Decodable, Equatable, Sendable {
        var rawPreset: String?
        var otherPreset: String?
        var cameraDetail: Bool?
        var copyright: String?
        var creator: String?
    }
    var `import`: Import
    var cacheMb: Int
}
