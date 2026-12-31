import CryptoKit
import Foundation

/// What went wrong between this device and a photo server, so that the app can tell what to do about it.
nonisolated enum ImmichError: LocalizedError, Equatable, Sendable {
    case keyRejected
    /// The key works, but may not do this. The right's name as Immich lists it.
    case missingRight(String)
    case tooLarge
    case notFound
    case refused(Int, String)
    case unreachable(String)

    /// Trying again later can help, without anybody doing something.
    var passes: Bool {
        switch self {
        case .unreachable: true
        case .refused(let status, _): status >= 500 || status == 429 || status == 408
        default: false
        }
    }

    /// It is not about one photo: with the next one it would be the same. (A tunnel whose server is away answers so to everything, a
    /// server that stumbles over one photo says 500 to that one only.)
    var stopsAll: Bool {
        switch self {
        case .keyRejected, .missingRight, .unreachable: true
        case .refused(let status, _): [408, 429, 502, 503, 504].contains(status)
        default: false
        }
    }

    var errorDescription: String? {
        switch self {
        case .keyRejected: String(localized: "The server did not accept the key. It may have expired or been deleted: sign in again.")
        case .missingRight(let right): String(localized: "The API key may not do this. On the server, give it the right “\(right)”.")
        case .tooLarge: String(localized: "The server, or a tunnel before it, does not take files this large. At home, or through a VPN, it may work.")
        case .notFound: String(localized: "The server does not have this any more.")
        case .refused(let status, let why): String(localized: "The server answered: \(why.isEmpty ? "\(status)" : why)")
        case .unreachable(let why): String(localized: "The server can't be reached. \(why)")
        }
    }
}

