import CryptoKit
import Foundation
import Network

/// Stands for an Immich server in tests: photos, albums, stacks, links and stored values in memory. It can refuse, break off,
/// fill up and forget. Written from api.immich.app and the answers of a real server (docs/sync-draft.md, section 8).
nonisolated final class StandInImmich: @unchecked Sendable {
    struct Asset { var name: String; var data: Data; var sidecar: Data?; var isTrashed = false; var visibility = "timeline"; var rating: Double?; var metadata: [String: Any] = [:] }
    struct Album { var name: String; var assets: [String] }
    struct Stack { var primary: String; var assets: [String] }
    enum Failure { case status(Int, String), hangUp }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "stand-in immich")
    private let key: String
    private(set) var port: UInt16 = 0
    private var state = State()

    struct State {
        var assets: [String: Asset] = [:]
        var albums: [String: Album] = [:]
        var stacks: [String: Stack] = [:]
        var links: [String: [String: Any]] = [:]
        var rights = ["all"]
        var largest = Int.max
        /// The next requests whose `METHOD /path` begins so fail, one after another.
        var failures: [(request: String, how: Failure)] = []
        var requests: [String] = []

        func named(_ name: String) -> [(id: String, asset: Asset)] { assets.filter { $0.value.name == name && !$0.value.isTrashed }.map { ($0.key, $0.value) } }
        func album(_ name: String) -> Album? { albums.values.first { $0.name == name } }
    }

    /// `port` 0: any free one.
    init(key: String = "test-key", port wanted: UInt16 = 0) throws {
        self.key = key
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: wanted) ?? .any)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: queue)
            read(connection, Data())
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 10) == .success else { throw CocoaError(.featureUnsupported) }
        port = listener.port?.rawValue ?? 0
    }

    var address: String { "http://127.0.0.1:\(port)" }
    func stop() { listener.cancel() }
    func read<T>(_ work: (State) -> T) -> T { queue.sync { work(state) } }
    func change(_ work: (inout State) -> Void) { queue.sync { work(&state) } }
    func fail(_ request: String, _ how: Failure, times: Int = 1) { change { $0.failures += Array(repeating: (request, how), count: times) } }

    // MARK: HTTP

    private func read(_ connection: NWConnection, _ before: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [self] data, _, isOver, error in
            let got = before + (data ?? Data())
            guard let end = got.range(of: Data("\r\n\r\n".utf8)) else {
                if isOver || error != nil { connection.cancel() } else { read(connection, got) }
                return
            }
            let lines = String(decoding: got[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                let pair = line.split(separator: ":", maxSplits: 1)
                if pair.count == 2 { headers[pair[0].lowercased()] = pair[1].trimmingCharacters(in: .whitespaces) }
            }
            let first = lines[0].split(separator: " ").map(String.init)
            body(connection, Data(got[end.upperBound...]), Int(headers["content-length"] ?? "") ?? 0, Request(method: first[0], path: first[1], headers: headers, body: Data()))
        }
    }

    private struct Request { let method: String; let path: String; let headers: [String: String]; var body: Data }

    private func body(_ connection: NWConnection, _ got: Data, _ length: Int, _ request: Request) {
        if got.count >= length {
            var request = request
            request.body = got
            return reply(connection, request)
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4 << 20) { [self] data, _, isOver, error in
            if (isOver || error != nil) && (data ?? Data()).isEmpty { connection.cancel() } else { body(connection, got + (data ?? Data()), length, request) }
        }
    }

    private func reply(_ connection: NWConnection, _ request: Request) {
        let line = "\(request.method) \(request.path.replacing("/api", with: "", maxReplacements: 1))"
        state.requests.append(line)
        var (status, answer): (Int, Any)
        if let i = state.failures.firstIndex(where: { line.hasPrefix($0.request) }) {
            switch state.failures.remove(at: i).how {
            case .hangUp: return connection.cancel()
            case .status(let code, let message): (status, answer) = (code, ["message": message])
            }
        } else if request.headers["x-api-key"] != key, !line.hasPrefix("GET /server/ping") {
            (status, answer) = (401, ["message": "Invalid API key"])
        } else {
            (status, answer) = handle(line, request)
        }
        let data = (answer as? Data) ?? (try? JSONSerialization.data(withJSONObject: answer, options: .fragmentsAllowed)) ?? Data()
        let type = answer is Data ? "application/octet-stream" : "application/json"
        let head = "HTTP/1.1 \(status) X\r\nContent-Type: \(type)\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + data, completion: .contentProcessed { _ in connection.cancel() })
    }

    // MARK: What it can

    private func handle(_ line: String, _ request: Request) -> (Int, Any) {
        let parts = line.split(whereSeparator: { " /?".contains($0) }).map(String.init)
        let json = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
        let ids = json["ids"] as? [String] ?? []
        func no(_ what: String = "asset") -> (Int, Any) { (400, ["message": "Not found or no \(what) access"]) }
        func may(_ right: String) -> Bool { state.rights.contains("all") || state.rights.contains(right) }
        func refused(_ right: String) -> (Int, Any) { (403, ["message": "Missing required permission: \(right)"]) }

        switch (parts[0], parts[1], parts.count) {
        case ("GET", "server", _): return parts[2] == "ping" ? (200, ["res": "pong"]) : (200, ["major": 4, "minor": 0, "patch": 1])
        case ("GET", "api-keys", _): return (200, ["permissions": state.rights])
        case ("POST", "assets", 2): return may("asset.upload") ? upload(request) : refused("asset.upload")
        case ("POST", "assets", 3) where parts[2] == "bulk-upload-check":
            return (200, ["results": (json["assets"] as? [[String: String]] ?? []).map { asked -> [String: Any] in
                let id = asked["id"] ?? "", sum = Data(base64Encoded: asked["checksum"] ?? "")
                guard let found = state.assets.first(where: { $0.value.data.sha1 == sum }) else { return ["id": id, "action": "accept"] }
                return ["id": id, "action": "reject", "reason": "duplicate", "assetId": found.key, "isTrashed": found.value.isTrashed]
            }])
        case ("PUT", "assets", 3) where parts[2] == "copy":
            guard let old = json["sourceId"] as? String, let new = json["targetId"] as? String, state.assets[new] != nil else { return no() }
            for (id, album) in state.albums where album.assets.contains(old) && !album.assets.contains(new) { state.albums[id]?.assets.append(new) }
            for (id, stack) in state.stacks where stack.assets.contains(old) { state.stacks[id]?.assets.append(new) }
            return (204, "")
        case ("DELETE", "assets", 2):
            guard may("asset.delete") else { return refused("asset.delete") }
            for id in ids { state.assets[id]?.isTrashed = true }
            return (204, "")
        case ("POST", "trash", _):
            for id in ids { state.assets[id]?.isTrashed = false }
            return (200, ["count": ids.count])
        case (let method, "assets", 3...):
            let id = parts[2]
            guard let asset = state.assets[id] else { return no() }
            return one(method, id, asset, Array(parts.dropFirst(3)), json)
        case ("GET", "albums", 2): return (200, state.albums.map { ["id": $0.key, "albumName": $0.value.name, "assetCount": $0.value.assets.count] })
        case ("POST", "albums", 2):
            let id = UUID().uuidString.lowercased()
            state.albums[id] = Album(name: json["albumName"] as? String ?? "", assets: json["assetIds"] as? [String] ?? [])
            return (201, ["id": id, "albumName": state.albums[id]?.name ?? ""])
        case ("PUT", "albums", 4):
            guard let album = state.albums[parts[2]] else { return no("album") }
            state.albums[parts[2]]?.assets += ids.filter { !album.assets.contains($0) }
            return (200, ids.map { ["id": $0, "success": !album.assets.contains($0)] })
        case ("GET", "albums", 3):
            guard let album = state.albums[parts[2]] else { return no("album") }
            return (200, ["id": parts[2], "albumName": album.name, "assetCount": album.assets.count])
        case ("POST", "stacks", _):
            guard let assets = json["assetIds"] as? [String], assets.count > 1, assets.allSatisfy({ state.assets[$0] != nil }) else { return no() }
            var all = assets
            for (id, stack) in state.stacks where stack.assets.contains(where: assets.contains) {
                all += stack.assets.filter { !all.contains($0) }
                state.stacks[id] = nil
            }
            let id = UUID().uuidString.lowercased()
            state.stacks[id] = Stack(primary: assets[0], assets: all)
            return (201, ["id": id, "primaryAssetId": assets[0]])
        case (let method, "stacks", 3...):
            guard let stack = state.stacks[parts[2]] else { return no("stack") }
            if method == "PATCH", let top = json["primaryAssetId"] as? String { state.stacks[parts[2]]?.primary = top }
            if method == "DELETE", let out = parts.last { state.stacks[parts[2]]?.assets.removeAll { $0 == out } }
            return (200, ["id": parts[2], "primaryAssetId": stack.primary, "assets": stack.assets.map { ["id": $0] }])
        case ("POST", "shared-links", _):
            let link = "link\(state.links.count)"
            state.links[link] = json
            return (201, ["id": link, "key": link])
        default: return (404, ["message": "Cannot \(line)"])
        }
    }

    private func one(_ method: String, _ id: String, _ asset: Asset, _ rest: [String], _ json: [String: Any]) -> (Int, Any) {
        switch (method, rest.first) {
        case ("GET", nil):
            var answer: [String: Any] = ["id": id, "originalFileName": asset.name, "checksum": asset.data.sha1.base64EncodedString(), "isTrashed": asset.isTrashed]
            answer["exifInfo"] = ["fileSizeInByte": asset.data.count]
            if let stack = state.stacks.first(where: { $0.value.assets.contains(id) }) { answer["stack"] = ["id": stack.key, "primaryAssetId": stack.value.primary] }
            return (200, answer)
        case ("PATCH", nil):
            if let visibility = json["visibility"] as? String { state.assets[id]?.visibility = visibility }
            if json.keys.contains("rating") { state.assets[id]?.rating = json["rating"] as? Double }
            return (200, ["id": id])
        case ("GET", "original"), ("GET", "thumbnail"): return (200, asset.data)
        case ("GET", "metadata"): return (200, asset.metadata.map { ["key": $0.key, "value": $0.value] })
        case ("PUT", "metadata"):
            for item in json["items"] as? [[String: Any]] ?? [] { if let key = item["key"] as? String { state.assets[id]?.metadata[key] = item["value"] } }
            return (200, [])
        default: return (404, ["message": "Cannot"])
        }
    }

    private func upload(_ request: Request) -> (Int, Any) {
        if request.body.count > state.largest { return (413, ["message": "too large"]) }
        guard let edge = request.headers["content-type"]?.components(separatedBy: "boundary=").last else { return (400, ["message": "no form"]) }
        let line = Data("--\(edge)".utf8)
        var parts: [(head: String, data: Data)] = [], at = request.body.startIndex
        while let start = request.body.range(of: line, in: at..<request.body.endIndex), let end = request.body.range(of: line, in: start.upperBound..<request.body.endIndex) {
            let part = request.body[(start.upperBound + 2)..<(end.lowerBound - 2)]
            if let gap = part.range(of: Data("\r\n\r\n".utf8)) { parts.append((String(decoding: part[..<gap.lowerBound], as: UTF8.self), Data(part[gap.upperBound...]))) }
            at = end.lowerBound
        }
        guard let photo = parts.first(where: { $0.head.contains("\"assetData\"") }), parts.contains(where: { $0.head.contains("\"fileCreatedAt\"") }) else { return (400, ["message": "no photo"]) }
        if parts.contains(where: { $0.head.contains("name=\"filename\"") }) { return (400, ["message": "Unsupported file type"]) }
        if let sum = request.headers["x-immich-checksum"], sum != photo.data.sha1.map({ String(format: "%02x", $0) }).joined() { return (400, ["message": "Invalid checksum"]) }
        if let there = state.assets.first(where: { $0.value.data.sha1 == photo.data.sha1 }) { return (200, ["id": there.key, "status": "duplicate"]) }
        let name = photo.head.components(separatedBy: "filename=\"").last?.components(separatedBy: "\"").first ?? ""
        let id = UUID().uuidString.lowercased()
        state.assets[id] = Asset(name: name, data: photo.data, sidecar: parts.first { $0.head.contains("\"sidecarData\"") }?.data)
        return (201, ["id": id, "status": "created"])
    }
}

private nonisolated extension Data { var sha1: Data { Data(Insecure.SHA1.hash(data: self)) } }
