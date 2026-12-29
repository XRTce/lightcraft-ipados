import Foundation
import LightCraftBridge
import Observation

/// A photo server the person added. Its key is only in the Keychain.
nonisolated struct SavedServer: Codable, Hashable, Identifiable, Sendable {
    var name: String
    let address: String
    var id: String { address }

    /// What was typed as an address the server client takes: `photos.local:2283` means `http://photos.local:2283`.
    static func address(from typed: String) -> String? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "http://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URLComponents(string: text), ["http", "https"].contains(url.scheme), url.host?.isEmpty == false, url.query == nil, url.user == nil
        else { return nil }
        return text
    }
}

/// The photo server screens: the servers, and one server's albums and photos.
@Observable
final class ServerModel {
    private let library: LibraryModel
    private(set) var servers: [SavedServer]
    private(set) var importing = false
    /// The last import's result, until the person has seen it.
    var result: ImportSummary?
    private static let key = "photoServers"

    init(library: LibraryModel) {
        self.library = library
        let saved = UserDefaults.standard.data(forKey: Self.key)
        servers = saved.flatMap { try? JSONDecoder().decode([SavedServer].self, from: $0) } ?? []
    }

    /// Add a server that answers and takes the key, or give a known one a new key.
    func add(address typed: String, name: String, key: String) async throws {
        guard let address = SavedServer.address(from: typed) else {
            throw CoreError.Command(message: String(localized: "This is not the address of a server. It looks like https://photos.example.com."))
        }
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await Self.reach { try PhotoServer(address: address, key: key).check() }
        try Keychain.set(key, for: address)
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let server = SavedServer(name: name.isEmpty ? URLComponents(string: address)?.host ?? address : name, address: address)
        servers = servers.filter { $0.address != address } + [server]
        save()
    }

    func remove(_ server: SavedServer) {
        do {
            try Keychain.remove(server.address)
            servers.removeAll { $0 == server }
            save()
        } catch {
            library.failure = error.localizedDescription
        }
    }

    func connect(_ server: SavedServer) async throws -> PhotoServer {
        guard let key = try Keychain.value(for: server.address) else { throw ServerError.KeyRejected(message: "") }
        return try await Self.reach { try PhotoServer(address: server.address, key: key) }
    }

    /// Server calls block, for as long as the network takes.
    nonisolated static func reach<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(with: Result(catching: work)) }
        }
    }

    func importPhotos(_ photos: [ServerPhoto], from server: PhotoServer, album: String?) async {
        guard let engine = library.engine, !importing else { return }
        importing = true
        await library.report { result = try await engine.importPhotos(photos, from: server, album: album) }
        importing = false
    }

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(servers), forKey: Self.key) }
}
