import Foundation

nonisolated extension Call {
    static let labelNames = Call("label.names")
    static let labelSets = Call("label.sets")
    /// An empty name brings the colour's own back.
    static func setLabelNames(_ names: [String: String]) -> Call { Call("label.setNames", ["names": .object(names.mapValues { JSON($0) })]) }
    static func applyLabelSet(_ name: String) -> Call { Call("label.applySet", ["name": JSON(name)]) }
    /// The names as they are now.
    static func saveLabelSet(_ name: String) -> Call { Call("label.saveSet", ["name": JSON(name)]) }
    static func deleteLabelSet(_ name: String) -> Call { Call("label.deleteSet", ["name": JSON(name)]) }
}
