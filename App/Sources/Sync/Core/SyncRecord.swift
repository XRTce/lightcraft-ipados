import Foundation

/// What travels apart from each other, so that stars given on one device and an edit made on another do not meet.
nonisolated enum SyncPart: String, CaseIterable, Codable, Sendable { case develop, info }

/// One state of a photo's edits or texts as it lies in Immich, with where it came from.
nonisolated struct SyncRecord: Equatable, Sendable {
    /// `device:number`, never used twice.
    var id: String
    /// The states it was made from, the last one first.
    var from: [String]
    /// The device's name, for the person.
    var device: String
    var time: Date
    /// Of the LightCraft that wrote it.
    var engine: String
    /// The engine's text. Empty: the copy was deleted.
    var payload: String
    /// The settings that are not as they were at the start, so that an older LightCraft can tell whether it lacks one that matters.
    var uses: [String]?

    static let prefix = "io.github.xrtce.lightcraft."
    static let ancestors = 20
    /// Immich takes values up to somewhere between 5 and 12 MB.
    static let largest = 3_000_000

    var number: Int { id.split(separator: ":").last.flatMap { Int($0) } ?? 0 }
    var writer: String { id.split(separator: ":").first.map(String.init) ?? "" }

    static func key(_ part: SyncPart, copy: String? = nil) -> String { prefix + (copy.map { "copy.\($0)." } ?? "") + part.rawValue }

    /// The copies of a photo that `metadata` tells of.
    static func copies(in metadata: [String: JSON]) -> Set<String> {
        Set(metadata.keys.compactMap { key in
            guard key.hasPrefix(prefix + "copy.") else { return nil }
            return key.dropFirst((prefix + "copy.").count).split(separator: ".").first.map(String.init)
        })
    }

    /// What to store, in this order: the last item makes the others count. Pieces lie under names that the state before did not
    /// use, so that a connection lost in between leaves that one whole.
    func items(_ key: String, largest: Int = Self.largest) throws -> [(key: String, value: JSON)] {
        let packed = Array(try (Data(payload.utf8) as NSData).compressed(using: .zlib).base64EncodedString().utf8)
        var main: [String: JSON] = [
            "v": 1, "id": .string(id), "from": JSON(from.prefix(Self.ancestors)), "device": .string(device), "time": .string(time.formatted(Self.iso)),
            "engine": .string(engine),
        ]
        if let uses { main["uses"] = JSON(uses) }
        guard packed.count > largest else {
            main["z"] = .string(String(decoding: packed, as: UTF8.self))
            return [(key, .object(main))]
        }
        let pieces = stride(from: 0, to: packed.count, by: largest).map { String(decoding: packed[$0..<min($0 + largest, packed.count)], as: UTF8.self) }
        main["parts"] = JSON(pieces.count)
        return pieces.enumerated().map { ("\(key).part.\(number % 2).\($0)", ["id": .string(id), "z": .string($1)]) } + [(key, .object(main))]
    }

    private static let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    /// `nil`: there is none, or its pieces are only on their way.
    init?(_ key: String, in metadata: [String: JSON]) {
        guard let main = metadata[key], let id = main["id"].string else { return nil }
        self.init(
            id: id, from: main["from"].array.compactMap(\.string), device: main["device"].string ?? "",
            time: main["time"].string.flatMap { try? Date($0, strategy: Self.iso) } ?? .distantPast, engine: main["engine"].string ?? "", payload: "")
        if case .array(let all) = main["uses"] { uses = all.compactMap(\.string) }
        var packed = main["z"].string ?? ""
        if let parts = main["parts"].double {
            for i in 0..<Int(max(0, min(parts, 1000))) {
                guard let piece = metadata["\(key).part.\(number % 2).\(i)"], piece["id"].string == id, let z = piece["z"].string else { return nil }
                packed += z
            }
        }
        guard let data = Data(base64Encoded: packed) else { return nil }
        if data.isEmpty { return }
        guard let text = try? (data as NSData).decompressed(using: .zlib) else { return nil }
        payload = String(decoding: text as Data, as: UTF8.self)
    }

    init(id: String, from: [String], device: String, time: Date, engine: String, payload: String, uses: [String]? = nil) {
        (self.id, self.from, self.device, self.time, self.engine, self.payload, self.uses) = (id, from, device, time, engine, payload, uses)
    }
}

/// What this device knows of one photo's state in Immich.
nonisolated struct SyncMark: Codable, Equatable, Sendable {
    /// The state the library had when it was last the same as Immich.
    var seen: String?
    var from: [String] = []
    /// The library's own number for that state. Another one now: something is to be sent.
    var stamp: UInt64 = 0
    /// A newer LightCraft wrote the state in Immich: it is shown here, but not written over.
    var needs: String?
}

