import Foundation

nonisolated extension Call {
    /// Runs in the background; ``previewProgress`` tells how far it is. `full`: every pixel, for looking closely without waiting.
    static func buildPreviews(full: Bool) -> Call { Call("library.buildPreviews", ["size": full ? "full" : "standard", "queue": true]) }
    static let cancelPreviews = Call("library.cancelPreviews")
    static let previewProgress = Call("library.previewProgress")
    static let clearPreviews = Call("library.clearPreviews")
    /// Writes the library file anew, without what is no longer used.
    static let compactLibrary = Call("library.compact")
    static let recheckRaws = Call("library.recheckPreviewOnly", ["all": true])

    /// A folder whose new photos join the library where they are. `nil`: none.
    static func watchFolder(_ path: String?) -> Call { Call("library.autoImport", ["folder": JSON(path), "copy": false]) }
    /// Only looks; what is new comes back as `import`, for ``Engine/importPhotos(_:from:)``.
    static let scanWatchedFolder = Call("library.autoImportScan", ["start": false])
}
