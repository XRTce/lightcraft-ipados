import Foundation

nonisolated extension Call {
    /// In the background, as a task.
    static func makeSmartPreviews(of ids: [UInt64]) -> Call { Call("library.smartPreviews", ["ids": JSON(ids), "background": true, "queue": true]) }
    static func deleteSmartPreviews(of ids: [UInt64]) -> Call { Call("library.smartPreviews", ["ids": JSON(ids), "discard": true]) }
    static let smartPreviews = Call("library.smartPreviewsLocation")
    static func findMissing(in folder: String) -> Call { Call("library.findMissing", ["folder": JSON(folder)]) }
    static let showMissing = Call("library.source", ["kind": "missing"])
}
