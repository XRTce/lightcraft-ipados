import Observation
import UIKit

/// Whether a text field has the keyboard: then letters are text, and Copy, Paste and Undo are the field's.
@Observable
final class Typing {
    static let shared = Typing()
    private(set) var isActive = false

    private init() {
        let center = NotificationCenter.default
        for name in [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { Typing.shared.isActive = true } }
        }
        for name in [UITextField.textDidEndEditingNotification, UITextView.textDidEndEditingNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { Typing.shared.isActive = false } }
        }
    }

    /// Gives an editing command to the text field in use. `false`: there is none.
    func take(_ action: Selector) -> Bool {
        isActive && UIApplication.shared.sendAction(action, to: nil, from: nil, for: nil)
    }

    nonisolated deinit {}
}
