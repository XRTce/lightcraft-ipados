import SwiftUI

/// The iPad's menu bar. Its items come from ``Shortcut``, for the window in use.
struct AppMenus: Commands {
    let library: LibraryModel
    @FocusedValue(\.router) private var focused
    private var router: Router? { focused ?? FrontWindow.shared.router }

    // (in two parts: ten are the most for the builder of Xcode 26)
    var body: some Commands {
        fileAndEdit
        photosAndTools
    }

    @CommandsBuilder private var fileAndEdit: some Commands {
        CommandGroup(replacing: .newItem) { MenuItems(.file, router, library) }
        CommandGroup(replacing: .printItem) {}
        CommandGroup(replacing: .importExport) {}
        CommandGroup(replacing: .saveItem) {}
        CommandGroup(replacing: .appSettings) { MenuItems(.app, router, library) }
        CommandGroup(replacing: .undoRedo) { MenuItems(.edit, router, library, in: 0..<2) }
        CommandGroup(replacing: .pasteboard) {
            Button("Cut Text") { _ = Typing.shared.take(#selector(UIResponderStandardEditActions.cut(_:))) }
                .keyboardShortcut("x")
                .disabled(!Typing.shared.isActive)
            MenuItems(.edit, router, library, in: 2..<Int.max)
        }
        CommandGroup(replacing: .textEditing) {}
    }

    @CommandsBuilder private var photosAndTools: some Commands {
        CommandMenu("Photo") {
            MenuItems(.photo, router, library)
            Divider()
            MenuItems(.rating, router, library)
        }
        CommandGroup(replacing: .sidebar) { MenuItems(.view, router, library) }
        CommandMenu("Go") {
            MenuItems(.go, router, library)
            Divider()
            AlbumItems(albums: library.albums) { id in router?.act(.source(.album(id)), library) }.disabled(router?.canLeave != true)
        }
        CommandMenu("Tools") { MenuItems(.tools, router, library) }
        CommandGroup(replacing: .help) { MenuItems(.help, router, library) }
    }
}

private struct MenuItems: View {
    private let items: [Shortcut]
    private let router: Router?
    private let library: LibraryModel

    init(_ place: MenuPlace, _ router: Router?, _ library: LibraryModel, in range: Range<Int> = 0..<Int.max) {
        let all = Shortcut.items(in: place)
        items = Array(all[range.clamped(to: 0..<all.count)])
        self.router = router
        self.library = library
    }

    /// Items one after another that belong in the same menu within this one.
    private struct Block: Identifiable { let id: String; let menu: Int?; var items: [Shortcut] }
    private var blocks: [Block] {
        items.reduce(into: []) { blocks, item in
            let menu = Shortcut.submenus.firstIndex { $0.ids.contains(item.id) }
            if menu != nil, let at = blocks.indices.last, blocks[at].menu == menu { blocks[at].items.append(item) } else {
                blocks.append(Block(id: item.id, menu: menu, items: [item]))
            }
        }
    }

    var body: some View {
        ForEach(blocks) { block in
            if Shortcut.startsGroup.contains(block.id) { Divider() }
            if let menu = block.menu {
                Menu(Shortcut.submenus[menu].title, systemImage: Shortcut.submenus[menu].symbol) { ForEach(block.items, id: \.id, content: button) }
            } else if let item = block.items.first {
                button(item)
            }
        }
    }

    private func button(_ item: Shortcut) -> some View {
        let isOn = router?.allows(item, library) ?? false
        // (the arrows belong to the view: a menu takes them from a slider or curve that has them)
        let hasKey = isOn && item.id != Shortcut.find && !item.isArrow
        return Button { router?.run(item, library) } label: { title(item) }
            // (two commands can have one key, in different places: only the one that makes sense gets it)
            .keyboardShortcut(hasKey ? Keys(item.keys)?.shortcut : nil)
            .disabled(!isOn)
    }

    private func title(_ item: Shortcut) -> Text {
        switch item.id {
        case "edit.undo": library.history.undo.map { Text("Undo \($0)") } ?? Text("Undo")
        case "edit.redo": library.history.redo.map { Text("Redo \($0)") } ?? Text("Redo")
        default: item.title.map { Text($0) } ?? Text(verbatim: "")
        }
    }
}

/// The albums as in the sidebar, folders as menus of their own.
private struct AlbumItems: View {
    let albums: [Album]
    let show: (UInt64) -> Void

    var body: some View {
        ForEach(albums) { album in
            if album.folder {
                Menu(album.name, systemImage: "folder") { AnyView(AlbumItems(albums: album.children, show: show)) }
            } else {
                Button(album.name, systemImage: album.smart == true ? "gearshape" : "rectangle.stack") { show(album.id) }
            }
        }
    }
}

/// Second keys for things the menus have, and Find: iPadOS never gives its key to a menu item of ours.
struct SecondKeys: View {
    let router: Router
    @Environment(LibraryModel.self) private var library

    var body: some View {
        ZStack {
            ForEach(Array((Shortcut.secondKeys + Shortcut.all.filter { $0.id == Shortcut.find }).enumerated()), id: \.offset) { _, item in
                if router.allows(item, library), let keys = Keys(item.keys) {
                    Button(item.id) { router.run(item, library) }.keyboardShortcut(keys.shortcut)
                }
            }
        }
        .invisibleKeys()
    }
}
