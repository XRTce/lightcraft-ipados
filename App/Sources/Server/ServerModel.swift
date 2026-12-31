import Foundation
import LightCraftBridge
import Network
import Observation

/// A photo server the person added. Its key is only in the Keychain.
nonisolated struct SavedServer: Codable, Hashable, Identifiable, Sendable {
    var name: String
    let address: String
    /// Where it is reached when not at home.
    var away: String?
    /// Its key may move earlier exports to the trash. For the next sign-in; a new server starts without.
    var mayReplace: Bool?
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

/// The person's photo servers: their screens, and the way to them for uploads and sync.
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
        for server in servers { Keychain.openForUploads(server.address) }
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                self?.reached = [:]
                self?.isOnline = path.status == .satisfied
                self?.isCostly = path.isExpensive
                self?.networkChanged?()
            }
        }
        monitor.start(queue: .main)
    }

    // MARK: The way there

    @ObservationIgnored private let monitor = NWPathMonitor()
    private(set) var isOnline = true
    /// Mobile data, or another device's.
    private(set) var isCostly = false
    @ObservationIgnored var networkChanged: (() -> Void)?
    /// Which address answered, on this network.
    @ObservationIgnored private var reached: [String: String] = [:]

    func server(_ address: String?) -> SavedServer? { servers.first { $0.address == address } }

    /// By the address that answers: at home the one there, else the other.
    func immich(_ server: SavedServer) async throws -> Immich {
        guard let key = try Keychain.value(for: server.address) else { throw ImmichError.keyRejected }
        guard let home = Immich(address: server.address, key: key) else { throw ImmichError.notFound }
        guard let other = server.away, let away = Immich(address: other, key: key) else { return home }
        if let known = reached[server.address] { return known == other ? away : home }
        if await home.answers(within: 3) { reached[server.address] = server.address; return home }
        if await away.answers(within: 10) { reached[server.address] = other; return away }
        throw ImmichError.unreachable(String(localized: "Neither of its two addresses answers."))
    }

    /// The address that was used last did not answer.
    func forgetWay(to server: SavedServer) { reached[server.address] = nil }

    /// `nil` or empty: only one address.
    func setAway(_ typed: String?, for server: SavedServer) throws {
        guard let index = servers.firstIndex(where: { $0.address == server.address }) else { return }
        let typed = typed?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !typed.isEmpty, SavedServer.address(from: typed) == nil { throw Problem(String(localized: "This is not the address of a server. It looks like https://photos.example.com.")) }
        servers[index].away = typed.isEmpty ? nil : SavedServer.address(from: typed)
        reached = [:]
        save()
    }

    /// Told when a server has another key: what waits for one can go on.
    @ObservationIgnored var keyChanged: (() -> Void)?
    /// A sign-in made one for this address, and whether it may move photos to the trash there.
    @ObservationIgnored var keyMade: ((String, Bool) -> Void)?
    /// The keys this device made, by server: the next one takes the place of the last. Only their ids, which open nothing.
    private static let made = "madeKeys"

    /// Makes a key that can do what this app needs and no more. `mayReplace`: also move photos to the trash there, for exports
    /// that take the place of earlier ones.
    func makeKey(_ signIn: ImmichSignIn, _ session: ImmichSignIn.Session, for address: String, name: String, mayReplace: Bool) async throws -> ImmichSignIn.Made {
        var made = UserDefaults.standard.dictionary(forKey: Self.made) as? [String: String] ?? [:]
        let rights = Immich.rights + (mayReplace ? [Immich.rightToReplace] : [])
        let new = try await signIn.makeKey(session, name: ImmichSignIn.name("LightCraft \(Device.kind), sync and export"), rights: rights, replacing: made[address]) { key in
            try await self.add(address: address, name: name, key: key, reachedAt: signIn.server.address.absoluteString)
        }
        made[address] = new.id
        if let index = servers.firstIndex(where: { $0.address == address }) { servers[index].mayReplace = mayReplace; save() }
        UserDefaults.standard.set(made, forKey: Self.made)
        keyMade?(address, mayReplace)
        return new
    }

    /// Add a server that answers and takes the key, or give a known one a new key. `reachedAt`: its other address, when it
    /// answers there now.
    func add(address typed: String, name: String, key: String, reachedAt: String? = nil) async throws {
        guard let address = SavedServer.address(from: typed) else {
            throw CoreError.Command(message: String(localized: "This is not the address of a server. It looks like https://photos.example.com."))
        }
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await Self.reach { try PhotoServer(address: reachedAt ?? address, key: key).check() }
        try Keychain.set(key, for: address)
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let server = SavedServer(name: name.isEmpty ? URLComponents(string: address)?.host ?? address : name, address: address, away: self.server(address)?.away)
        if let index = servers.firstIndex(where: { $0.address == address }) { servers[index] = server } else { servers.append(server) }
        save()
        keyChanged?()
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

    #if DEBUG
    func addForTests(_ address: String, key: String = "test-key") {
        try? Keychain.set(key, for: address)
        servers = [SavedServer(name: "Test", address: address)]
    }
    #endif

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(servers), forKey: Self.key) }

    nonisolated deinit {}
}
