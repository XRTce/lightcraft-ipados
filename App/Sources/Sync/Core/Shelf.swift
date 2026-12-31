import Foundation

/// One thing of the shelf, as the devices share it: a preset, an album, one photo in an album, or the HDR bracket of one photo.
/// Each stands for itself, so changes made on two devices at a time meet only if they are about the same thing.
nonisolated struct ShelfItem: Codable, Equatable, Sendable {
    /// Counts all changes a device knew of: a later change has a higher number.
    var number: Int
    /// The device that made it.
    var by: String
    /// `null`: deleted.
    var value: JSON

    /// The same answer on every device. Of two made at the same time, one that keeps something wins over a deletion.
    func wins(over other: ShelfItem?) -> Bool {
        guard let other else { return true }
        if number != other.number { return number > other.number }
        if (value == .null) != (other.value == .null) { return other.value == .null }
        return by > other.by
    }
}

/// What a person made that belongs to no single photo, kept the same on all devices. Only thinking, no network: ``EditSync`` asks
/// and tells. Keys: `p/<id>` a preset, `a/<id>` an album or folder, `m/<album>/<photo>` a photo in it, `b/<photo>` its bracket.
nonisolated struct Shelf {
    var items: [String: ShelfItem]
    /// The library's own ids, by key. Albums have numbers there.
    var ids: [String: String]
    /// What the library showed when it was last the same as `items`.
    var here: [String: JSON]
    let me: String
    let name: String
    /// How the photos of the library are called on all devices.
    let photos: [UInt64: String]

    /// Which of the lists a key is in; each is sent as a whole.
    static let kinds = ["presets", "albums", "brackets"]
    static func kind(_ key: String) -> String { key.hasPrefix("p/") ? kinds[0] : key.hasPrefix("b/") ? kinds[2] : kinds[1] }

    /// What this device says of a kind: only the items it changed last. All devices' together are the shelf.
    func own(_ kind: String) -> JSON {
        .object(items.filter { $1.by == me && Self.kind($0) == kind }.mapValues { [JSON($0.number), $0.value] })
    }

    mutating func hear(_ list: JSON, from device: String) {
        guard case .object(let all) = list else { return }
        for (key, entry) in all where entry.array.count == 2 {
            let item = ShelfItem(number: Int(entry.array[0].double ?? 0), by: device, value: entry.array[1])
            if item.wins(over: items[key]) { items[key] = item }
        }
    }

    // MARK: What the library has

    private struct Seen {
        var values: [String: JSON] = [:]
        /// Albums that can't be told of, such as one of photos found by likeness.
        var skipped: Set<String> = []
    }

    /// The library's shelf in the words all devices share. Things it did not know yet get a key; one that another device told of
    /// already, by the same name, is the same one.
    private mutating func look(at library: JSON) -> Seen {
        var seen = Seen()
        let known = Dictionary(ids.map { ("\($0.key.prefix(2))\($0.value)", $0.key) }) { $1 }
        var free = Dictionary(grouping: items.filter { $0.value.value != .null && ids[$0.key] == nil }.keys.filter { !$0.hasPrefix("m/") && !$0.hasPrefix("b/") }) { Self.sign(items[$0]!.value, isPreset: $0.hasPrefix("p/")) }
        func key(_ kind: String, _ id: String, _ value: JSON) -> String {
            if let known = known["\(kind)\(id)"] { return known }
            let sign = Self.sign(value, isPreset: kind == "p/")
            if let there = free[sign]?.min() {
                free[sign]?.removeAll { $0 == there }
                // (it only looks different, by its star or its place: as it is elsewhere, then)
                here[there] = Self.full(value, items[there]?.value)
                ids[there] = id
                return there
            }
            // (two devices that begin at the same moment call the same thing the same)
            let made = "\(kind)\(sign.sha1.prefix(8).map { String(format: "%02x", $0) }.joined())"
            let key = items[made] == nil && ids[made] == nil ? made : "\(kind)\(UUID().uuidString.prefix(16).lowercased())"
            ids[key] = id
            return key
        }

        for preset in library["presets"].array {
            guard let id = preset["id"].string else { continue }
            let value = ["name": preset["name"], "group": preset["group"], "settings": preset["settings"], "favorite": .bool(preset["favorite"].bool == true)] as JSON
            seen.values[key("p/", id, value)] = value
        }

        // (folders before what is in them, and smart albums last, as they can ask for another one)
        var left = library["albums"].array.filter { $0["id"].double != nil }, keys: [Double: String] = [:]
        left.sort { ($0["rules"] == .null ? 0 : 1) < ($1["rules"] == .null ? 0 : 1) }
        var goesOn = true
        while goesOn {
            goesOn = false
            for album in left {
                let id = album["id"].double!
                if let parent = album["parent"].double, keys[parent] == nil { continue }
                goesOn = true
                left.removeAll { $0["id"].double == id }
                var value: [String: JSON] = ["name": album["name"], "folder": .bool(album["folder"].bool == true)]
                value["parent"] = .string(album["parent"].double.flatMap { keys[$0] } ?? "")
                if album["rules"] != .null {
                    guard album["rules"]["only"].array.isEmpty, let rules = Self.rules(album["rules"], { $0.double.flatMap { keys[$0] }.map { .string($0) } }) else {
                        if let known = known["a/\(Int(id))"] { seen.skipped.insert(known); keys[id] = known }
                        continue
                    }
                    value["rules"] = rules
                }
                if case .object(let all) = album {
                    if let place = all["place"] { value["place"] = place }
                    if let order = all["order"] { value["order"] = order.array.isEmpty ? .null : .array(order.array.compactMap { name(of: $0).map { .string($0) } }) }
                }
                let key = key("a/", "\(Int(id))", .object(value))
                keys[id] = key
                seen.values[key] = .object(value)
                for photo in album["photos"].array { if let photo = name(of: photo) { seen.values["m/\(key.dropFirst(2))/\(photo)"] = true } }
            }
        }
        for album in left { if let known = known["a/\(Int(album["id"].double!))"] { seen.skipped.insert(known) } }

        for set in library["brackets"]["sets"].array {
            let names = set.array.compactMap(name(of:))
            if names.count >= 2, let first = names.min() { for name in names { seen.values["b/\(name)"] = .string(first) } }
        }
        for photo in library["brackets"]["out"].array { if let name = name(of: photo) { seen.values["b/\(name)"] = "" } }
        return seen
    }

    private func name(of photo: JSON) -> String? { photo.double.flatMap { photos[UInt64($0)] } }

    /// By what two devices know the same thing before they knew of each other.
    private static func sign(_ value: JSON, isPreset: Bool) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let parts: [JSON] = isPreset ? [value["name"], value["group"], value["settings"]] : [value["name"], value["parent"], value["folder"], .bool(value["rules"] != .null)]
        return (try? encoder.encode(parts)) ?? Data()
    }

    /// `value` with what the library can't tell of taken from `other`.
    private static func full(_ value: JSON, _ other: JSON?) -> JSON {
        guard case .object(let own) = value else { return value }
        var all: [String: JSON] = [:]
        if case .object(let there)? = other { all = there }
        all.merge(own) { $1 }
        return .object(all.filter { $0.value != .null })
    }

    /// `rules` with the albums they ask for called otherwise. `nil`: one of them is not known.
    private static func rules(_ rules: JSON, _ album: (JSON) -> JSON?) -> JSON? {
        guard case .object(var all) = rules else { return rules }
        if let one = all["album"], one != .null { guard let other = album(one) else { return nil }; all["album"] = other }
        func set(_ rules: JSON) -> JSON? {
            guard case .object(var all) = rules else { return rules }
            var made: [JSON] = []
            for rule in all["rules"]?.array ?? [] {
                guard case .object(var one) = rule else { continue }
                if let group = one["group"] { guard let inner = set(group) else { return nil }; one["group"] = inner }
                if one["field"] == "album", let value = one["value"] { guard let other = album(value) else { return nil }; one["value"] = other }
                made.append(.object(one))
            }
            all["rules"] = .array(made)
            return .object(all)
        }
        if let own = all["ruleSet"], own != .null { guard let own = set(own) else { return nil }; all["ruleSet"] = own }
        return .object(all)
    }

    // MARK: What the person changed

    /// Take in what was changed in the library since the last time.
    mutating func note(_ library: JSON) {
        let seen = look(at: library)
        var top = items.values.map(\.number).max() ?? 0
        func new(_ value: JSON) -> ShelfItem { top += 1; return ShelfItem(number: top, by: me, value: value) }
        for (key, value) in seen.values.sorted(by: { $0.key < $1.key }) {
            let base = here[key], there = items[key]
            if let base, Self.full(value, base) == base { continue }
            if let there, there.value != .null, Self.full(value, there.value) == there.value { here[key] = there.value; continue }
            if key.hasPrefix("p/"), let base, let there, there.value != .null, there.value != base, case .object(var own) = Self.full(value, base) {
                // Changed on two devices: theirs stays, and this one goes on beside it.
                own["name"] = .string("\(own["name"]?.string ?? "") (\(name))")
                items["p/\(UUID().uuidString.prefix(16).lowercased())"] = new(.object(own))
                here[key] = Self.full(value, base)
                continue
            }
            let now = Self.full(value, there.flatMap { $0.value == .null ? nil : $0.value } ?? base)
            items[key] = new(now)
            here[key] = now
        }
        let present = Set(photos.values)
        for (key, base) in here where seen.values[key] == nil && !seen.skipped.contains(key) {
            here[key] = nil
            if key.hasPrefix("m/") || key.hasPrefix("b/") {
                // (a photo that is not here, or whose album is gone, was not taken out of it)
                let photo = key.split(separator: "/").last.map(String.init) ?? ""
                if !present.contains(photo) { continue }
                if key.hasPrefix("m/"), seen.values["a/\(key.split(separator: "/")[1])"] == nil { continue }
                if key.hasPrefix("b/"), library["brackets"] == .null { here[key] = base; continue }
            } else { ids[key] = nil }
            // (what another device changed meanwhile comes back)
            if items[key]?.value == base { items[key] = new(.null) }
        }
    }

    // MARK: What to change in the library

    /// Changes for the library, with the keys of what they are about. More may follow once these are done: what lies in a new folder.
    func changes(_ library: JSON) -> [(key: String, change: JSON)] {
        var steps: [(String, JSON)] = []
        let due = items.filter { key, item in item.value == .null ? here[key] != nil : here[key] != item.value }
        func id(_ key: String) -> JSON { ids[key].flatMap(Double.init).map { .number($0) } ?? .null }

        for (key, item) in due.sorted(by: { $0.key < $1.key }) where key.hasPrefix("p/") {
            if item.value == .null {
                if let id = ids[key] { steps.append((key, ["op": "noPreset", "id": .string(id)])) }
            } else if case .object(var preset) = item.value {
                preset["op"] = "preset"
                preset["id"] = JSON(ids[key])
                steps.append((key, .object(preset)))
            }
        }

        let photo = Dictionary(photos.map { ($1, $0) }) { min($0, $1) }
        var members: [String: (add: [UInt64], remove: [UInt64])] = [:]
        for (key, item) in due where key.hasPrefix("m/") {
            let parts = key.split(separator: "/", maxSplits: 2).map(String.init)
            guard parts.count == 3, let photo = photo[parts[2]], ids["a/\(parts[1])"] != nil, items["a/\(parts[1])"]?.value != .null else { continue }
            if item.value == .null { members["a/\(parts[1])", default: ([], [])].remove.append(photo) } else { members["a/\(parts[1])", default: ([], [])].add.append(photo) }
        }
        func depth(_ key: String) -> Int {
            var (at, count) = (key, 0)
            while count < 50, let parent = items[at]?.value["parent"].string, !parent.isEmpty { (at, count) = (parent, count + 1) }
            return count
        }
        for (key, item) in due.filter({ $0.key.hasPrefix("a/") }).sorted(by: { (depth($0.key), $0.key) < (depth($1.key), $1.key) }) where item.value != .null {
            guard case .object(let value) = item.value else { continue }
            var parent = value["parent"]?.string ?? ""
            if items[parent]?.value ?? .null == .null { parent = "" }
            // (the folder is made first)
            if !parent.isEmpty, ids[parent] == nil { continue }
            var album: [String: JSON] = [
                "op": "album", "id": id(key), "name": value["name"] ?? "", "folder": value["folder"] ?? false, "parent": parent.isEmpty ? .null : id(parent), "place": value["place"] ?? .null,
            ]
            if let rules = value["rules"] {
                guard let own = Self.rules(rules, { $0.string.flatMap { ids[$0] != nil ? id($0) : nil } }) else { continue }
                album["rules"] = own
            }
            steps.append((key, .object(album)))
            if ids[key] != nil, value["order"] ?? .null != here[key]?["order"] ?? .null { members[key] = members[key] ?? ([], []) }
        }
        for (key, change) in members.sorted(by: { $0.key < $1.key }) {
            let order = items[key]?.value["order"].array.compactMap { $0.string.flatMap { photo[$0] } } ?? []
            steps.append((key, ["op": "members", "id": id(key), "add": JSON(change.add.sorted()), "remove": JSON(change.remove.sorted()), "order": JSON(order)]))
        }
        for (key, item) in due.filter({ $0.key.hasPrefix("a/") }).sorted(by: { (depth($0.key), $0.key) > (depth($1.key), $1.key) }) where item.value == .null && ids[key] != nil {
            steps.append((key, ["op": "noAlbum", "id": id(key)]))
        }

        if library["brackets"] != .null, due.contains(where: { $0.key.hasPrefix("b/") && photo[String($0.key.dropFirst(2))] != nil }) {
            var sets: [String: [UInt64]] = [:], out: [UInt64] = []
            for (key, item) in items where key.hasPrefix("b/") {
                guard let photo = photo[String(key.dropFirst(2))], let set = item.value.string else { continue }
                if set.isEmpty { out.append(photo) } else { sets[set, default: []].append(photo) }
            }
            // (photos that are not in Immich stay with the ones they were with)
            for (at, set) in library["brackets"]["sets"].array.enumerated() {
                let all = set.array.compactMap(\.double).map(UInt64.init), own = all.filter { photos[$0] == nil }
                if own.isEmpty { continue }
                let with = all.lazy.compactMap { photos[$0] }.compactMap { items["b/\($0)"]?.value.string }.first { !$0.isEmpty }
                sets[with ?? "\(at)", default: []] += own
            }
            out += library["brackets"]["out"].array.compactMap(\.double).map(UInt64.init).filter { photos[$0] == nil }
            let whole = sets.values.map { $0.sorted() }.filter { $0.count >= 2 }.sorted { $0[0] < $1[0] }
            steps.append(("b/", ["op": "brackets", "edits": ["sets": .array(whole.map { JSON($0) }), "out": JSON(out.sorted())]]))
        }
        return steps
    }

    /// The library made `changes`, and is as `library` says now. `made`: the id of each, `null` if it could not.
    mutating func done(_ changes: [(key: String, change: JSON)], made: [JSON], library: JSON) {
        // (only these: what the person did in the meantime is noted the next time)
        let due = items.filter { here[$0.key] != $0.value.value && ($0.value.value != .null || here[$0.key] != nil) }
        for ((key, change), made) in zip(changes, made) {
            switch change["op"].string {
            case "preset", "album": if let id = made.string ?? made.double.map({ "\(Int($0))" }) { ids[key] = id }
            case "noPreset", "noAlbum": if made != .null || ids[key] == nil { (ids[key], here[key]) = (nil, nil) }
            default: break
            }
        }
        let seen = look(at: library)
        for (key, item) in due {
            if let value = seen.values[key] {
                // (what was to go and is still here is tried again the next time)
                if item.value != .null { here[key] = Self.full(value, item.value) }
            } else if key.hasPrefix("m/") || key.hasPrefix("b/") { here[key] = nil }
        }
    }
}
