import Foundation

/// The commands of one tool's drags, one after the other. While the engine works, only the newest step of a drag waits.
final class LiveEdit {
    private enum Step { case begin, end, call(() -> Call?, isStep: Bool), then(() -> Void) }
    private let library: LibraryModel
    private var steps: [Step] = []
    private var working: Task<Void, Never>?

    init(library: LibraryModel) { self.library = library }

    /// All commands from here to ``end()`` make one undo step.
    func begin() { add(.begin) }
    func end() { add(.end) }
    /// A command that must not be skipped.
    func run(_ call: Call) { add(.call({ call }, isStep: false)) }
    /// Where the drag is now, asked when the engine is ready for it. A step the engine refuses (a crop off the photo) is
    /// the drag's limit, not a failure.
    func step(_ call: @escaping () -> Call?) {
        if case .call(_, isStep: true) = steps.last { steps.removeLast() }
        add(.call(call, isStep: true))
    }
    /// After all before it.
    func then(_ work: @escaping () -> Void) { add(.then(work)) }

    private func add(_ step: Step) {
        steps.append(step)
        guard working == nil else { return }
        working = Task {
            while !steps.isEmpty { await take(steps.removeFirst()) }
            working = nil
        }
    }

    private func take(_ step: Step) async {
        switch step {
        case .begin: await library.beginDrag().value
        case .end: await library.endDrag().value
        case .then(let work): work()
        case .call(let make, let isStep):
            guard let call = make() else { return }
            if isStep { _ = try? await library.engine?.run(call) } else { await library.run(call).value }
        }
    }

    nonisolated deinit {}
}
