import Foundation

nonisolated extension Call {
    /// `part` of the filter; what it does not name stays.
    static func filter(_ part: [String: JSON]) -> Call { Call("library.filter", part) }
    static let clearFilter = Call("library.clearFilter")
    static let toggleFilters = Call("library.toggleFilters")
    /// `year`, `month` or `day`.
    static func dateHistogram(by step: String) -> Call { Call("library.dateHistogram", ["by": JSON(step)]) }
    static let filterPresets = Call("filter.presets")
    static func applyFilterPreset(_ name: String) -> Call { Call("filter.applyPreset", ["name": JSON(name)]) }
    static func saveFilterPreset(_ name: String) -> Call { Call("filter.savePreset", ["name": JSON(name)]) }
    static func deleteFilterPreset(_ name: String) -> Call { Call("filter.deletePreset", ["name": JSON(name)]) }
    static let keywords = Call("keyword.list")
    static func findSimilar(to photo: UInt64) -> Call { Call("library.findSimilar", ["id": JSON(photo)]) }
}

/// One active part of a filter, as a chip that can be taken away.
nonisolated struct FilterChip: Identifiable, Equatable, Sendable {
    let id: String
    let text: String
    /// The part of the filter that removes it.
    let clearing: [String: JSON]
}

nonisolated enum FilterText {
    /// Metadata a photo can lack, by the engine's names.
    static let missing: [(id: String, title: String)] = [
        ("gps", String(localized: "Place")), ("keywords", String(localized: "Keywords")), ("title", String(localized: "Title")),
        ("caption", String(localized: "Caption")), ("camera", String(localized: "Camera")), ("lens", String(localized: "Lens")),
        ("creator", String(localized: "Creator")), ("copyright", String(localized: "Copyright")), ("rating", String(localized: "Rating")),
        ("flag", String(localized: "Flag")), ("label", String(localized: "Color Label")),
    ]
    static let texts: [(id: String, title: String)] = [
        ("camera", String(localized: "Camera")), ("lens", String(localized: "Lens")), ("person", String(localized: "Person")),
        ("filmStock", String(localized: "Film")), ("filmCamera", String(localized: "Film Camera")), ("filmLens", String(localized: "Film Lens")),
    ]
    static let merged: [(id: String, title: String)] = [
        ("any", String(localized: "Any Merged Photo")), ("hdr", String(localized: "HDR")), ("panorama", String(localized: "Panorama")),
        ("hdrPanorama", String(localized: "HDR Panorama")),
    ]

    static func flag(_ id: String) -> String {
        id == "pick" ? String(localized: "Pick") : id == "reject" ? String(localized: "Reject") : String(localized: "No Flag")
    }

    static func kind(_ filter: JSON) -> String? {
        if filter["jpegOnly"].bool == true { return String(localized: "JPEG") }
        return switch filter["kind"].string {
        case "image": String(localized: "Images")
        case "raw": String(localized: "Raw")
        case "video": String(localized: "Videos")
        default: nil
        }
    }

    /// What `filter` (as `library.state` gives it) shows besides all photos. The search text is not among them: it is in
    /// the search field.
    static func chips(_ filter: JSON) -> [FilterChip] {
        var chips: [FilterChip] = []
        func add(_ id: String, _ text: String, _ clearing: [String: JSON]? = nil) { chips.append(FilterChip(id: id, text: text, clearing: clearing ?? [id: .null])) }

        if let rating = filter["rating"].double.map({ Int($0) }), rating > 0 || filter["ratingOp"].string != "atLeast" {
            let sign = switch filter["ratingOp"].string {
            case "exactly": "="
            case "atMost": "≤"
            default: "≥"
            }
            add("rating", "\(sign) \(rating) ★", ["rating": 0, "ratingOp": "atLeast"])
        }
        let flags = filter["flags"].array.compactMap(\.string) + [filter["flag"].string].compactMap { $0 }
        if !flags.isEmpty { add("flags", flags.map(flag).joined(separator: ", "), ["flags": [], "flag": .null]) }
        var labels = filter["labels"].array.compactMap(\.string) + [filter["label"].string].compactMap { $0 }
        if filter["unlabeled"].bool == true { labels.append("none") }
        if !labels.isEmpty {
            add("labels", labels.map(PhotoActions.title(ofLabel:)).joined(separator: ", "), ["labels": [], "label": .null, "unlabeled": false])
        }
        if let kind = kind(filter) { add("kind", kind, ["kind": .null, "jpegOnly": false]) }
        if let edited = filter["edited"].bool { add("edited", edited ? String(localized: "Edited") : String(localized: "Not Edited")) }
        if let copy = filter["virtualCopy"].bool { add("virtualCopy", copy ? String(localized: "Virtual Copies") : String(localized: "Originals")) }
        if let id = filter["merged"].string { add("merged", merged.first { $0.id == id }?.title ?? id) }
        if let id = filter["missing"].string { add("missing", String(localized: "Without \(missing.first { $0.id == id }?.title ?? id)")) }
        if let keyword = filter["keyword"].string { add("keyword", keyword.replacing("|", with: " › ")) }
        for (id, title) in texts { if let text = filter[id].string { add(id, "\(title): \(text)") } }
        if let date = filter["date"].string { add("date", DateTimeline.title(date)) }
        switch (filter["dateFrom"].string, filter["dateTo"].string) {
        case (let from?, let to?): add("dates", "\(DateTimeline.title(from)) – \(DateTimeline.title(to))", ["dateFrom": .null, "dateTo": .null])
        case (let from?, nil): add("dates", String(localized: "From \(DateTimeline.title(from))"), ["dateFrom": .null])
        case (nil, let to?): add("dates", String(localized: "Until \(DateTimeline.title(to))"), ["dateTo": .null])
        case (nil, nil): break
        }
        if !filter["only"].array.isEmpty || filter["onlyNone"].bool == true { add("only", String(localized: "Chosen Photos"), ["only": [], "onlyNone": false]) }
        let rules = filter["ruleSet"]["rules"].array.count
        if rules > 0 { add("ruleSet", counted("^[\(rules) rule](inflect: true)")) }
        if let folder = filter["folder"].string { add("folder", URL(filePath: folder).lastPathComponent) }
        if let folder = filter["libraryFolder"].string { add("libraryFolder", URL(filePath: folder).lastPathComponent) }
        if let imported = filter["importedFrom"].string ?? filter["imported"].string {
            add("imported", String(localized: "Imported \(DateTimeline.title(String(imported.prefix(10))))"), ["imported": .null, "importedFrom": .null])
        }
        return chips
    }
}
