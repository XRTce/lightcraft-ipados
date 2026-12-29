nonisolated extension Call {
    /// {settings: {layout, image, page, job}, papers: [{name, width, height}], …}; lengths are inches.
    static let printSettings = Call("print.get")
    static let resetPrint = Call("print.reset")
    static func setPrint(_ change: [String: JSON]) -> Call { Call("print.set", change) }
    /// A frame of a package; lengths are inches. → {id, cell, pages}
    static func addFrame(_ frame: [String: JSON]) -> Call { Call("print.cell.add", frame) }
    static func moveFrame(_ id: Int, _ x: Double, _ y: Double, snaps: Bool) -> Call {
        Call("print.cell.move", ["id": JSON(id), "x": JSON(x), "y": JSON(y), "snap": JSON(snaps)])
    }
    static func resizeFrame(_ id: Int, _ width: Double, _ height: Double, snaps: Bool) -> Call {
        Call("print.cell.resize", ["id": JSON(id), "width": JSON(width), "height": JSON(height), "snap": JSON(snaps)])
    }
    static func deleteFrame(_ id: Int) -> Call { Call("print.cell.delete", ["id": JSON(id)]) }
    static func setFramePhoto(_ id: Int, _ photo: UInt64) -> Call { Call("print.cell.photo", ["id": JSON(id), "photo": JSON(photo)]) }
    static func setFramePage(_ id: Int, _ page: Int) -> Call { Call("print.cell.page", ["id": JSON(id), "page": JSON(page)]) }
    /// `order`: toBack, backward, forward or toFront.
    static func stackFrame(_ id: Int, _ order: String) -> Call { Call("print.cell.stack", ["id": JSON(id), "order": JSON(order)]) }
    static let packFrames = Call("print.layout.autoLayout")
    static let clearFrames = Call("print.layout.clear")
    /// {page, pages}
    static let newPrintPage = Call("print.layout.newPage")
    /// {folders: [{name, default, templates}], templates: [{name, folder}]}
    static let printTemplates = Call("print.template.list")
    static func savePrintTemplate(_ name: String) -> Call { Call("print.template.save", ["name": JSON(name)]) }
    static func applyPrintTemplate(_ name: String) -> Call { Call("print.template.apply", ["name": JSON(name)]) }
    static func movePrintTemplate(_ name: String, to folder: String) -> Call { Call("print.template.move", ["name": JSON(name), "folder": JSON(folder)]) }
    static func addPrintFolder(_ name: String) -> Call { Call("print.template.folder.create", ["name": JSON(name)]) }
    static func renamePrintFolder(_ name: String, to new: String) -> Call { Call("print.template.folder.rename", ["name": JSON(name), "to": JSON(new)]) }
    /// Its templates go back to the default folder.
    static func deletePrintFolder(_ name: String) -> Call { Call("print.template.folder.delete", ["name": JSON(name)]) }
    static func deletePrintTemplate(_ name: String) -> Call { Call("print.template.delete", ["name": JSON(name)]) }
    static func importPrintTemplate(_ path: String) -> Call { Call("print.template.import", ["path": JSON(path)]) }
    static func exportPrintTemplate(_ name: String, to path: String) -> Call { Call("print.template.export", ["name": JSON(name), "path": JSON(path)]) }

    static func slideshowPlayback(_ change: [String: JSON] = [:]) -> Call { Call("slideshow.playback", change) }
    /// {templates: [{id, name}]}
    static let slideshowTemplates = Call("slideshow.templates.list")
    /// `area`: layout, overlays or titles. Without a change it reads them.
    static func slideshowStyle(_ area: String, _ change: [String: JSON] = [:]) -> Call {
        switch area {
        case "layout": Call("slideshow.layout", change)
        case "overlays": Call("slideshow.overlays", change)
        default: Call("slideshow.titles", change)
        }
    }
    static func saveSlideshowTemplate(_ name: String) -> Call { Call("slideshow.templates.save", ["name": JSON(name)]) }
    static func updateSlideshowTemplate(_ id: String) -> Call { Call("slideshow.templates.update", ["id": JSON(id)]) }
    static func renameSlideshowTemplate(_ id: String, _ name: String) -> Call { Call("slideshow.templates.rename", ["id": JSON(id), "name": JSON(name)]) }
    static func deleteSlideshowTemplate(_ id: String) -> Call { Call("slideshow.templates.delete", ["id": JSON(id)]) }
    static func importSlideshowTemplate(_ path: String) -> Call { Call("slideshow.templates.import", ["path": JSON(path)]) }
    static func exportSlideshowTemplate(_ id: String, to path: String) -> Call { Call("slideshow.templates.export", ["id": JSON(id), "path": JSON(path)]) }
    static func applySlideshowTemplate(_ id: String) -> Call { Call("slideshow.templates.apply", ["id": JSON(id)]) }
    static func exportSlideshow(_ format: String, to path: String, _ photos: [UInt64]) -> Call {
        Call("slideshow.export", ["format": JSON(format), "path": JSON(path), "ids": JSON(photos)])
    }
    static let slideshowExportStatus = Call("slideshow.exportStatus")
}