/// What to do with a state found in Immich.
nonisolated enum SyncDecision: Equatable, Sendable {
    case nothing
    /// The library had nothing newer.
    case take
    /// Both were changed, not knowing of each other.
    case both

    /// `now`: the library's number for its state; 0: nothing was ever done to the photo. `me`: this device.
    static func on(_ record: SyncRecord, mark: SyncMark?, now: UInt64, me: String) -> SyncDecision {
        guard let mark, let seen = mark.seen else { return now == 0 ? .take : .both }
        if record.id == seen { return .nothing }
        if now != mark.stamp { return .both }
        // (what another device wrote over is that device's to sort out)
        let isMine = seen.hasPrefix(me + ":")
        return isMine && !record.from.contains(seen) ? .both : .take
    }
}

/// `1.2.10` is newer than `1.2.9`.
nonisolated func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }

nonisolated enum SyncMerge {
    private static func read(_ text: String) -> [String: JSON] {
        guard let json = try? JSONDecoder().decode(JSON.self, from: Data(text.utf8)), case .object(let object) = json else { return [:] }
        return object
    }
    private static func write(_ object: [String: JSON]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(JSON.object(object)), as: UTF8.self)
    }

    static func same(_ a: String, _ b: String) -> Bool { a == b || read(a) == read(b) }

    /// Where the settings of a develop payload, its versions' too, are not `defaults`: `light.exposure`.
    static func uses(_ payload: String, defaults: String) -> [String] {
        let start = JSON.object(read(defaults))
        var found: Set<String> = []
        func look(_ value: JSON, _ start: JSON, _ path: String) {
            guard case .object(let all) = value, case .object(let from) = start else {
                if value != start { found.insert(path) }
                return
            }
            for (key, value) in all { look(value, from[key] ?? .null, path.isEmpty ? key : "\(path).\(key)") }
        }
        let all = read(payload)
        for settings in [all["settings"] ?? .null] + (all["versions"]?.array ?? []).map({ $0["settings"] }) { look(settings, start, "") }
        return found.sorted()
    }

    /// Whether `now` lacks something of `given` that `uses` names.
    static func lost(_ now: String, _ given: String, uses: [String]) -> Bool {
        let (now, given) = (JSON.object(read(now)), JSON.object(read(given)))
        guard now["versions"].array.count >= given["versions"].array.count else { return true }
        func differ(_ a: JSON, _ b: JSON) -> Bool {
            uses.contains { path in
                let keys = path.split(separator: ".").map(String.init)
                return keys.reduce(a) { $0[$1] } != keys.reduce(b) { $0[$1] }
            }
        }
        return differ(now["settings"], given["settings"]) || given["versions"].array.contains { version in
            !now["versions"].array.contains { $0["name"] == version["name"] && !differ($0["settings"], version["settings"]) }
        }
    }

    /// The settings of `shown`; those of `kept` become a version called `name`. No version of either is lost.
    static func develop(shown: String, kept: String, name: String, time: Date) throws -> String {
        var (new, old) = (read(shown), read(kept))
        guard !new.isEmpty else { return shown }
        var versions = new["versions"]?.array ?? []
        for version in old["versions"]?.array ?? [] where !versions.contains(version) { versions.append(version) }
        if let settings = old["settings"], settings != new["settings"], !versions.contains(where: { $0["settings"] == settings }) {
            versions.append(["name": .string(name), "created": .string(time.formatted(.iso8601)), "settings": settings])
        }
        new["versions"] = .array(versions)
        old = [:]
        return try write(new)
    }

    /// What `shown` says counts; what it says nothing about comes from `kept`. Keywords of both.
    static func info(shown: String, kept: String) throws -> String {
        var new = read(shown)
        let old = read(kept)
        guard !new.isEmpty else { return shown }
        if new["rating"]?.double ?? 0 == 0 { new["rating"] = old["rating"] }
        if [nil, "none"].contains(new["flag"]?.string) { new["flag"] = old["flag"] }
        if new["label"]?.string == nil { new["label"] = old["label"] }
        guard case .object(var texts)? = new["texts"], case .object(let others)? = old["texts"] else { return try write(new) }
        let keywords = (texts["keywords"]?.array ?? []) + (others["keywords"]?.array ?? [])
        texts.merge(others) { mine, _ in mine }
        if !keywords.isEmpty { texts["keywords"] = .array(keywords.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }) }
        new["texts"] = .object(texts)
        return try write(new)
    }
}
