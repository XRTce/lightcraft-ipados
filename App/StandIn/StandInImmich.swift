import CryptoKit
import Foundation
import Network

/// Stands for an Immich server in tests: photos, albums, stacks, links and stored values in memory. It can refuse, break off,
/// fill up and forget. Written from api.immich.app and the answers of a real server (docs/sync.md).
nonisolated final class StandInImmich: @unchecked Sendable {
    struct Asset { var name: String; var data: Data; var sidecar: Data?; var isTrashed = false; var visibility = "timeline"; var rating: Double?; var caption = ""; var metadata: [String: Any] = [:] }
    struct Album { var name: String; var assets: [String] }
    struct Stack { var primary: String; var assets: [String] }
    struct Key { let id: String; let name: String; let rights: [String] }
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
        /// Lets photos wait for an answer, but not the sync's own pictures.
        var isSlow = false
        /// But this one, by its name.
        var passes: String?
        /// The original of this one takes long.
        var slowAsset: String?
        /// Originals wait until this is off again.
        var holdsOriginals = false
        /// Made by a sign-in: what they are, by their secret.
        var keys: [String: Key] = [:]
        /// Sign-ins that go on, by their token.
        var sessions: Set<String> = []
        var hasBrowser = true
        var hasPassword = true
        /// A visit to the sign-in page: the code it gives, and what it was asked with.
        var visits: [String: (state: String, challenge: String)] = [:]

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
        if state.isSlow, line == "POST /assets", request.body.range(of: Data("IMG_".utf8)) != nil, state.passes.map({ request.body.range(of: Data($0.utf8)) == nil }) ?? true { return queue.asyncAfter(deadline: .now() + 0.2) { self.reply(connection, request) } }
        if state.holdsOriginals, line.hasPrefix("GET /assets/"), line.hasSuffix("/original") { return queue.asyncAfter(deadline: .now() + 0.2) { self.reply(connection, request) } }
        if let slow = state.slowAsset, line == "GET /assets/\(slow)/original" { state.requests.append(line); return queue.asyncAfter(deadline: .now() + 20) { connection.cancel() } }
        state.requests.append(line)
        var (status, answer): (Int, Any)
        if let i = state.failures.firstIndex(where: { line.hasPrefix($0.request) }) {
            switch state.failures.remove(at: i).how {
            case .hangUp: return connection.cancel()
            case .status(let code, let message): (status, answer) = (code, ["message": message])
            }
        } else if let open = open(line, request) {
            (status, answer) = open
        } else if let token = request.headers["x-immich-session-token"] {
            (status, answer) = state.sessions.contains(token) ? signedIn(line, request, token) : (401, ["message": "Invalid user token"])
        } else if let rights = request.headers["x-api-key"].flatMap({ $0 == key ? state.rights : state.keys[$0]?.rights }) {
            asking = rights
            let need = Self.right(line)
            (status, answer) = need.isEmpty || rights.contains("all") || rights.contains(need) ? handle(line, request) : (403, ["message": "Missing required permission: \(need)"])
        } else {
            (status, answer) = (401, ["message": "Invalid API key"])
        }
        let data = (answer as? Data) ?? (try? JSONSerialization.data(withJSONObject: answer, options: .fragmentsAllowed)) ?? Data()
        let type = line.hasPrefix("GET /sign-in") ? "text/html" : answer is Data ? "application/octet-stream" : "application/json"
        let head = "HTTP/1.1 \(status) X\r\nContent-Type: \(type)\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + data, completion: .contentProcessed { _ in connection.cancel() })
    }

    // MARK: Signing in

    /// Rights of the key that asks.
    private var asking: [String] = []

    /// The right each request needs, as api.immich.app lists them.
    private static func right(_ line: String) -> String {
        let parts = line.split(whereSeparator: { " /?".contains($0) }).map(String.init)
        guard parts.count > 1 else { return "" }
        switch (parts[0], parts[1], parts.count > 3 ? parts[3] : "") {
        case ("POST", "assets", _): return "asset.upload"
        case ("PUT", "assets", _) where parts[2] == "copy": return "asset.copy"
        case ("PUT", "assets", _), ("PATCH", "assets", _): return "asset.update"
        case ("DELETE", "assets", _), ("POST", "trash", _): return "asset.delete"
        case ("GET", "assets", "original"): return "asset.download"
        case ("GET", "assets", "thumbnail"): return "asset.view"
        case ("GET", "assets", _), ("POST", "search", _): return "asset.read"
        case ("GET", "albums", _): return "album.read"
        case ("POST", "albums", _): return "album.create"
        case ("PUT", "albums", _): return "albumAsset.create"
        case ("DELETE", "albums", "assets"): return "albumAsset.delete"
        case ("DELETE", "albums", _): return "album.delete"
        case ("PATCH", "albums", _): return "album.update"
        case ("POST", "stacks", _): return "stack.create"
        case ("GET", "stacks", _): return "stack.read"
        case (_, "stacks", _): return "stack.update"
        case ("POST", "shared-links", _): return "sharedLink.create"
        default: return ""
        }
    }

    /// What it answers to anybody.
    private func open(_ line: String, _ request: Request) -> (Int, Any)? {
        let json = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
        func enter() -> (Int, Any) {
            let token = UUID().uuidString
            state.sessions.insert(token)
            return (201, ["accessToken": token, "name": "Anna", "userEmail": "anna@example.com"])
        }
        switch line.split(separator: "?").first.map(String.init) ?? line {
        case "GET /server/ping": return (200, ["res": "pong"])
        case "GET /server/features": return (200, ["oauth": state.hasBrowser, "passwordLogin": state.hasPassword])
        case "POST /oauth/authorize":
            guard let back = json["redirectUri"] as? String, back == "app.immich:///oauth-callback", let asked = json["state"] as? String, let challenge = json["codeChallenge"] as? String
            else { return (400, ["message": "Redirect URI is not allowed"]) }
            let code = UUID().uuidString
            state.visits[code] = (asked, challenge)
            return (201, ["url": "\(address)/sign-in?code=\(code)&state=\(asked)"])
        // (the page of a sign-in service: some write the address back with one slash)
        case "GET /sign-in":
            let query = line.components(separatedBy: "?").last ?? ""
            return (200, Data("<html><body style='font: 40px sans-serif; padding: 60px'><p>Test Sign-In</p><a href='app.immich:/oauth-callback?\(query)'>Sign In as Anna</a></body></html>".utf8))
        case "POST /oauth/callback":
            guard let url = json["url"] as? String, url.hasPrefix("app.immich:///oauth-callback?"), let items = URLComponents(string: url)?.queryItems, let code = items.first(where: { $0.name == "code" })?.value,
                let visit = state.visits.removeValue(forKey: code), visit.state == json["state"] as? String,
                Data(SHA256.hash(data: Data((json["codeVerifier"] as? String ?? "").utf8))).base64EncodedString().prefix(43) == visit.challenge.replacing("-", with: "+").replacing("_", with: "/")
            else { return (500, ["message": "Failed to finish oauth"]) }
            return enter()
        case "POST /auth/login":
            return json["email"] as? String == "anna@example.com" && json["password"] as? String == "right" ? enter() : (401, ["message": "Incorrect email or password"])
        default: return nil
        }
    }

    /// What a sign-in may do here: only make and remove keys, and end.
    private func signedIn(_ line: String, _ request: Request, _ token: String) -> (Int, Any) {
        let json = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
        switch line {
        case "POST /api-keys":
            let (id, secret, rights) = (UUID().uuidString.lowercased(), UUID().uuidString, json["permissions"] as? [String] ?? [])
            state.keys[secret] = Key(id: id, name: json["name"] as? String ?? "", rights: rights)
            return (201, ["id": id, "name": json["name"] ?? "", "permissions": rights, "secret": secret])
        case "POST /auth/logout":
            state.sessions.remove(token)
            return (200, ["successful": true, "redirectUri": "/auth/login"])
        case let line where line.hasPrefix("DELETE /api-keys/"):
            guard let found = state.keys.first(where: { line.hasSuffix($0.value.id) }) else { return (400, ["message": "API Key not found"]) }
            state.keys[found.key] = nil
            return (204, "")
        default: return (403, ["message": "Not in this test"])
        }
    }

    // MARK: What it can

    private func handle(_ line: String, _ request: Request) -> (Int, Any) {
        let parts = line.split(whereSeparator: { " /?".contains($0) }).map(String.init)
        let json = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
        let ids = json["ids"] as? [String] ?? []
        func no(_ what: String = "asset") -> (Int, Any) { (400, ["message": "Not found or no \(what) access"]) }
        func may(_ right: String) -> Bool { asking.contains("all") || asking.contains(right) }
        func refused(_ right: String) -> (Int, Any) { (403, ["message": "Missing required permission: \(right)"]) }

        switch (parts[0], parts[1], parts.count) {
        case ("GET", "server", _): return parts[2] == "ping" ? (200, ["res": "pong"]) : (200, ["major": 4, "minor": 0, "patch": 1])
        case ("GET", "api-keys", _): return (200, ["permissions": asking])
        case ("POST", "search", _):
            let size = json["size"] as? Int ?? 250, page = json["page"] as? Int ?? 1, all = state.assets.filter { !$0.value.isTrashed || json["withDeleted"] as? Bool == true }.sorted { $0.key < $1.key }
            let some = all.dropFirst((page - 1) * size).prefix(size)
            let items = some.map { ["id": $0.key, "originalFileName": $0.value.name, "checksum": $0.value.data.sha1.base64EncodedString(), "isTrashed": $0.value.isTrashed] as [String: Any] }
            return (200, ["assets": ["items": items, "nextPage": all.count > page * size ? "\(page + 1)" : NSNull()] as [String: Any]])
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
            guard ids.allSatisfy({ state.assets[$0] != nil }) else { return no() }
            for id in ids { state.assets[id]?.isTrashed = true }
            return (204, "")
        case ("POST", "trash", _):
            guard ids.allSatisfy({ state.assets[$0] != nil }) else { return no() }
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
        case ("DELETE", "albums", 4):
            guard let album = state.albums[parts[2]] else { return no("album") }
            state.albums[parts[2]]?.assets.removeAll { ids.contains($0) }
            return (200, ids.map { ["id": $0, "success": album.assets.contains($0)] })
        case ("PATCH", "albums", 3):
            guard state.albums[parts[2]] != nil else { return no("album") }
            if let name = json["albumName"] as? String { state.albums[parts[2]]?.name = name }
            return (200, ["id": parts[2]])
        case ("DELETE", "albums", 3):
            guard state.albums.removeValue(forKey: parts[2]) != nil else { return no("album") }
            return (204, "")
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
            answer["exifInfo"] = ["fileSizeInByte": asset.data.count, "rating": asset.rating ?? NSNull(), "description": asset.caption] as [String: Any]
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
