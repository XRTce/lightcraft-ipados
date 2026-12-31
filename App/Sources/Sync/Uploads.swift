import Foundation
import Observation

/// Files on their way to a server. iPadOS sends them, also while the app is closed, and starts the app again for the answers.
@Observable
final class Uploads {
    let folder: URL
    /// iPadOS waits for this to be called once the answers are dealt with.
    static var whenDone: (() -> Void)?

    /// The photo's id on the server, or why there is none.
    @ObservationIgnored var ended: (_ id: String, Result<String, any Error>) -> Void = { _, _ in }
    /// All answers that came while the app was closed have been told.
    @ObservationIgnored var settled: () async -> Void = {}
    private(set) var parts: [String: Double] = [:]
    private var running: [String: URLSessionTask] = [:]
    @ObservationIgnored private let session: URLSession

    init(name: String = "uploads") {
        folder = .applicationSupportDirectory.appending(path: "Outbox/Bodies-\(name)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let settings = URLSessionConfiguration.background(withIdentifier: "io.github.xrtce.lightcraft.\(name)")
        settings.httpMaximumConnectionsPerHost = 3
        settings.sessionSendsLaunchEvents = true
        settings.httpShouldSetCookies = false
        settings.timeoutIntervalForResource = 7 * 24 * 3600
        let listener = Listener()
        session = URLSession(configuration: settings, delegate: listener, delegateQueue: .main)
        listener.owner = self
    }

    /// What iPadOS still sends from before the app was started. Bodies nothing belongs to are taken away.
    func resume() async -> Set<String> {
        for task in await session.allTasks where task.state != .completed {
            if let id = task.taskDescription { running[id] = task }
        }
        let kept = Set(running.keys.map(Self.fileName))
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where !kept.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
        return Set(running.keys)
    }

    func body(for id: String) -> URL { folder.appending(path: Self.fileName(id)) }
    private nonisolated static func fileName(_ id: String) -> String { id.replacing(":", with: "-") }

    var count: Int { running.count }
    func count(_ prefix: String) -> Int { running.keys.count { $0.hasPrefix(prefix) } }
    func isRunning(_ id: String) -> Bool { running[id] != nil }

    /// `isFirst`: before the many that wait already.
    func send(_ id: String, _ upload: Immich.Upload, onlyWiFi: Bool, isFirst: Bool = false) {
        if isClosed { return }
        var request = upload.request
        request.allowsExpensiveNetworkAccess = !onlyWiFi
        request.allowsCellularAccess = !onlyWiFi
        let task = session.uploadTask(with: request, fromFile: upload.body)
        task.taskDescription = id
        if isFirst { task.priority = URLSessionTask.highPriority }
        running[id] = task
        parts[id] = 0
        task.resume()
    }

    /// Before the many that wait already.
    func hurry(_ id: String) { running[id]?.priority = URLSessionTask.highPriority }

    func cancel(where isWanted: (String) -> Bool) {
        for (id, task) in running where isWanted(id) {
            running[id] = nil
            task.cancel()
            finish(id)
        }
    }

    private var isClosed = false

    #if DEBUG
    /// As when the app is closed.
    func close() {
        isClosed = true
        session.finishTasksAndInvalidate()
    }
    #endif

    private func finish(_ id: String) {
        parts[id] = nil
        try? FileManager.default.removeItem(at: body(for: id))
    }

    private func end(_ task: URLSessionTask, _ data: Data, _ error: (any Error)?) {
        guard let id = task.taskDescription, running[id] == nil || running[id] == task else { return }
        // (stopped here: whoever did it knows)
        let isStopped = running.removeValue(forKey: id) == nil && (error as? URLError)?.code == .cancelled
        finish(id)
        if isStopped { return }
        ended(id, Result {
            if let error { throw ImmichError.unreachable(error.localizedDescription) }
            return try Immich.uploaded(data, (task.response as? HTTPURLResponse)?.statusCode ?? 0)
        })
    }

    /// Called on the main queue, as the session was told.
    private final class Listener: NSObject, URLSessionDataDelegate {
        weak var owner: Uploads?
        var answers: [Int: Data] = [:]

        nonisolated func urlSession(_: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let id = dataTask.taskIdentifier
            MainActor.assumeIsolated { answers[id, default: Data()] += data }
        }

        nonisolated func urlSession(_: URLSession, task: URLSessionTask, didSendBodyData _: Int64, totalBytesSent sent: Int64, totalBytesExpectedToSend all: Int64) {
            guard let id = task.taskDescription, all > 0 else { return }
            MainActor.assumeIsolated { if owner?.running[id] != nil { owner?.parts[id] = Double(sent) / Double(all) } }
        }

        nonisolated func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            nonisolated(unsafe) let task = task
            MainActor.assumeIsolated { owner?.end(task, answers.removeValue(forKey: task.taskIdentifier) ?? Data(), error) }
        }

        /// The key goes to no other server.
        nonisolated func urlSession(_: URLSession, task: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(task.originalRequest?.url?.host() == request.url?.host() && task.originalRequest?.url?.scheme == request.url?.scheme ? request : nil)
        }

        nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession _: URLSession) {
            MainActor.assumeIsolated {
                let owner = owner
                Task {
                    await owner?.settled()
                    Uploads.whenDone?()
                    Uploads.whenDone = nil
                }
            }
        }

        nonisolated deinit {}
    }

    nonisolated deinit {}
}
