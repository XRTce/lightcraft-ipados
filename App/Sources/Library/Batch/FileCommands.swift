import Foundation

/// Commands that change the photos' files, not only the library.
nonisolated extension Call {
    /// `template`: as `photo.renameTokens` lists its tags. Changes nothing.
    static func renamePreview(_ ids: [UInt64], template: String, start: Int) -> Call {
        on(ids, "photo.renamePreview", ["template": JSON(template), "start": JSON(start)])
    }
    static func rename(_ ids: [UInt64], template: String, start: Int) -> Call {
        on(ids, "photo.rename", ["template": JSON(template), "start": JSON(start)])
    }
    static let renameTokens = Call("photo.renameTokens")
    /// A second file next to the first, unlike a virtual copy.
    static func duplicateFiles(_ ids: [UInt64]) -> Call { on(ids, "photo.duplicate") }
    static func convertToDNG(_ ids: [UInt64]) -> Call { on(ids, "photo.convertToDng") }
    /// Read a file again that another app changed.
    static func reload(_ ids: [UInt64]?) -> Call { on(ids, "photo.reload", ["wait": true]) }
    static func relink(_ id: UInt64, to path: String) -> Call { Call("photo.relink", ["id": JSON(id), "path": JSON(path)]) }
    static func moveFiles(_ ids: [UInt64], to folder: String) -> Call { on(ids, "photo.moveToFolder", ["folder": JSON(folder)]) }

    static func createFolder(_ name: String, in parent: String) -> Call { Call("folder.create", ["parent": JSON(parent), "name": JSON(name)]) }
    static func moveFolder(_ path: String, into parent: String) -> Call { Call("folder.move", ["path": JSON(path), "into": JSON(parent)]) }
    /// `red`… or `none`.
    static func labelFolder(_ path: String, _ label: String) -> Call { Call("folder.label", ["path": JSON(path), "label": JSON(label)]) }
    /// These two only plan the work; ``pumpFolderMetadata`` does it, a little at a time.
    static func readFolderMetadata(_ path: String) -> Call { Call("folder.readMetadata", ["path": JSON(path), "background": true]) }
    static func saveFolderMetadata(_ path: String) -> Call { Call("folder.saveMetadata", ["path": JSON(path), "background": true]) }
    static let pumpFolderMetadata = Call("folder.metadataPump", ["budgetMs": 40])
}
