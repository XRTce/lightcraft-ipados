import Foundation

/// A preset or profile, as `presets.list` and `profiles.list` have it.
nonisolated struct LookItem: Decodable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let group: String
    let favorite: Bool
    var builtin: Bool?
    var imported: Bool?
    /// Made for this camera only.
    var camera: String?
    var cameraModel: String?
    /// What a person has to know about it: not all of it can be used, who measured it…
    var note: String?

    var isOwnPreset: Bool { builtin == false }
    /// An imported profile that can change its group and name; camera profiles stay where they are.
    var isMovable: Bool { imported == true && !id.hasPrefix("dcp:") }
}

nonisolated struct LookGroup: Equatable, Identifiable, Sendable {
    let name: String
    let looks: [LookItem]
    /// Starred, so it is listed before the others.
    var isFavorite = false
    /// Not a real group: the favourites of all of them.
    var isFavorites = false
    var id: String { isFavorites ? "favorites" : "group.\(name)" }

    /// In the engine's order, starred groups first; favourites are repeated in a group of their own at the top. `empty`: groups
    /// that are there without looks.
    static func groups(
        of looks: [LookItem], favorites: String, matching search: String = "", starred: Set<String> = [], empty: [String] = []
    ) -> [LookGroup] {
        let shown = search.isEmpty ? looks : looks.filter { $0.name.localizedStandardContains(search) || $0.group.localizedStandardContains(search) }
        var names: [String] = []
        for look in shown where !names.contains(look.group) { names.append(look.group) }
        if search.isEmpty { names += empty.filter { !names.contains($0) } }
        names = names.filter(starred.contains) + names.filter { !starred.contains($0) }
        let favorite = shown.filter(\.favorite)
        return (favorite.isEmpty ? [] : [LookGroup(name: favorites, looks: favorite, isFavorites: true)])
            + names.map { name in LookGroup(name: name, looks: shown.filter { $0.group == name }, isFavorite: starred.contains(name)) }
    }
}

/// `preset.import` and `profile.import`.
nonisolated struct LookImport: Decodable, Sendable {
    let imported: [JSON]
    /// Presets: how many are there already. Profiles: `[[file, why]]`.
    var skipped: JSON?
    var failed: [[JSON]]?
    /// Local adjustments, which became mask effects.
    var effects: [JSON]?
    /// Profiles found among presets.
    var lookProfiles: [JSON]?
    /// `[[file, why]]`
    var lookProfilesSkipped: [[JSON]]?
    /// The mask effects are there, but could not be written to disk.
    var notSaved: String?

    /// Settings of the presets that LightCraft has nothing like, by the names their files use.
    var leftOut: [String] { Set(imported.flatMap { $0["unmapped"].array.compactMap(\.string) }).sorted() }

    /// (only their import looks for profiles)
    var isOfPresets: Bool { lookProfiles != nil }

    /// What was chosen for Presets or Profiles, sorted by what it is: files of either kind end in `.xmp`, and the engine tells
    /// them apart only among presets.
    static func calls(for paths: [String], asProfiles: Bool) -> [Call] {
        guard asProfiles else { return [.importPresets(paths)] }
        let isPreset = { (path: String) in ["xmp", "lrtemplate", "lcpreset"].contains(URL(filePath: path).pathExtension.lowercased()) }
        let presets = paths.filter(isPreset), others = paths.filter { !isPreset($0) }
        return (presets.isEmpty ? [] : [.importPresets(presets)]) + (others.isEmpty ? [] : [.importProfiles(others)])
    }

    /// What to tell the person: how many arrived, and every file that did not.
    var report: String {
        var lines = [String(localized: "\(imported.count) imported.")]
        if let n = lookProfiles?.count, n > 0 { lines.append(String(localized: "Profiles, listed under Profiles: \(n).")) }
        if let n = effects?.count, n > 0 { lines.append(String(localized: "\(n) became mask effects.")) }
        if let n = skipped?.double, n > 0 { lines.append(String(localized: "\(Int(n)) were already there.")) }
        let left = (failed ?? []) + (skipped?.array ?? []).map(\.array) + (lookProfilesSkipped ?? [])
        if !leftOut.isEmpty { lines.append(String(localized: "Without a counterpart here and left out: \(leftOut.formatted()).")) }
        if let notSaved { lines.append(notSaved) }
        if !left.isEmpty { lines.append(String(localized: "Not imported:") + "\n" + failures(left)) }
        return lines.joined(separator: "\n")
    }
}

