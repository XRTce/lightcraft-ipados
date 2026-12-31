import Foundation
import Network
import OSLog

/// What one device tells the other while a photo is open: which, where in it, and its settings after every step.
nonisolated struct LinkMessage: Codable, Sendable, Equatable {
    var place: SyncPlace?
    /// The develop payload of the sync. `nil`: as before.
    var develop: String?
    /// A slider is being dragged; more comes at once.
    var isMoving = false
    /// The other device is to open it: the person goes on there.
    var goesOn = false
    // Optional, as everything that comes later has to be: a device with an earlier version neither sends nor misses it.
    /// What the person taps on a device used as a remote control. Such a message has nothing else in it.
    var asks: [LinkAsk]?
    /// For a remote control: what it can change here, and how it is now.
    var remote: LinkRemote?
    /// For a remote control: the photo as it looks here, a JPEG. `nil`: as before.
    var picture: Data?
}

/// The way between two of the person's devices on one network, without the server: found by Bonjour, encrypted with a key that
/// both work out from what they published in Immich (``LinkKey``). A device that is not there has no key and gets no word.
@MainActor
final class DirectLink {
    nonisolated static let service = "_lightcraft-link._tcp"
    private static let largest = 32 << 20
    private static let log = Logger(subsystem: "io.github.xrtce.lightcraft", category: "direct-link")

    private let me: String
    private var keys: [String: Data] = [:]
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var connections: [String: NWConnection] = [:]
    private var pending: [ObjectIdentifier: NWConnection] = [:]
    private var found: [String: NWEndpoint] = [:]
    /// Not sent yet: only the newest counts.
    private var waiting: [String: LinkMessage] = [:]
    /// Not sent yet, and all of these count.
    private var asking: [String: [LinkAsk]] = [:]
    private var isSending: Set<String> = []

    var received: (_ from: String, LinkMessage) -> Void = { _, _ in }
    var changed: () -> Void = {}
    private(set) var connected: Set<String> = [] { didSet { if connected != oldValue { changed() } } }

    /// `isAlone`: within one device, for tests; ``meet(_:at:)`` stands for Bonjour.
    init(me: String, isAlone: Bool = false) { (self.me, self.isAlone) = (me, isAlone) }
    private let isAlone: Bool

    var port: UInt16? { listener?.port?.rawValue }
    func meet(_ id: String, at port: UInt16) {
        found[id] = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        connect()
    }

    /// `peers`: the other devices' public keys by their ids. Does nothing when nothing is new.
    func use(_ peers: [String: Data]) {
        let new = peers.compactMapValues { LinkKey.shared(with: $0)?.withUnsafeBytes { Data($0) } }
        guard new != keys || (listener == nil && !new.isEmpty) else { return }
        Self.log.info("keys: \(new.map { "\($0.key) \($0.value.sha1.prefix(3).map { String(format: "%02x", $0) }.joined())" }.sorted().joined(separator: ", "), privacy: .public)")
        stop()
        keys = new
        if new.isEmpty { return }
        listen()
        browse()
    }

    func stop() {
        listener?.cancel()
        browser?.cancel()
        for connection in connections.values { connection.cancel() }
        for connection in pending.values { connection.cancel() }
        (listener, browser, connections, pending, found, waiting, asking, isSending, connected, keys) = (nil, nil, [:], [:], [:], [:], [:], [], [], [:])
    }

    func send(_ message: LinkMessage, to only: String? = nil) {
        for id in connections.keys where only == nil || id == only {
            var next = message
            // (settings that were not sent yet still are)
            if next.develop == nil, let before = waiting[id] { next.develop = before.develop; next.goesOn = next.goesOn || before.goesOn }
            if let before = waiting[id] { (next.remote, next.picture) = (next.remote ?? before.remote, next.picture ?? before.picture) }
            waiting[id] = next
            push(id)
        }
    }

    /// Ask a device to do something. In order, and nothing is left out but the steps of a slider that were overtaken.
    func ask(_ ask: LinkAsk, of id: String) {
        guard connections[id] != nil else { return }
        if ask.what == LinkAsk.set, let last = asking[id]?.last, last.what == LinkAsk.set, last.name == ask.name { asking[id]?.removeLast() }
        asking[id, default: []].append(ask)
        push(id)
    }

    // MARK: Connections

    nonisolated static func name(of key: Data) -> Data { Data(("lightcraft" + key.sha1.prefix(8).map { String(format: "%02x", $0) }.joined()).utf8) }

    private func parameters(_ keys: [Data]) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        for key in keys {
            let secret = key.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData
            // (letters and digits: TLS ends the name at the first zero byte, and then the other side does not know it)
            let name = Self.name(of: key)
            let identity = name.withUnsafeBytes { DispatchData(bytes: $0) } as __DispatchData
            sec_protocol_options_add_pre_shared_key(tls.securityProtocolOptions, secret, identity)
        }
        sec_protocol_options_append_tls_ciphersuite(tls.securityProtocolOptions, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        sec_protocol_options_set_max_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        // (a device that sleeps or leaves says nothing: after some 15 seconds it no longer counts as connected)
        tcp.keepaliveInterval = 3
        tcp.keepaliveCount = 3
        return NWParameters(tls: tls, tcp: tcp)
    }

