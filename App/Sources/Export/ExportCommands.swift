nonisolated extension Call {
    static let exportPresets = Call("export.presets")
    static func saveExportPreset(_ name: String, _ settings: ExportSettings) -> Call {
        Call("export.savePreset", ["name": JSON(name), "params": .object(settings.parameters)])
    }
    static func deleteExportPreset(_ name: String) -> Call { Call("export.deletePreset", ["name": JSON(name)]) }
    /// `top` is shown; the stack stays open.
    static func stack(_ photos: [UInt64], top: UInt64) -> Call { Call("stack.group", ["ids": JSON(photos), "top": JSON(top), "collapsed": false]) }
    /// {tokens: [{tag, meaning, example}]}
    static let nameTokens = Call("photo.renameTokens")
    static func gpu(_ on: Bool) -> Call { Call("app.gpu", ["enabled": JSON(on), "wait": false]) }
}
