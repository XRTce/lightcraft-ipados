import Foundation

/// The library that is open in LightCraft on this Mac, for the sync.
nonisolated struct AppLibrary: SyncLibrary {
    let app: AppDriver
    let store: SyncStore
    var engineVersion: String { app.version }

    struct Photo: Sendable { let entry: SyncEntry; let path: String }

    func all() async throws -> [Photo] {
        var found: [Photo] = []
        while true {
            let answer = try await app.tool("query_photos", ["filter": [:], "limit": 5000, "offset": JSON(found.count)])
            let some = answer["photos"].array.compactMap { p -> Photo? in
                guard let id = p["id"].double.map(UInt64.init), let path = p["path"].string else { return nil }
                return Photo(entry: SyncEntry(id: id, copyOf: p["copyOf"].double.map(UInt64.init), copyName: p["copyName"].string), path: path)
            }
            found += some
            if some.isEmpty || found.count >= Int(answer["total"].double ?? 0) { return found }
        }
    }

    func photos() async throws -> [SyncEntry] { try await all().map(\.entry) }

    /// The app answers between two of its frames, so not too many at once.
    func inspect(_ photos: [UInt64]) async throws -> [UInt64: JSON] {
        var found: [UInt64: JSON] = [:]
        for start in stride(from: 0, to: photos.count, by: 20) {
            if start > 0 { try await Task.sleep(for: .milliseconds(30)) }
            let some = Array(photos[start..<min(start + 20, photos.count)])
            let answers = try await app.batch(some.map { ("photo.inspect", ["id": JSON(Int($0))]) })
            for (id, answer) in zip(some, answers) { if let answer, answer["deleted"].bool != true { found[id] = answer } }
        }
        return found
    }

    func stamps(_ photos: [UInt64]) async throws -> [UInt64: [SyncPart: UInt64]] {
        try await inspect(photos).mapValues { photo in
            let isEdited = photo["edited"].string != nil || !Self.versions(photo).isEmpty
            let info = Self.info(photo), isGiven = info["rating"].double ?? 0 > 0 || info["flag"].string != "none" || info["label"].string != nil || photo["copy_of"].double != nil
            let texts = if case .object(let texts) = info["texts"] { !texts.isEmpty } else { false }
            return [.develop: isEdited ? Self.stamp(["settings": photo["develop"], "versions": photo["versions"]]) : 0, .info: isGiven || texts ? Self.stamp(info) : 0]
        }
    }

    static func stamp(_ value: JSON) -> UInt64 {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let sum = ((try? encoder.encode(value)) ?? Data()).sha1
        return max(1, sum.prefix(8).reduce(0) { $0 << 8 | UInt64($1) })
    }

    private static func versions(_ photo: JSON) -> [JSON] { photo["versions"].array.filter { $0["auto"].bool != true } }

    private static let texts = [
        "title", "caption", "alt_text", "extended_description", "copyright", "copyright_status", "usage_terms", "copyright_url", "creator", "location", "city", "state",
        "country", "country_code", "gps", "keywords",
    ]

    private static func info(_ photo: JSON) -> JSON {
        var given: [String: JSON] = [:]
        for key in texts {
            let value = photo["meta"][key]
            switch value {
            case .null, .string(""), .array([]): break
            default: given[key] = value
            }
        }
        return ["rating": photo["rating"], "flag": photo["flag"], "label": photo["label"], "texts": .object(given)]
    }

    func payload(_ photo: UInt64, _ part: SyncPart) async throws -> String? {
        guard let now = try await inspect([photo])[photo] else { return nil }
        let value: JSON
        switch part {
        case .develop:
            let made: [String: String] = store.get("made", "\(photo)") ?? [:]
            value = ["settings": now["develop"], "versions": .array(Self.versions(now).map { version in
                // (the app dates a version when it is made here)
                let name = version["name"].string ?? ""
                return ["name": .string(name), "created": made[name].map { .string($0) } ?? version["created"], "settings": version["settings"]]
            })]
        case .info:
            // (what the app can't be told goes back as it came)
            var info = Self.info(now)
            if let kept: JSON = store.get("kept", "\(photo)"), case .object(let extra) = kept, case .object(var texts) = info["texts"], case .object(var all) = info {
                texts.merge(extra) { own, _ in own }
                all["texts"] = .object(texts)
                info = .object(all)
            }
            value = info
        }
        return String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    /// The app has no command for it, so another photo of the kind that nobody edited has to do.
    func defaults(for photo: UInt64) async throws -> String? {
        let all = try await app.tool("query_photos", ["filter": [:], "limit": 5000, "offset": 0])["photos"].array
        let kind = all.first { $0["id"].double == Double(photo) }?["kind"]
        guard let plain = all.first(where: { $0["kind"] == kind && $0["edited"].bool == false && $0["id"].double != Double(photo) })?["id"].double else { return nil }
        return try await inspect([UInt64(plain)])[UInt64(plain)]?["develop"].text
    }

    func edited(_ photo: UInt64) async throws -> Date? {
        guard let text = try await inspect([photo])[photo]?["edited"].string else { return nil }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return format.date(from: String(text.prefix(19)))
    }

    /// Run `steps` on `photo` and bring the person's selection back.
    private func with(_ photo: UInt64, _ steps: [(String, JSON)]) async throws -> [JSON?] {
        let selection = try await app.run("library.state")["selection"]
        var all = [("library.select", ["ids": [JSON(Int(photo))]] as JSON)] + steps
        if !selection["ids"].array.isEmpty { all.append(("library.select", ["ids": selection["ids"], "active": selection["active"]])) }
        let answers = try await app.batch(all)
        if answers.count < all.count || answers.first == .some(nil) { throw AppDriver.Failure.refused(String(localized: "LightCraft did not take the edit.")) }
        return Array(answers.dropFirst().prefix(steps.count))
    }

    func take(_ payload: String, _ part: SyncPart, for photo: UInt64, label: String) async throws -> Bool {
        let given = try JSONDecoder().decode(JSON.self, from: Data(payload.utf8)), id = JSON(Int(photo))
        guard let now = try await inspect([photo])[photo] else { return true }
        switch part {
        case .develop:
            var made: [String: String] = store.get("made", "\(photo)") ?? [:]
            let there = now["versions"].array, wanted = given["versions"].array
            var steps: [(String, JSON)] = []
            // (from the last one, as each deletion moves the others up)
            for (index, version) in there.enumerated().reversed() {
                guard let name = version["name"].string, made[name] != nil, !wanted.contains(where: { $0["name"].string == name }) else { continue }
                steps.append(("version.delete", ["index": JSON(index)]))
                made[name] = nil
            }
            // A version can only be made of what the photo is at that moment.
            for version in wanted {
                guard let name = version["name"].string, !there.contains(where: { $0["name"].string == name }) else { continue }
                steps.append(("develop.merge", ["settings": version["settings"], "label": .string(label)]))
                steps.append(("version.create", ["name": .string(name)]))
                made[name] = version["created"].string ?? ""
            }
            if !steps.isEmpty || !SyncMerge.same(now["develop"].text, given["settings"].text) { steps.append(("develop.merge", ["settings": given["settings"], "label": .string(label)])) }
            if steps.isEmpty { return true }
            try store.set("made", "\(photo)", made)
            if try await with(photo, steps).contains(where: { $0 == nil }) { throw AppDriver.Failure.refused(String(localized: "LightCraft did not take the edit.")) }
        case .info:
            let own = Self.info(now)
            var steps: [(String, JSON)] = []
            if given["rating"] != own["rating"] { steps.append(("photo.rate", ["ids": [id], "rating": given["rating"].double.map { JSON(Int($0)) } ?? 0])) }
            if given["flag"] != own["flag"], let flag = given["flag"].string { steps.append(("photo.flag", ["ids": [id], "flag": .string(flag)])) }
            if given["label"] != own["label"] { steps.append(("photo.label", ["ids": [id], "label": .string(given["label"].string ?? "none")])) }
            var texts: [String: JSON] = [:], kept: [String: JSON] = [:]
            for key in Self.texts {
                let (new, old) = (given["texts"][key], own["texts"][key])
                if key == "country_code" { if new != .null { kept[key] = new }; continue }
                if new == old { continue }
                let words = key.split(separator: "_"), name = String(words[0]) + words.dropFirst().map(\.capitalized).joined()
                texts[name] = switch key {
                case "gps": new
                case "keywords": .array(new.array)
                case "copyright_status": new == .null ? "unknown" : new
                default: new == .null ? "" : new
                }
            }
            try store.set("kept", "\(photo)", JSON.object(kept))
            if !texts.isEmpty { steps.append(("photo.setMeta", .object(texts.merging(["ids": [id]]) { $1 }))) }
            if try await app.batch(steps).contains(where: { $0 == nil }) { throw AppDriver.Failure.refused(String(localized: "LightCraft did not take the edit.")) }
        }
        return true
    }

    func makeCopy(of photo: UInt64, name: String) async throws -> UInt64 {
        let made = try await with(photo, [("photo.virtualCopy", ["ids": [JSON(Int(photo))], "name": .string(name)])])
        guard let id = made.first??["ids"].array.first?.double else { throw AppDriver.Failure.refused(String(localized: "LightCraft did not take the edit.")) }
        return UInt64(id)
    }

    func deleteCopy(_ photo: UInt64) async throws { try await app.run("photo.delete", ["ids": [JSON(Int(photo))]]) }

    // MARK: Presets and albums

    /// Changes when one of them may have: the library's own count of its changes, and the list of presets.
    func shelfStamp() async throws -> UInt64 {
        Self.stamp([try await app.run("library.info")["seq"], try await app.run("presets.list")])
    }

    /// HDR brackets a person changed are the iPad app's own; LightCraft has no list of them.
    func shelf() async throws -> JSON {
        var presets: [JSON] = []
        let own = try await app.run("presets.list").array.filter { $0["builtin"].bool != true }
        if !own.isEmpty {
            // (the list has no settings, a file has)
            let file = URL.temporaryDirectory.appending(path: "Link \(UUID().uuidString).lcpreset")
            defer { try? FileManager.default.removeItem(at: file) }
            try await app.run("preset.export", ["path": .string(file.path(percentEncoded: false))])
            let settings = Dictionary(try JSONDecoder().decode(JSON.self, from: Data(contentsOf: file))["presets"].array.map { ($0["id"].string ?? "", $0["settings"]) }) { $1 }
            presets = own.compactMap { preset in
                guard let id = preset["id"].string, let settings = settings[id] else { return nil }
                return ["id": .string(id), "name": preset["name"], "group": preset["group"], "favorite": preset["favorite"], "settings": settings]
            }
        }
        var albums: [JSON] = []
        func add(_ list: JSON, in parent: JSON) async throws {
            for album in list.array {
                var one: [String: JSON] = ["id": album["id"], "name": album["name"], "folder": album["folder"], "parent": parent, "rules": album["rules"]]
                if album["folder"].bool != true, album["rules"] == .null { one["photos"] = JSON(try await photos(in: album["id"])) }
                albums.append(.object(one))
                try await add(album["children"], in: album["id"])
            }
        }
        // (the Quick Collection is for the moment, and stays where it is; the list tells it by its name only)
        try await add(.array(try await app.run("albums.list").array.filter { $0["name"].string != "Quick Collection" || $0["folder"].bool == true || $0["rules"] != .null }), in: .null)
        return ["presets": .array(presets), "albums": .array(albums), "brackets": .null]
    }

    private func photos(in album: JSON) async throws -> [UInt64] {
        var found: [UInt64] = []
        while true {
            let answer = try await app.tool("query_photos", ["filter": ["album": album], "limit": 5000, "offset": JSON(found.count)])
            let some = answer["photos"].array.compactMap { $0["id"].double.map(UInt64.init) }
            found += some
            if some.isEmpty || found.count >= Int(answer["total"].double ?? 0) { return found }
        }
    }

    func take(_ changes: [JSON], label: String) async throws -> (made: [JSON], shelf: JSON) {
        var made: [JSON] = []
        for change in changes { made.append(try await take(change)) }
        return (made, try await shelf())
    }

    /// The id of what was made or changed, `null` if LightCraft would not.
    private func take(_ change: JSON) async throws -> JSON {
        let id = change["id"]
        func run(_ command: String, _ parameters: JSON) async throws -> JSON? {
            do { return try await app.run(command, parameters) } catch AppDriver.Failure.refused { return nil }
        }
        switch change["op"].string {
        case "preset":
            let there = id == .null ? nil : try await app.run("presets.list").array.first { $0["id"] == id }
            let file = URL.temporaryDirectory.appending(path: "Link \(UUID().uuidString).lcpreset")
            defer { try? FileManager.default.removeItem(at: file) }
            let preset: JSON = ["id": there == nil ? "" : id, "name": change["name"], "group": change["group"], "settings": change["settings"]]
            try JSONEncoder().encode([preset]).write(to: file)
            // (LightCraft changes a preset only to what a photo is edited to; so the new one takes the place of the old one)
            if there != nil { guard try await run("preset.delete", ["id": id]) != nil else { return .null } }
            let done = try await app.run("preset.import", ["paths": [.string(file.path(percentEncoded: false))]])
            var new = done["imported"].array.first?["id"] ?? .null
            if new == .null { new = try await app.run("presets.list").array.first { $0["name"] == change["name"] && $0["group"] == change["group"] && $0["builtin"].bool != true }?["id"] ?? .null }
            if new != .null { _ = try await run("preset.favorite", ["id": new, "favorite": .bool(change["favorite"].bool == true)]) }
            return new
        case "noPreset": return try await run("preset.delete", ["id": id]) == nil ? .null : id
        case "album":
            let all = AppLibrary.flat(try await app.run("albums.list"))
            guard let old = all.first(where: { $0.album["id"] == id }) else {
                var new: [String: JSON] = ["name": change["name"]]
                if change["parent"] != .null { new["parent"] = change["parent"] }
                if change["rules"] != .null { new["rules"] = change["rules"] } else if change["folder"].bool == true { new["folder"] = true } else { new["ids"] = [] }
                return try await run(change["rules"] == .null ? "album.create" : "album.createSmart", .object(new))?["id"] ?? .null
            }
            if old.album["name"] != change["name"] { _ = try await run("album.rename", ["id": id, "name": change["name"]]) }
            if old.parent != change["parent"] { _ = try await run("album.move", ["id": id, "parent": change["parent"]]) }
            if change["rules"] != .null, !SyncMerge.same(old.album["rules"].text, change["rules"].text) { _ = try await run("album.setRules", ["id": id, "rules": change["rules"], "replace": true]) }
            return id
        case "noAlbum":
            guard let old = Self.flat(try await app.run("albums.list")).first(where: { $0.album["id"] == id }), old.album["children"].array.isEmpty else { return .null }
            return try await run("album.delete", ["id": id]) == nil ? .null : id
        case "members":
            var isDone = true
            if !change["add"].array.isEmpty, try await run("album.addPhotos", ["id": id, "ids": change["add"]]) == nil { isDone = false }
            if let first = change["remove"].array.first {
                // (LightCraft takes photos out of an album only while one is selected, whichever it is)
                let selection = try await app.run("library.state")["selection"], isBare = selection["ids"].array.isEmpty && selection["active"].double == nil
                if isBare { _ = try await run("library.select", ["ids": [first]]) }
                if try await run("album.removePhotos", ["id": id, "ids": change["remove"]]) == nil { isDone = false }
                if isBare { _ = try await run("library.select", ["ids": []]) }
            }
            return isDone ? id : .null
        default: return .null
        }
    }

    private static func flat(_ albums: JSON, in parent: JSON = .null) -> [(album: JSON, parent: JSON)] {
        albums.array.flatMap { [($0, parent)] + flat($0["children"], in: $0["id"]) }
    }
}

nonisolated extension JSON {
    var text: String { (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "null" }
}
