import Foundation

/// Talks to the LightCraft app on this Mac through its own `lightcraft-cli mcp`, the way it offers to other programs.
/// One request after the other; an app that was closed is found again with the next one.
nonisolated final class AppDriver: @unchecked Sendable {
    enum Failure: LocalizedError, Equatable {
        case noApp, closed, refused(String)
        var errorDescription: String? {
            switch self {
            case .noApp: String(localized: "LightCraft is not in the Applications folder.")
            case .closed: String(localized: "LightCraft is not open, or does not accept other programs. Turn that on in its Settings, under AI Agents.")
            case .refused(let reason): reason
            }
        }
    }

    let app: URL
    private let arguments: [String]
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
        arguments = port.map { ["mcp", "--connect", "127.0.0.1:\($0)"] } ?? ["mcp", "--when-closed", "error"]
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

    func close() { queue.sync { end() } }

    private func call(_ name: String, _ arguments: JSON) throws -> JSON {
        if process?.isRunning != true { try start() }
        let answer = try ask("tools/call", ["name": .string(name), "arguments": arguments])
        if let message = answer["error"]["message"].string { throw Failure.refused(message) }
        let text = answer["result"]["content"].array.compactMap { $0["text"].string }.first ?? ""
        if answer["result"]["isError"].bool == true {
            // (the app is asked again with the next call, by a new process: this one may have settled on having none)
            let isAway = ["not open", "isn't open", "is closed", "connect", "not running", "accept agents"].contains(where: text.localizedCaseInsensitiveContains)
            if isAway { end() }
            throw isAway ? Failure.closed : Failure.refused(text)
        }
        return (try? JSONDecoder().decode(JSON.self, from: Data(text.utf8))) ?? .string(text)
    }

    private func start() throws {
        end()
        let tool = app.appending(path: "Contents/MacOS/lightcraft-cli")
        guard FileManager.default.isExecutableFile(atPath: tool.path(percentEncoded: false)) else { throw Failure.noApp }
        let (new, stdin, stdout) = (Process(), Pipe(), Pipe())
        new.executableURL = tool
        new.arguments = arguments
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
