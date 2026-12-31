import BackgroundTasks
import UIKit

/// Lets work the person started go on when they leave the app: as a continued task with the system's own progress and
/// stop button where iPadOS grants one, else for the short while every app gets. Work that is cut off pauses with the app
/// and goes on when it is in front again.
final class BackgroundWork {
    private(set) static var running = 0
    /// The engine renders on the CPU meanwhile: iPadOS refuses the GPU to apps in the background.
    static var isWithoutGPU = false

    private var task: BGContinuedProcessingTask?
    private var identifier: String?
    private var grace = UIBackgroundTaskIdentifier.invalid
    private var isDone = false
    private let title: String
    private let cancel: @MainActor () -> Void

    static func run<T>(
        _ title: String, progress: @escaping @MainActor () -> (part: Double, text: String), cancel: @escaping @MainActor () -> Void,
        _ work: () async throws -> T
    ) async throws -> T {
        let keeper = BackgroundWork(title, cancel)
        let ticker = Task {
            while !Task.isCancelled {
                let (part, text) = progress()
                keeper.show(part, text)
                try? await Task.sleep(for: .seconds(1))
            }
        }
        defer { ticker.cancel() }
        do {
            let result = try await work()
            keeper.end(success: true)
            return result
        } catch {
            keeper.end(success: false)
            throw error
        }
    }

    private init(_ title: String, _ cancel: @escaping @MainActor () -> Void) {
        self.title = title
        self.cancel = cancel
        Self.running += 1
        UIApplication.shared.isIdleTimerDisabled = true
        grace = UIApplication.shared.beginBackgroundTask(withName: title) { [weak self] in
            MainActor.assumeIsolated { self?.endGrace() }
        }
        request()
    }

    /// Refused when the installer signed the app under another identifier, and on a busy system. Then `grace` is all.
    private func request() {
        guard let pattern = (Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String])?.first,
            pattern.hasPrefix(Bundle.main.bundleIdentifier ?? "-")
        else { return }
        let id = pattern.replacingOccurrences(of: "*", with: UUID().uuidString)
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] task in
            nonisolated(unsafe) let task = task
            MainActor.assumeIsolated {
                guard let self, !self.isDone, let task = task as? BGContinuedProcessingTask else { return task.setTaskCompleted(success: true) }
                self.attach(task)
            }
        }
        guard registered else { return }
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: "")
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
            identifier = id
        } catch {}
    }

    private func attach(_ task: BGContinuedProcessingTask) {
        self.task = task
        task.progress.totalUnitCount = 1000
        task.expirationHandler = { [weak self] in
            Task { @MainActor in
                guard let self, !self.isDone else { return }
                // (the person pressed stop, or iPadOS needs the resources)
                self.cancel()
            }
        }
    }

    private func show(_ part: Double, _ text: String) {
        guard let task else { return }
        task.progress.completedUnitCount = Int64((part.clamped(to: 0...1) * 1000).rounded())
        task.updateTitle(title, subtitle: text)
    }

    private func end(success: Bool) {
        isDone = true
        Self.running -= 1
        if Self.running == 0 { UIApplication.shared.isIdleTimerDisabled = false }
        if let task { task.setTaskCompleted(success: success) } else if let identifier { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier) }
        task = nil
        endGrace()
    }

    private func endGrace() {
        guard grace != .invalid else { return }
        UIApplication.shared.endBackgroundTask(grace)
        grace = .invalid
    }

    nonisolated deinit {}
}