/// What this app asks of an Immich server beyond browsing: uploads, albums, stacks, links and what is stored with a photo.
/// Written from api.immich.app and answers of a server.
nonisolated struct Immich: Sendable {
    /// Without `/api`.
    let address: URL
    let key: String
    /// Of a sign-in, in place of a key: only ``ImmichSignIn`` has one, for a moment.
    var token: String?
    var session: URLSession = Self.plain

    struct Asset: Sendable, Equatable { let id: String; let isTrashed: Bool }
    struct Album: Sendable, Equatable, Hashable, Codable { let id: String; let name: String }
    struct Stack: Sendable, Equatable { let id: String; let primary: String; let assets: [String] }
    /// `sha1`: none for files the server only reads from a folder of its own, as it counts their place there and not their bytes.
    struct Details: Sendable, Equatable { let name: String; let sha1: Data?; let isTrashed: Bool; let stack: String?; let bytes: Int?; var rating: Int?; var caption: String? }
    /// One photo or video of ``all()``.
    struct Listed: Sendable, Equatable { let id: String; let name: String; let sha1: Data?; let isTrashed: Bool }

    /// `nil`: not an address.
    init?(address: String, key: String) {
        var text = address.trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("/") { text.removeLast() }
        if text.hasSuffix("/api") { text.removeLast(4) }
        guard let url = URL(string: text), url.host() != nil, ["http", "https"].contains(url.scheme) else { return nil }
        (self.address, self.key) = (url, key)
    }

    private static let plain: URLSession = {
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 30
        settings.httpShouldSetCookies = false
        settings.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: settings, delegate: SameServer(), delegateQueue: nil)
    }()

    /// The key goes to the server it is for and to no other, whatever that one answers.
    final class SameServer: NSObject, URLSessionTaskDelegate {
        func urlSession(_: URLSession, task: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
            let (old, new) = (task.originalRequest?.url, request.url)
            return old?.scheme == new?.scheme && old?.host() == new?.host() && old?.port == new?.port ? request : nil
        }

        nonisolated deinit {}
    }

    // MARK: Asking

    func request(_ method: String, _ path: String, _ body: JSON? = nil) throws -> URLRequest {
        guard let url = URL(string: address.absoluteString + "/api" + path) else { throw ImmichError.notFound }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let token { request.setValue(token, forHTTPHeaderField: "x-immich-session-token") } else if !key.isEmpty { request.setValue(key, forHTTPHeaderField: "x-api-key") }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    @discardableResult
    func ask(_ method: String, _ path: String, _ body: JSON? = nil) async throws -> JSON {
        let (data, status) = try await send(try request(method, path, body))
        return try Self.answer(data, status)
    }

    private func send(_ request: URLRequest) async throws -> (Data, Int) {
        do {
            let (data, answer) = try await session.data(for: request)
            return (data, (answer as? HTTPURLResponse)?.statusCode ?? 0)
        } catch {
            throw Self.reason(error)
        }
    }

    static func reason(_ error: any Error) -> any Error {
        if error is ImmichError || error is CancellationError { return error }
        if (error as? URLError)?.code == .cancelled { return CancellationError() }
        return ImmichError.unreachable(error.localizedDescription)
    }

    static func answer(_ data: Data, _ status: Int) throws -> JSON {
        let answer = try? JSONDecoder().decode(JSON.self, from: data)
        if 200..<300 ~= status { return answer ?? .null }
        let message = answer.flatMap { $0["message"].string ?? $0["message"].array.compactMap(\.string).first } ?? ""
        switch status {
        case 401: throw ImmichError.keyRejected
        case 403: throw ImmichError.missingRight(message.split(separator: ":").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? message)
        case 404: throw ImmichError.notFound
        case 413: throw ImmichError.tooLarge
        // (Immich says so when an id is unknown)
        case 400 where message.hasPrefix("Not found or no "): throw ImmichError.notFound
        default: throw ImmichError.refused(status, message)
        }
    }

    /// Whether it answers at all, quickly.
    func answers(within seconds: TimeInterval) async -> Bool {
        guard var request = try? request("GET", "/server/ping") else { return false }
        request.timeoutInterval = seconds
        guard let (data, status) = try? await send(request) else { return false }
        return (try? Self.answer(data, status))?["res"].string == "pong"
    }

    /// Rights the key lacks for `needed`. Empty also when the server does not say.
    func missingRights(_ needed: [String]) async throws -> [String] {
        let rights = try await ask("GET", "/api-keys/me")["permissions"].array.compactMap(\.string)
        return rights.isEmpty || rights.contains("all") ? [] : needed.filter { !rights.contains($0) }
    }

    /// Beside ``rights``: photos may go to the server's trash, when an export takes the place of an earlier one, and when they are deleted here.
    static let rightToReplace = "asset.delete"
    /// What LightCraft Link on the Mac needs.
    static let linkRights = ["asset.read", "asset.download", "asset.upload", "asset.update"]
    /// What this app needs, for importing, exports and sync.
    static let rights = [
        "asset.read", "asset.view", "asset.download", "asset.upload", "asset.update", "asset.copy", "album.read", "album.create", "album.update", "album.delete", "albumAsset.create", "albumAsset.delete",
        "stack.create", "stack.read", "stack.update", "sharedLink.create",
    ]

    // MARK: Photos

    /// Those the server has, by the caller's names for them.
    func known(_ photos: [(id: String, sha1: Data)]) async throws -> [String: Asset] {
        guard !photos.isEmpty else { return [:] }
        let asked: [JSON] = photos.map { ["id": .string($0.id), "checksum": .string($0.sha1.base64EncodedString())] }
        var found: [String: Asset] = [:]
        for result in try await ask("POST", "/assets/bulk-upload-check", ["assets": .array(asked)])["results"].array {
            guard let id = result["id"].string, let asset = result["assetId"].string else { continue }
            found[id] = Asset(id: asset, isTrashed: result["isTrashed"].bool ?? false)
        }
        return found
    }

    func details(_ asset: String) async throws -> Details {
        let a = try await ask("GET", "/assets/\(asset)")
        return Details(
            name: a["originalFileName"].string ?? "", sha1: Self.sum(a), isTrashed: a["isTrashed"].bool ?? false,
            stack: a["stack"]["id"].string, bytes: a["exifInfo"]["fileSizeInByte"].double.map { Int($0) },
            rating: a["exifInfo"]["rating"].double.map { Int($0) }, caption: a["exifInfo"]["description"].string.flatMap { $0.isEmpty ? nil : $0 })
    }

    private static func sum(_ a: JSON) -> Data? { a["libraryId"].string == nil ? a["checksum"].string.flatMap { Data(base64Encoded: $0) } : nil }

    /// Everything in the account, the newest first, with what is in the trash and in the archive. A thousand per request.
    func all() async throws -> [Listed] {
        var found: [Listed] = [], known: Set<String> = [], page = 1
        while true {
            try Task.checkCancellation()
            let answer = try await ask("POST", "/search/metadata", ["size": 1000, "page": JSON(page), "withDeleted": true])["assets"]
            // (what is added meanwhile moves the others on: one may come twice)
            for a in answer["items"].array {
                guard let id = a["id"].string, known.insert(id).inserted else { continue }
                found.append(Listed(id: id, name: a["originalFileName"].string ?? "", sha1: Self.sum(a), isTrashed: a["isTrashed"].bool ?? false))
            }
            guard let next = answer["nextPage"].string.flatMap(Int.init) ?? answer["nextPage"].double.map({ Int($0) }), next > page else { return found }
            page = next
        }
    }

    func set(_ asset: String, _ values: JSON) async throws { try await ask("PATCH", "/assets/\(asset)", values) }

    /// Into the server's trash, where they stay for a while.
    func trash(_ assets: [String]) async throws { try await ask("DELETE", "/assets", ["ids": JSON(assets), "force": false]) }

    func restore(_ assets: [String]) async throws { try await ask("POST", "/trash/restore/assets", ["ids": JSON(assets)]) }

    /// Albums, links, favourite and stack of `old`, for `new` too.
    func carryOver(from old: String, to new: String) async throws {
        try await ask("PUT", "/assets/copy", ["sourceId": .string(old), "targetId": .string(new), "albums": true, "favorite": true, "sharedLinks": true, "stack": true, "sidecar": false])
    }

    func preview(_ asset: String, large: Bool = true) async throws -> Data {
        let (data, status) = try await send(try request("GET", "/assets/\(asset)/thumbnail?size=\(large ? "preview" : "thumbnail")"))
        guard 200..<300 ~= status else { _ = try Self.answer(data, status); return data }
        return data
    }

    /// The original, compared by its checksum before it gets to `file`.
    func download(_ asset: String, to file: URL) async throws {
        let details = try await details(asset)
        let (got, answer): (URL, URLResponse)
        do { (got, answer) = try await session.download(for: try request("GET", "/assets/\(asset)/original")) } catch { throw Self.reason(error) }
        defer { try? FileManager.default.removeItem(at: got) }
        let status = (answer as? HTTPURLResponse)?.statusCode ?? 0
        guard 200..<300 ~= status else { _ = try Self.answer(try Data(contentsOf: got), status); return }
        let isWhole = if let sha1 = details.sha1 { try got.sha1() == sha1 } else { try details.bytes == nil || got.resourceValues(forKeys: [.fileSizeKey]).fileSize == details.bytes }
        guard isWhole else { throw ImmichError.refused(0, String(localized: "The photo did not arrive whole.")) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: got, to: file)
    }

    // MARK: Uploads

    /// A photo on its way.
    struct Upload: Sendable { let request: URLRequest; let body: URL }

    /// Writes what is sent into `body`: iPadOS sends files, not memory, while the app is closed. No `filename` field: with it
    /// and a sidecar the server refuses.
    func upload(_ file: URL, name: String, sha1: Data, taken: Date?, sidecar: Data? = nil, body: URL) throws -> Upload {
        let edge = "lightcraft-\(UUID().uuidString)"
        let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .now
        func field(_ name: String, _ value: String) -> String { "--\(edge)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n" }
        func start(_ name: String, _ file: String, _ type: String) -> String {
            let safe = file.replacing("\"", with: "'").replacing("\r", with: " ").replacing("\n", with: " ")
            return "--\(edge)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(safe)\"\r\nContent-Type: \(type)\r\n\r\n"
        }
        let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let manager = FileManager.default
        try manager.createDirectory(at: body.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? manager.removeItem(at: body)
        guard manager.createFile(atPath: body.path(percentEncoded: false), contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        do {
            let out = try FileHandle(forWritingTo: body), from = try FileHandle(forReadingFrom: file)
            defer { try? out.close(); try? from.close() }
            try out.write(contentsOf: Data((field("fileCreatedAt", (taken ?? changed).formatted(iso)) + field("fileModifiedAt", changed.formatted(iso))).utf8))
            try out.write(contentsOf: Data(start("assetData", name, "application/octet-stream").utf8))
            while let part = try from.read(upToCount: 4 << 20), !part.isEmpty { try out.write(contentsOf: part) }
            if let sidecar {
                try out.write(contentsOf: Data(("\r\n" + start("sidecarData", name + ".xmp", "application/xml")).utf8) + sidecar)
            }
            try out.write(contentsOf: Data("\r\n--\(edge)--\r\n".utf8))
        } catch {
            try? manager.removeItem(at: body)
            throw error
        }
        var request = try request("POST", "/assets")
        request.setValue("multipart/form-data; boundary=\(edge)", forHTTPHeaderField: "Content-Type")
        request.setValue(sha1.map { String(format: "%02x", $0) }.joined(), forHTTPHeaderField: "x-immich-checksum")
        request.timeoutInterval = 600
        return Upload(request: request, body: body)
    }

    /// What the server made of an upload: the photo's id.
    static func uploaded(_ data: Data, _ status: Int) throws -> String {
        guard let id = try answer(data, status)["id"].string else { throw ImmichError.refused(status, "") }
        return id
    }

    /// Small things only: it is not kept when the app closes.
    func uploadNow(_ data: Data, name: String) async throws -> String {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: name)
        try data.write(to: file)
        let upload = try upload(file, name: name, sha1: data.sha1, taken: nil, body: folder.appending(path: "body"))
        return try await sendNow(upload)
    }

    /// Send it while the app is open. The photo's id.
    func sendNow(_ upload: Upload) async throws -> String {
        do {
            let (got, answer) = try await session.upload(for: upload.request, fromFile: upload.body)
            return try Self.uploaded(got, (answer as? HTTPURLResponse)?.statusCode ?? 0)
        } catch { throw Self.reason(error) }
    }

    // MARK: Albums, stacks, links

    func albums() async throws -> [Album] {
        let own = try await ask("GET", "/albums").array.compactMap { a in a["id"].string.map { Album(id: $0, name: a["albumName"].string ?? "") } }
        return own.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func makeAlbum(_ name: String) async throws -> Album {
        guard let id = try await ask("POST", "/albums", ["albumName": .string(name)])["id"].string else { throw ImmichError.refused(0, "") }
        return Album(id: id, name: name)
    }

    /// Photos that are in it already stay.
    func add(_ assets: [String], to album: String) async throws { try await ask("PUT", "/albums/\(album)/assets", ["ids": JSON(assets)]) }

    /// The photos stay in Immich.
    func take(_ assets: [String], outOf album: String) async throws { try await ask("DELETE", "/albums/\(album)/assets", ["ids": JSON(assets)]) }
    func rename(_ album: String, to name: String) async throws { try await ask("PATCH", "/albums/\(album)", ["albumName": .string(name)]) }
    func count(in album: String) async throws -> Int { try await ask("GET", "/albums/\(album)")["assetCount"].double.map { Int($0) } ?? 1 }
    func deleteAlbum(_ album: String) async throws { try await ask("DELETE", "/albums/\(album)") }

    /// The first one on top.
    func stack(_ assets: [String]) async throws { try await ask("POST", "/stacks", ["assetIds": JSON(assets)]) }

    func stack(_ id: String) async throws -> Stack {
        let s = try await ask("GET", "/stacks/\(id)")
        return Stack(id: id, primary: s["primaryAssetId"].string ?? "", assets: s["assets"].array.compactMap { $0["id"].string })
    }

    func putOnTop(_ asset: String, of stack: String) async throws { try await ask("PATCH", "/stacks/\(stack)", ["primaryAssetId": .string(asset)]) }
    func take(_ asset: String, outOf stack: String) async throws { try await ask("DELETE", "/stacks/\(stack)/assets/\(asset)") }

    struct LinkOptions: Sendable, Equatable { var until: Date?; var password = ""; var download = true; var details = false }

    func link(toAlbum album: String, _ options: LinkOptions) async throws -> URL {
        var body: [String: JSON] = [
            "type": "ALBUM", "albumId": .string(album), "allowDownload": JSON(options.download), "showMetadata": JSON(options.details), "allowUpload": false,
        ]
        if let until = options.until { body["expiresAt"] = .string(until.formatted(.iso8601)) }
        if !options.password.isEmpty { body["password"] = .string(options.password) }
        guard let key = try await ask("POST", "/shared-links", .object(body))["key"].string else { throw ImmichError.refused(0, "") }
        return address.appending(path: "share/\(key)")
    }

    // MARK: What is stored with a photo

    func metadata(_ asset: String) async throws -> [String: JSON] {
        let items = try await ask("GET", "/assets/\(asset)/metadata").array
        return Dictionary(items.compactMap { item in item["key"].string.map { ($0, item["value"]) } }) { $1 }
    }

    func setMetadata(_ asset: String, _ items: [(key: String, value: JSON)]) async throws {
        try await ask("PUT", "/assets/\(asset)/metadata", ["items": .array(items.map { ["key": .string($0.key), "value": $0.value] })])
    }
}

nonisolated extension URL {
    /// Read in pieces: a raw file can be larger than the memory there is.
    func sha1() throws -> Data {
        let file = try FileHandle(forReadingFrom: self)
        defer { try? file.close() }
        var hash = Insecure.SHA1()
        while let part = try file.read(upToCount: 4 << 20), !part.isEmpty {
            try Task.checkCancellation()
            hash.update(data: part)
        }
        return Data(hash.finalize())
    }
}

nonisolated extension Data {
    var sha1: Data { Data(Insecure.SHA1.hash(data: self)) }
}
