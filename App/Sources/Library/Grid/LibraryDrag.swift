import SwiftUI
import UniformTypeIdentifiers

/// Photos on their way from the grid to an album, or an album on its way to another place in the sidebar. Only this app
/// understands it.
nonisolated struct LibraryDrag: Codable, Transferable, Sendable {
    var photos: [UInt64] = []
    var album: UInt64?

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .libraryDrag).visibility(.ownProcess)
    }
}

nonisolated extension UTType {
    static let libraryDrag = UTType(exportedAs: "io.github.xrtce.lightcraft.library-drag")
}
