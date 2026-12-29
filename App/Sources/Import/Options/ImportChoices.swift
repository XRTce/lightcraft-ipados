import Foundation

/// How photos from one source are imported. Remembered for each source by its name.
nonisolated struct ImportChoices: Codable, Equatable, Sendable {
    nonisolated enum Folders: String, Codable, CaseIterable, Identifiable, Sendable { case date, month, yearMonth, flat; var id: Self { self } }

    var folders = Folders.date
    /// A template; empty keeps the names.
    var rename = ""
    var renameStart = 1.0
    /// What `{event}` in the template stands for.
    var event = ""
    var album: UInt64?
    /// Id of the develop preset.
    var preset: String?
    var metadataPreset: String?
    /// Separated by commas.
    var keywords = ""
    var backup: SavedFolder?
    /// Each original is removed from the source once its copy is verified and in the library.
    var removesOriginals = false

    var usesEvent: Bool { rename.localizedCaseInsensitiveContains("{event}") }

    /// Why the import cannot start with these.
    var problem: String? {
        usesEvent && event.trimmingCharacters(in: .whitespaces).isEmpty ? String(localized: "The file names use {event}: type the event's name.") : nil
    }

    /// `library.import`'s parameters. `staged`: the files are our own temporary copies.
    func parameters(paths: [String], newAlbum: String, staged: Bool, backup: String?) -> [String: JSON] {
        var p: [String: JSON] = [
            "paths": JSON(paths), "mode": staged || removesOriginals ? "move" : "copy", "organize": JSON(folders.rawValue),
        ]
        func text(_ key: String, _ value: String) {
            let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { p[key] = JSON(value) }
        }
        text("rename", rename)
        if p["rename"] != nil { p["renameStart"] = JSON(max(renameStart, 1).rounded()) }
        if usesEvent { text("event", event) }
        text("albumName", newAlbum)
        if p["albumName"] == nil, let album { p["album"] = JSON(album) }
        if let preset { p["preset"] = JSON(preset) }
        if let metadataPreset { p["metadataPreset"] = JSON(metadataPreset) }
        let words = keywords.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !words.isEmpty { p["keywords"] = JSON(words) }
        if let backup { p["backup"] = JSON(backup) }
        return p
    }

    // MARK: Remembering

    private static let key = "importChoices"
    private static var all: [String: ImportChoices] { stored(key) }

    private static func stored(_ key: String) -> [String: ImportChoices] {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([String: ImportChoices].self, from: $0) } ?? [:]
    }

    /// Named by the person, for any source.
    static var presets: [String: ImportChoices] {
        get { stored("importPresets") }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "importPresets") }
    }

    static func remembered(for source: String) -> ImportChoices { all[source] ?? ImportChoices() }

    func remember(for source: String) {
        var all = Self.all
        all[source] = self
        UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: Self.key)
    }
}
