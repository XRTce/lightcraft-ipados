import SwiftUI
import Testing

@testable import LightCraftPad

/// The table behind the menu bar. (That it has every key of the desktop app is a test of the bridge.)
struct ShortcutTests {
    @Test func everyKeyOfAnItemCanBePressed() {
        // (iPad shortcuts cannot name function keys: these are in the menu without one)
        let silent = Shortcut.all.filter { $0.work != nil && !$0.keys.isEmpty && Keys($0.keys) == nil }.map(\.keys)
        #expect(Set(silent) == ["F1", "F2", "Cmd+F11"])
    }

    @Test func noKeyMeansTwoThingsInOnePlace() {
        let withKeys = Shortcut.all.filter { $0.scope != nil }.compactMap { item in Keys(item.keys).map { (item, $0) } }
        for (index, (a, keys)) in withKeys.enumerated() {
            for (b, others) in withKeys.dropFirst(index + 1) where keys == others {
                let together = Self.places(a.scope!).intersection(Self.places(b.scope!))
                #expect(together.isEmpty, "\(a.keys): \(a.id) and \(b.id) in \(together)")
            }
        }
    }

    @Test func everyCommandInAMenuWithinAMenuExists() {
        let ids = Set(MenuPlace.allCases.flatMap(Shortcut.items).map(\.id))
        for menu in Shortcut.submenus { #expect(menu.ids.isSubset(of: ids), "\(menu.ids.subtracting(ids))") }
    }

    @Test func aKeyThatIsMissingSaysWhy() {
        for item in Shortcut.all {
            switch item.answer {
            case .none(let why), .system(let why): #expect(!why.isEmpty, "\(item.id)")
            case .item, .key: continue
            }
        }
    }

    @Test func desktopSpelling() throws {
        let keys = try #require(Keys("Cmd+Alt+Shift+E"))
        #expect(keys.key.character == "e" && keys.modifiers == [.command, .option, .shift] && !keys.types)
        #expect(Keys("Shift+A")?.types == true)
        #expect(Keys("F6") == nil && Keys("Hyper+A") == nil)
    }

    /// Where a scope can hold: the grid, or the editor with one of its tools.
    private static func places(_ scope: MenuScope) -> Set<String> {
        let editor: Set<String> = ["edit", "crop", "mask", "remove", "mask with brush"]
        return switch scope {
        case .always, .browsing, .photos, .selection, .several, .undo, .redo, .clipboard: editor.union(["grid"])
        case .grid, .gridSelection, .album: ["grid"]
        case .editor, .photo, .elsewhere: editor
        case .selectionOutside(let tool): editor.union(["grid"]).filter { !$0.hasPrefix(name(tool)) }
        case .inTool(let tool): editor.filter { $0.hasPrefix(name(tool)) }
        case .brushing: ["remove", "mask with brush"]
        }
    }

    private static func name(_ tool: EditTool) -> String {
        switch tool {
        case .crop: "crop"
        case .mask: "mask"
        case .remove: "remove"
        default: "edit"
        }
    }
}