nonisolated extension Call {
    static let presets = Call("presets.list")
    static let profiles = Call("profiles.list")
    /// `amount` in percent, 0 to 200.
    static func applyPreset(_ id: String, amount: Double = 100, to photo: UInt64) -> Call {
        Call("preset.apply", ["id": JSON(id), "amount": JSON(amount), "ids": JSON([photo])])
    }
    static func createPreset(_ name: String, in group: String, _ settings: [SettingsGroup]) -> Call {
        Call("preset.create", ["name": JSON(name), "group": JSON(group), "groups": JSON(settings.map(\.rawValue))])
    }
    static func updatePreset(_ id: String) -> Call { Call("preset.update", ["id": JSON(id)]) }
    static func renamePreset(_ id: String, _ name: String) -> Call { Call("preset.rename", ["id": JSON(id), "name": JSON(name)]) }
    static func movePreset(_ id: String, to group: String) -> Call { Call("preset.move", ["id": JSON(id), "group": JSON(group)]) }
    static func deletePreset(_ id: String) -> Call { Call("preset.delete", ["id": JSON(id)]) }
    static func favoritePreset(_ id: String, _ on: Bool) -> Call { Call("preset.favorite", ["id": JSON(id), "favorite": JSON(on)]) }
    static func createPresetGroup(_ name: String) -> Call { Call("preset.createGroup", ["name": JSON(name)]) }
    static func favoritePresetGroup(_ name: String, _ on: Bool) -> Call { Call("preset.favoriteGroup", ["name": JSON(name), "favorite": JSON(on)]) }
    static func renamePresetGroup(_ name: String, _ new: String) -> Call { Call("preset.renameGroup", ["name": JSON(name), "to": JSON(new)]) }
    static func deletePresetGroup(_ name: String, holding ids: [String]) -> Call { Call("preset.deleteGroup", ["name": JSON(name), "expect": JSON(ids)]) }
    static func importPresets(_ paths: [String]) -> Call { Call("preset.import", ["paths": JSON(paths)]) }
    /// `ids` or a whole `group`.
    static func exportPresets(ids: [String]? = nil, group: String? = nil, to path: String) -> Call {
        var p: [String: JSON] = ["path": JSON(path)]
        if let ids { p["ids"] = JSON(ids) }
        if let group { p["group"] = JSON(group) }
        return Call("preset.export", p)
    }

    static func favoriteProfile(_ id: String, _ on: Bool) -> Call { Call("profile.favorite", ["id": JSON(id), "favorite": JSON(on)]) }
    static func importProfiles(_ paths: [String]) -> Call { Call("profile.import", ["paths": JSON(paths)]) }
    static func renameProfile(_ id: String, _ name: String) -> Call { Call("profile.renameImported", ["id": JSON(id), "name": JSON(name)]) }
    static func deleteProfile(_ id: String) -> Call { Call("profile.deleteImported", ["id": JSON(id)]) }
    /// A new name makes a new group.
    static func moveProfile(_ id: String, to group: String) -> Call { Call("profile.moveImported", ["id": JSON(id), "group": JSON(group)]) }
    static func renameProfileGroup(_ name: String, _ new: String) -> Call { Call("profile.renameGroup", ["group": JSON(name), "name": JSON(new)]) }
    static func deleteProfileGroup(_ name: String) -> Call { Call("profile.deleteGroup", ["group": JSON(name)]) }
}
