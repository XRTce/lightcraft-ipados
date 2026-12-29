import SwiftUI

/// Keys in the desktop app's spelling: `Cmd+Shift+D`, `Alt+0`, `Left`, `[`.
nonisolated struct Keys: Hashable, Sendable {
    let key: KeyEquivalent
    let modifiers: EventModifiers

    /// `nil` for keys an iPad keyboard shortcut cannot name (F1, F11).
    init?(_ text: String) {
        var parts = text.split(separator: "+", omittingEmptySubsequences: true).map(String.init)
        guard let last = parts.popLast() else { return nil }
        var modifiers: EventModifiers = []
        for part in parts {
            switch part {
            case "Cmd": modifiers.insert(.command)
            case "Shift": modifiers.insert(.shift)
            case "Alt": modifiers.insert(.option)
            case "Ctrl": modifiers.insert(.control)
            default: return nil
            }
        }
        switch last {
        case "Left": key = .leftArrow
        case "Right": key = .rightArrow
        case "Up": key = .upArrow
        case "Down": key = .downArrow
        case "Enter": key = .return
        case "Escape": key = .escape
        case "Delete": key = .delete
        case "Space": key = .space
        case "Tab": key = .tab
        case "Home": key = .home
        case "End": key = .end
        case "Plus": key = "+"
        default:
            guard last.count == 1, let character = last.lowercased().first else { return nil }
            key = KeyEquivalent(character)
        }
        self.modifiers = modifiers
    }

    var shortcut: KeyboardShortcut { KeyboardShortcut(key, modifiers: modifiers) }
    /// A letter, digit or sign that a text field wants for itself.
    var types: Bool { modifiers.isDisjoint(with: [.command, .control]) }

    static func == (a: Self, b: Self) -> Bool { a.key.character == b.key.character && a.modifiers == b.modifiers }
    func hash(into hasher: inout Hasher) { hasher.combine(key.character); hasher.combine(modifiers.rawValue) }

    /// As it is printed in menus: ⌘⇧D.
    static func symbols(_ text: String) -> String {
        text.split(separator: "+").map {
            switch $0 {
            case "Cmd": "⌘"
            case "Shift": "⇧"
            case "Alt": "⌥"
            case "Ctrl": "⌃"
            case "Left": "←"
            case "Right": "→"
            case "Up": "↑"
            case "Down": "↓"
            case "Enter": "⏎"
            case "Escape": "esc"
            case "Delete": "⌫"
            case "Space": String(localized: "Space")
            case "Tab": "⇥"
            case "Plus": "+"
            default: String($0)
            }
        }
        .joined()
    }
}
