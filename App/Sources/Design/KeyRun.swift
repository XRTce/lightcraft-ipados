import SwiftUI

/// Presses of an arrow key that follow each other quickly are one drag, so they are one undo step.
@MainActor final class KeyRun {
    /// Returns when the person has stopped pressing.
    private let pause: @Sendable () async -> Void
    private var waiting: Task<Void, Never>?
    private var ended: (() -> Void)?

    init(pause: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: .milliseconds(500)) }) { self.pause = pause }

    var isOn: Bool { ended != nil }

    /// Before the change a press makes. `began` is called for the first press of a run, `ended` once after its last.
    func press(began: () -> Void, ended: @escaping () -> Void) {
        if !isOn { began() }
        self.ended = ended
        waiting?.cancel()
        waiting = Task { [weak self, pause] in
            await pause()
            if !Task.isCancelled { self?.end() }
        }
    }

    /// Now, because something else begins or the control goes away.
    func end() {
        waiting?.cancel()
        waiting = nil
        let ended = ended
        self.ended = nil
        ended?()
    }

    nonisolated deinit {}
}
