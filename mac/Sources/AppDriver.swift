import AppKit

/// Talks to the LightCraft app on this Mac through its own `lightcraft-cli mcp`, the way it offers to other programs.
/// One request after the other; an app that was closed is found again with the next one.
nonisolated final class AppDriver: @unchecked Sendable {
    enum Failure: LocalizedError, Equatable {
        case noApp, closed, refused(String)
        var errorDescription: String? {
            switch self {
            case .noApp: String(localized: "LightCraft is not in the Applications folder.")
            case .closed: String(localized: "LightCraft was not opened for syncing.")
            case .refused(let reason): reason
            }
        }
    }

    let app: URL
    /// An app that was opened with ``openForSyncing()`` listens here, on this Mac only.
    private let fixedPort: Int?
    private var port: Int? { fixedPort ?? UserDefaults.standard.object(forKey: "controlPort") as? Int }
    // Everything below only on this queue.
    private let queue = DispatchQueue(label: "lightcraft-cli", qos: .userInitiated)
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var rest = Data()
    private var number = 0

    /// `port`: of an app that was started with `--control`, for tests.
    init(app: URL = URL(filePath: "/Applications/LightCraft.app"), port: Int? = nil) {
        self.app = app
        fixedPort = port
        signal(SIGPIPE, SIG_IGN)
    }

    var version: String { Bundle(url: app)?.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }

    /// A command of LightCraft.
    @discardableResult
    func run(_ command: String, _ parameters: JSON = [:]) async throws -> JSON { try await tool("command_run", ["id": .string(command), "params": parameters]) }

    /// Several, with nothing between them. Each result, or `nil` for one that failed.
    func batch(_ steps: [(String, JSON)], stops: Bool = false) async throws -> [JSON?] {
        let all = steps.map { ["id": .string($0.0), "params": $0.1] as JSON }
        let answer = try await tool("command_batch", ["steps": .array(all), "stop_on_error": .bool(stops)])
        return answer["results"].array.map { $0["ok"].bool == true ? $0["result"] : nil }
    }

    func tool(_ name: String, _ arguments: JSON = [:]) async throws -> JSON {
        try await withCheckedThrowingContinuation { done in
            queue.async { done.resume(with: Result { try self.call(name, arguments) }) }
        }
    }

    /// The photo in use as it looks now, a JPEG.
    func picture(pixels: Int) async throws -> Data? {
        try await withCheckedThrowingContinuation { done in
            queue.async {
                done.resume(with: Result { try self.content("render_preview", ["max_side": JSON(pixels), "format": "jpeg"]).lazy.compactMap { $0["data"].string }.first.flatMap { Data(base64Encoded: $0) } })
            }
        }
    }

    func close() { queue.sync { end() } }

    private var running: [NSRunningApplication] { Bundle(url: app)?.bundleIdentifier.map(NSRunningApplication.runningApplications(withBundleIdentifier:)) ?? [] }
    var isRunning: Bool { !running.isEmpty }

    /// Opens LightCraft so that this program can talk to it, the way its own tool asks for. One that is open is quit first, as with
    /// its menu. The person asked for this: until it is quit, any program on this Mac could talk to it.
    func openForSyncing() async throws {
        for app in running { app.terminate() }
        for _ in 0..<100 where isRunning { try await Task.sleep(for: .milliseconds(200)) }
        // (it asks something, such as whether to stop an export)
        if isRunning { throw Failure.refused(String(localized: "LightCraft is still open. Quit it, then try again.")) }
        let port = try Self.freePort(), how = NSWorkspace.OpenConfiguration()
        how.arguments = ["--control", "\(port)"]
        UserDefaults.standard.set(port, forKey: "controlPort")
        _ = try await NSWorkspace.shared.openApplication(at: app, configuration: how)
        close()
        for _ in 0..<100 { if (try? await run("library.info")) != nil { return }; try await Task.sleep(for: .milliseconds(200)) }
        throw Failure.closed
    }

    private static func address(_ port: Int) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        return address
    }
    private static func with<T>(_ address: inout sockaddr_in, _ body: (UnsafeMutablePointer<sockaddr>) -> T) -> T {
        withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1, body) }
    }

    static func freePort() throws -> Int {
        let end = socket(AF_INET, SOCK_STREAM, 0)
        defer { Darwin.close(end) }
        var address = address(0), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard with(&address, { bind(end, $0, size) }) == 0, with(&address, { getsockname(end, $0, &size) }) == 0 else { throw Failure.closed }
        return Int(in_port_t(bigEndian: address.sin_port))
    }

    static func answers(_ port: Int) -> Bool {
        let end = socket(AF_INET, SOCK_STREAM, 0)
        defer { Darwin.close(end) }
        var address = address(port)
        return with(&address) { connect(end, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } == 0
    }

    private func call(_ name: String, _ arguments: JSON) throws -> JSON {
        let text = Self.text(try content(name, arguments))
        return (try? JSONDecoder().decode(JSON.self, from: Data(text.utf8))) ?? .string(text)
    }
    private static func text(_ content: [JSON]) -> String { content.compactMap { $0["text"].string }.first ?? "" }

    /// What a tool answers: texts and pictures.
    private func content(_ name: String, _ arguments: JSON) throws -> [JSON] {
        if process?.isRunning != true { try start() }
        let answer = try ask("tools/call", ["name": .string(name), "arguments": arguments])
        if let message = answer["error"]["message"].string { throw Failure.refused(message) }
        let content = answer["result"]["content"].array, text = Self.text(content)
        if answer["result"]["isError"].bool == true {
            // (the app is asked again with the next call, by a new process: this one may have settled on having none)
            let isAway = ["not open", "isn't open", "is closed", "connect", "not running", "accept agents"].contains(where: text.localizedCaseInsensitiveContains)
            if isAway { end() }
            throw isAway ? Failure.closed : Failure.refused(text)
        }
        return content
    }

    private func start() throws {
        end()
        let tool = app.appending(path: "Contents/MacOS/lightcraft-cli")
        guard FileManager.default.isExecutableFile(atPath: tool.path(percentEncoded: false)) else { throw Failure.noApp }
        let (new, stdin, stdout) = (Process(), Pipe(), Pipe())
        new.executableURL = tool
        // (without a port: LightCraft may accept other programs by itself one day, and says so)
        new.arguments = port.flatMap { fixedPort != nil || Self.answers($0) ? ["mcp", "--connect", "127.0.0.1:\($0)"] : nil } ?? ["mcp", "--when-closed", "error"]
        (new.standardInput, new.standardOutput, new.standardError) = (stdin, stdout, FileHandle.nullDevice)
        try new.run()
        (process, input, output, rest) = (new, stdin.fileHandleForWriting, stdout.fileHandleForReading, Data())
        _ = try ask("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "LightCraft Link", "version": "1"]])
        try write(["jsonrpc": "2.0", "method": "notifications/initialized"])
    }

    private func end() {
        try? input?.close()
        if process?.isRunning == true { process?.terminate() }
        (process, input, output) = (nil, nil, nil)
    }

    private func write(_ message: JSON) throws {
        do { try input?.write(contentsOf: JSONEncoder().encode(message) + Data("\n".utf8)) } catch { end(); throw Failure.closed }
    }

    private func ask(_ method: String, _ parameters: JSON) throws -> JSON {
        number += 1
        try write(["jsonrpc": "2.0", "id": JSON(number), "method": .string(method), "params": parameters])
        while true {
            guard let line = readLine(), let answer = try? JSONDecoder().decode(JSON.self, from: line) else { end(); throw Failure.closed }
            if answer["id"].double == Double(number) { return answer }
        }
    }

    /// `nil`: the program ended, or says nothing for longer than the app may take.
    private func readLine() -> Data? {
        while true {
            if let end = rest.firstIndex(of: 10) {
                defer { rest = Data(rest[(end + 1)...]) }
                return Data(rest[..<end])
            }
            guard let output else { return nil }
            var waiting = pollfd(fd: output.fileDescriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&waiting, 1, 70_000) > 0 else { return nil }
            let new = output.availableData
            if new.isEmpty { return nil }
            rest += new
        }
    }
}
