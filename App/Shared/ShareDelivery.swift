import Foundation
import Observation

/// Takes what was shared into the inbox, one file at a time: a share window that uses much memory is ended by iPadOS.
@Observable
final class ShareDelivery {
    enum State: Equatable { case copying(Int), waiting(Int), failed(String) }

    private(set) var state = State.copying(0)
    /// What did not arrive, in words.
    private(set) var problems: [String] = []
    let total: Int
    private let providers: [NSItemProvider]
    private let inbox: ShareInbox?
    @ObservationIgnored private var work: Task<Void, Never>?

    init(_ providers: [NSItemProvider], inbox: ShareInbox?) {
        self.providers = providers
        self.inbox = inbox
        total = providers.count
    }

    func start() async {
        guard work == nil else { return }
        let task = Task { await copy() }
        work = task
        await task.value
    }

    func cancel() { work?.cancel() }

    private func copy() async {
        guard let inbox else {
            state = .failed(String(localized: "This copy of LightCraft was signed without the storage that sharing needs. Drag the photos into LightCraft, or import them there from Photos or Files."))
            return
        }
        var folder: URL?
        do {
            let new = try inbox.begin()
            folder = new
            problems = try await DroppedFiles.copy(providers, into: new) { state = .copying($0) }
            try Task.checkCancellation()
            guard problems.count < total else { throw Problem(problems.prefix(5).joined(separator: "\n")) }
            try inbox.finish(new)
            state = .waiting(total - problems.count)
        } catch {
            if let folder { try? FileManager.default.removeItem(at: folder) }
            state = .failed(error.localizedDescription)
        }
    }

    nonisolated deinit {}
}
