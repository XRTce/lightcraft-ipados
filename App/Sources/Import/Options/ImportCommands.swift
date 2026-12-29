nonisolated extension Call {
    /// [{name, fields}]
    static let metadataPresets = Call("metadata.presets")
    static func saveMetadataPreset(_ name: String, _ fields: [String: JSON]) -> Call {
        Call("metadata.savePreset", ["name": JSON(name), "fields": .object(fields)])
    }
    /// [{id, name, group}]
    static let developPresets = Call("presets.list")
}
