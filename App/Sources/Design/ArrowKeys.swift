import SwiftUI

/// Gives a touched control the arrow keys, for fine steps after a drag. SwiftUI's own focus follows only the Tab key; a
/// control that is touched does not get it dependably. Escape gives the keys back.
struct ArrowKeys: UIViewRepresentable {
    /// Set to take the keys; the system clears it when something else takes them.
    @Binding var isOn: Bool
    var deletes = false
    /// `false`: Escape is for the view around it.
    var leaves = true
    let onPress: (_ key: KeyEquivalent, _ large: Bool) -> Void

    func makeUIView(context: Context) -> KeyView { KeyView() }

    func updateUIView(_ view: KeyView, context: Context) {
        view.onPress = onPress
        view.deletes = deletes
        view.leaves = leaves
        let taken = $isOn
        view.onEnd = { taken.wrappedValue = false }
        guard isOn != view.isFirstResponder else { return }
        // (not while SwiftUI updates its views)
        let isOn = isOn
        Task {
            // (refused while its window is not there yet: then it is off, and can be asked for again)
            if !isOn { view.resignFirstResponder() } else if !view.becomeFirstResponder() { view.onEnd() }
        }
    }

    /// A control in the front window has the arrow keys. Views around it that use them too ask this first: SwiftUI offers them
    /// a key before it reaches the control.
    static var areTaken: Bool { KeyView.current?.window?.isKeyWindow == true }

    final class KeyView: UIView {
        fileprivate static weak var current: KeyView?
        var onPress: (KeyEquivalent, Bool) -> Void = { _, _ in }
        var onEnd: () -> Void = {}
        var deletes = false
        var leaves = true
        private static let arrows: [(input: String, key: KeyEquivalent)] = [
            (UIKeyCommand.inputUpArrow, .upArrow), (UIKeyCommand.inputDownArrow, .downArrow), (UIKeyCommand.inputLeftArrow, .leftArrow),
            (UIKeyCommand.inputRightArrow, .rightArrow),
        ]
        private static let backspace = "\u{8}"

        override var canBecomeFirstResponder: Bool { true }

        override func becomeFirstResponder() -> Bool {
            let became = super.becomeFirstResponder()
            if became { Self.current = self }
            return became
        }

        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned {
                if Self.current === self { Self.current = nil }
                Task { onEnd() }
            }
            return resigned
        }

        override var keyCommands: [UIKeyCommand]? {
            var commands = Self.arrows.flatMap { arrow in
                [[], UIKeyModifierFlags.shift].map { UIKeyCommand(input: arrow.input, modifierFlags: $0, action: #selector(press)) }
            }
            if leaves { commands.append(UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(leave))) }
            if deletes {
                commands += [Self.backspace, UIKeyCommand.inputDelete].map { UIKeyCommand(input: $0, modifierFlags: [], action: #selector(press)) }
            }
            // (or the panel scrolls)
            for command in commands { command.wantsPriorityOverSystemBehavior = true }
            return commands
        }

        @objc private func press(_ command: UIKeyCommand) {
            let key = Self.arrows.first { $0.input == command.input }?.key ?? .delete
            onPress(key, command.modifierFlags.contains(.shift))
        }

        @objc private func leave() { _ = resignFirstResponder() }

        nonisolated deinit {}
    }
}
