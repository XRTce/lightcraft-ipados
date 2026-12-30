import Foundation

/// An engine command with its parameters (docs/control-protocol.md). Views use the names below and in the extensions
/// beside each feature (`extension Call` in a file named `…Commands.swift`); a bridge test checks that every id in
/// those files exists in the engine.
nonisolated struct Call: Sendable, Equatable {
    let id: String
    var parameters: [String: JSON] = [:]

    init(_ id: String, _ parameters: [String: JSON] = [:]) {
        self.id = id
        self.parameters = parameters
    }
}

nonisolated extension Call {
    static let undo = Call("edit.undo")
    static let redo = Call("edit.redo")
    /// Between these two, changes make one undo step. Views use ``LibraryModel/beginDrag()``.
    static let beginInteraction = Call("develop.beginInteraction")
    static let endInteraction = Call("develop.endInteraction")
    static let cancelInteraction = Call("develop.cancelInteraction")

    static let libraryState = Call("library.state")
    static let develop = Call("develop.get")

    enum SelectMode: String { case replace, add, toggle, range }
    static func select(_ ids: some Sequence<UInt64>, active: UInt64? = nil, mode: SelectMode = .replace) -> Call {
        var p: [String: JSON] = ["ids": JSON(ids), "mode": JSON(mode.rawValue)]
        if let active { p["active"] = JSON(active) }
        return Call("library.select", p)
    }
}