    /// Two simulators on one Mac, whose firewall keeps them from calling each other over the network: `-testLinkPort` is where one listens, and
    /// the other's `-testPeerPort`.
    private static func testPort(_ name: String) -> NWEndpoint.Port? {
        #if DEBUG
            UInt16(exactly: UserDefaults.standard.integer(forKey: name)).flatMap { $0 == 0 ? nil : NWEndpoint.Port(rawValue: $0) }
        #else
            nil
        #endif
    }

    private func listen() {
        let parameters = parameters(Array(keys.values))
        if isAlone { parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any) }
        guard let listener = try? NWListener(using: parameters, on: Self.testPort("testLinkPort") ?? .any) else { return }
        if !isAlone { listener.service = NWListener.Service(name: me, type: Self.service) }
        listener.newConnectionHandler = { [weak self] connection in MainActor.assumeIsolated { self?.begin(connection, to: nil) } }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard case .failed = state else { return }
            MainActor.assumeIsolated { if let self, let listener, self.listener === listener { self.again() } }
        }
        listener.start(queue: .main)
        self.listener = listener
    }

    private func browse() {
        if isAlone { return }
        let browser = NWBrowser(for: .bonjour(type: Self.service, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.found = [:]
                for result in results { if case .service(let name, _, _, _) = result.endpoint, self.keys[name] != nil { self.found[name] = result.endpoint } }
                Self.log.info("near: \(self.found.keys.sorted().joined(separator: " "), privacy: .public)")
                self.connect()
            }
        }
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            guard case .failed = state else { return }
            MainActor.assumeIsolated { if let self, let browser, self.browser === browser { self.again() } }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    /// iPadOS takes sockets away while the app is in the background.
    private func again() {
        let keys = keys
        stop()
        self.keys = keys
        Task {
            try? await Task.sleep(for: .seconds(3))
            guard listener == nil, !self.keys.isEmpty else { return }
            listen()
            browse()
        }
    }

    /// The one with the smaller id calls, so that there is one connection.
    private func connect() {
        for (id, endpoint) in found where me < id && connections[id] == nil {
            guard let key = keys[id] else { continue }
            begin(NWConnection(to: Self.testPort("testPeerPort").map { .hostPort(host: "127.0.0.1", port: $0) } ?? endpoint, using: parameters([key])), to: id)
        }
    }

    private func begin(_ connection: NWConnection, to id: String?) {
        if let id { connections[id] = connection } else { pending[ObjectIdentifier(connection)] = connection }
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            MainActor.assumeIsolated {
                guard let self, let connection else { return }
                Self.log.info("\(id ?? "caller", privacy: .public): \(String(describing: state), privacy: .public)")
                switch state {
                case .ready:
                    // (who is calling comes first: `changed` may send at once)
                    if let id { self.write(Data(self.me.utf8), connection); self.connected.insert(id) }
                    self.read(connection, id)
                case .failed, .cancelled: self.end(connection)
                case .waiting: if id != nil { connection.cancel() }
                default: break
                }
            }
        }
        connection.start(queue: .main)
        // (a call that is not answered would wait for ever)
        Task { [weak self, weak connection] in
            try? await Task.sleep(for: .seconds(10))
            if let connection, connection.state != .ready { self?.end(connection) }
        }
    }

    private func end(_ connection: NWConnection) {
        connection.cancel()
        pending[ObjectIdentifier(connection)] = nil
        guard let id = connections.first(where: { $0.value === connection })?.key else { return }
        connections[id] = nil
        connected.remove(id)
        isSending.remove(id)
        (waiting[id], asking[id]) = (nil, nil)
        Task {
            try? await Task.sleep(for: .seconds(2))
            if listener != nil { connect() }
        }
    }

    // MARK: Messages: four bytes of length, then the message

    private func write(_ data: Data, _ connection: NWConnection, _ done: @escaping @MainActor () -> Void = {}) {
        let length = withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) }
        connection.send(content: length + data, completion: .contentProcessed { [weak self, weak connection] error in
            MainActor.assumeIsolated { if error != nil { if let connection { self?.end(connection) } } else { done() } }
        })
    }

    private func push(_ id: String) {
        guard !isSending.contains(id), connected.contains(id), let connection = connections[id],
            let message = asking.removeValue(forKey: id).map({ LinkMessage(asks: $0) }) ?? waiting.removeValue(forKey: id), let data = try? JSONEncoder().encode(message)
        else { return }
        isSending.insert(id)
        write(data, connection) { [weak self] in
            self?.isSending.remove(id)
            self?.push(id)
        }
    }

    private func read(_ connection: NWConnection, _ id: String?) {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] head, _, _, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard let head, head.count == 4, error == nil else { return self.end(connection) }
                let length = head.reduce(0) { $0 << 8 | Int($1) }
                guard 1...Self.largest ~= length else { return self.end(connection) }
                connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, _, error in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        guard let data, data.count == length, error == nil else { return self.end(connection) }
                        self.take(data, connection, id)
                    }
                }
            }
        }
    }

    private func take(_ data: Data, _ connection: NWConnection, _ id: String?) {
        var id = id
        if let id {
            if let message = try? JSONDecoder().decode(LinkMessage.self, from: data) { received(id, message) }
        } else {
            let name = String(decoding: data, as: UTF8.self)
            guard keys[name] != nil else { return end(connection) }
            pending[ObjectIdentifier(connection)] = nil
            connections[name]?.cancel()
            connections[name] = connection
            connected.insert(name)
            id = name
            changed()
        }
        read(connection, id)
    }

    nonisolated deinit {}
}
