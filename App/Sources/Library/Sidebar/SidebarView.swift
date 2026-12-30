import SwiftUI

/// Where photos come from: all photos, albums, folders. Photos can be dropped on albums, albums into folders.
struct SidebarView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(Router.self) private var router
    @State private var naming: Naming?
    @State private var name = ""
    @State private var smart: SmartAlbumEditor.Draft?
    @State private var removing: LibraryFolder?
    @State private var open: Set<UInt64> = []
    @State private var moving: FilesToMove?
    @State private var work = FileWork()

    /// What a name is being typed for.
    private enum Naming {
        case album(in: UInt64?), folder(in: UInt64?), rename(Album), renameOnDisk(LibraryFolder)
    }

    private var shown: Binding<SidebarChoice?> {
        Binding {
            // (a narrow window goes on to the photos when a row becomes the chosen one, so none is while the sidebar is all there is)
            if router.isCompact, router.column == .sidebar { return nil }
            return router.place == .photos ? PhotoSource(library.state).map(SidebarChoice.source) : .place(router.place)
        } set: {
            switch $0 {
            case .source(let source):
                router.path = []
                router.place = .photos
                if source != PhotoSource(library.state) { library.run(.show(source)) }
            case .place(let place): router.show(place)
            case nil: break
            }
        }
    }

    var body: some View {
        List(selection: shown) {
            SidebarPlaces()
            Section {
                row(.all, "All Photos", "photo.on.rectangle.angled")
                row(.recentlyAdded, "Recently Added", "clock")
                row(.picks, "Picks", "flag")
                row(.missing, "Originals Not Found", "questionmark.folder")
                row(.recentlyDeleted, "Recently Deleted", "trash")
                    .dropDestination(for: LibraryDrag.self) { dropped, _ in
                        let ids = dropped.flatMap(\.photos)
                        if !ids.isEmpty { library.perform([.delete(ids)]) }
                        return !ids.isEmpty
                    }
            }
            Section {
                ForEach(library.albums) { AlbumRow(album: $0, parent: nil, open: $open, act: act) }
            } header: {
                albumsHeader
            }
            let folders = library.folders.shortened
            if !folders.isEmpty {
                Section { ForEach(folders) { FolderRow(folder: $0, act: act) } } header: { Text("Folders").foregroundStyle(Design.quiet) }
            }
        }
        .navigationTitle("LightCraft")
        .onChange(of: router.request, initial: true) {
            if router.take(.newAlbum) { act(.newAlbum(nil)) }
            if router.take(.newFolder) { act(.newFolder(nil)) }
            if router.take(.newSmartAlbum) { smart = .init(parent: nil, rules: library.state.filter) }
        }
        .alert(namingTitle, isPresented: Binding { naming != nil } set: { if !$0 { naming = nil } }) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("OK", action: finishNaming).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .sheet(item: $smart) { SmartAlbumEditor(draft: $0) }
        .sheet(item: $moving) { FolderChooser(moving: $0) }
        .safeAreaInset(edge: .bottom) { FileWorkBar(work: work) }
        .confirmationDialog(
            "Remove the Folder's Photos from the Library?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, titleVisibility: .visible,
            presenting: removing
        ) { folder in
            Button("Move ^[\(folder.count) Photo](inflect: true) to Recently Deleted", role: .destructive) { library.run(.removeFolder(folder.path)) }
        } message: { _ in
            Text("The files stay where they are.")
        }
        .onChange(of: PhotoSource(library.state), initial: true) { _, source in reveal(source) }
    }

    private func row(_ source: PhotoSource, _ title: LocalizedStringKey, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).tag(SidebarChoice.source(source))
    }

    private var albumsHeader: some View {
        HStack {
            Text("Albums").foregroundStyle(Design.quiet)
            Spacer()
            Menu {
                Button("New Album", systemImage: "rectangle.stack.badge.plus") { act(.newAlbum(nil)) }
                Button("New Smart Album…", systemImage: "gearshape") { act(.newSmart(nil)) }
                Button("New Folder", systemImage: "folder.badge.plus") { act(.newFolder(nil)) }
                Divider()
                Button("Sort by Name", systemImage: "textformat") { library.run(.sortAlbums(in: nil)) }
            } label: {
                Image(systemName: "plus").frame(width: Design.row, height: Design.row).contentShape(.rect)
            }
            .accessibilityLabel("Add Album")
            .accessibilityIdentifier("add-album")
        }
    }

    /// Open the folders around the album on screen.
    private func reveal(_ source: PhotoSource?) {
        guard case .album(let id) = source else { return }
        var parent = library.albums.parent(of: id)
        while let folder = parent {
            open.insert(folder)
            parent = library.albums.parent(of: folder)
        }
    }

    // MARK: What rows ask for

    enum Action {
        case newAlbum(UInt64?), newFolder(UInt64?), newSmart(UInt64?), rename(Album), editRules(Album)
        case renameOnDisk(LibraryFolder), remove(LibraryFolder), moveOnDisk(LibraryFolder), metadata(LibraryFolder, save: Bool)
    }

    private func act(_ action: Action) {
        switch action {
        case .newAlbum(let parent): ask(.album(in: parent), "")
        case .newFolder(let parent): ask(.folder(in: parent), "")
        case .rename(let album): ask(.rename(album), album.name)
        case .renameOnDisk(let folder): ask(.renameOnDisk(folder), folder.name)
        case .newSmart(let parent): smart = .init(parent: parent)
        case .editRules(let album): smart = .init(album: album.id, name: album.name, rules: album.rules ?? .object([:]))
        case .remove(let folder): removing = folder
        case .moveOnDisk(let folder): moving = .folder(folder)
        case .metadata(let folder, let save): work.folderMetadata(folder.path, save: save, in: library)
        }
    }

    private func ask(_ naming: Naming, _ name: String) {
        self.name = name
        self.naming = naming
    }

    private var namingTitle: LocalizedStringKey {
        switch naming {
        case .album: "New Album"
        case .folder: "New Folder"
        case .rename: "Rename Album"
        case .renameOnDisk: "Rename Folder on Disk"
        case nil: ""
        }
    }

    private func finishNaming() {
        switch naming {
        case .album(let parent):
            // While photos are being chosen, they are what the album is for.
            library.run(.createAlbum(name, in: parent, photos: library.state.selection.ids.count > 1 ? library.state.selection.ids : []))
            if let parent { open.insert(parent) }
        case .folder(let parent): library.run(.createAlbum(name, folder: true, in: parent, photos: []))
        case .rename(let album): library.run(.renameAlbum(album.id, to: name))
        case .renameOnDisk(let folder): library.run(.renameFolder(folder.path, to: name))
        case nil: break
        }
        naming = nil
    }
}

private struct AlbumRow: View {
    let album: Album
    let parent: UInt64?
    @Binding var open: Set<UInt64>
    let act: (SidebarView.Action) -> Void
    @Environment(LibraryModel.self) private var library
    @State private var isTarget = false

    var body: some View {
        if album.folder {
            DisclosureGroup(isExpanded: Binding { open.contains(album.id) } set: { if $0 { open.insert(album.id) } else { open.remove(album.id) } }) {
                ForEach(album.children) { AlbumRow(album: $0, parent: album.id, open: $open, act: act) }
            } label: {
                label
            }
        } else {
            label
        }
    }

    private var label: some View {
        Label(album.name, systemImage: album.folder ? "folder" : album.isSmart ? "gearshape" : isTargetAlbum ? "tray.and.arrow.down" : "rectangle.stack")
            .badge(Text(album.count, format: .number).foregroundStyle(Design.quiet))
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .listRowBackground(isTarget ? RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(0.3)) : nil)
            .tag(SidebarChoice.source(.album(album.id)))
            .accessibilityIdentifier("album-\(album.name)")
            .draggable(LibraryDrag(album: album.id))
            .dropDestination(for: LibraryDrag.self) { dropped, _ in take(dropped) } isTargeted: { isTarget = $0 }
            // (a row that the scrolling list brings under the finger as it lets go is never told that the drag has left)
            .onChange(of: library.endedDrags) { isTarget = false }
            .contextMenu { menu }
            .swipeActions(edge: .trailing) {
                Button("Delete", systemImage: "trash", role: .destructive) { library.run(.deleteAlbum(album.id)) }
                Button("Rename", systemImage: "pencil") { act(.rename(album)) }
            }
    }

    /// The key B and “Add to…” fill it.
    private var isTargetAlbum: Bool { (library.targetAlbum ?? library.quickTarget) == album.id }
    private var isQuickCollection: Bool { library.targetAlbum == nil && library.quickTarget == album.id }

    /// Photos go into an album. An album goes into a folder, or before another album.
    private func take(_ dropped: [LibraryDrag]) -> Bool {
        let photos = dropped.flatMap(\.photos)
        if !photos.isEmpty {
            guard album.isOrdinary else { return false }
            library.perform([.add(photos, toAlbum: album.id)])
            return true
        }
        guard let moved = dropped.compactMap(\.album).first, moved != album.id else { return false }
        library.run(album.folder ? .moveAlbum(moved, into: album.id) : .placeAlbum(moved, in: parent, before: album.id))
        return true
    }

    @ViewBuilder
    private var menu: some View {
        Button("Rename", systemImage: "pencil") { act(.rename(album)) }
        if album.isSmart { Button("Edit Rules…", systemImage: "slider.horizontal.3") { act(.editRules(album)) } }
        if album.folder {
            Button("New Album in Folder", systemImage: "rectangle.stack.badge.plus") { act(.newAlbum(album.id)) }
            Button("New Smart Album in Folder…", systemImage: "gearshape") { act(.newSmart(album.id)) }
            Button("New Folder in Folder", systemImage: "folder.badge.plus") { act(.newFolder(album.id)) }
            Button("Sort by Name", systemImage: "textformat") { library.run(.sortAlbums(in: album.id)) }
        } else {
            Button("Duplicate", systemImage: "plus.square.on.square") { library.run(.duplicateAlbum(album.id)) }
        }
        if album.isOrdinary, !isQuickCollection {
            Button(isTargetAlbum ? "No Longer the Target Album" : "Set as Target Album", systemImage: "tray.and.arrow.down") {
                library.setTarget(isTargetAlbum ? nil : album.id)
            }
        }
        if isQuickCollection {
            Button("Take All Photos Out", systemImage: "tray") { library.run(.clearQuickCollection) }.disabled(album.count == 0)
        }
        moveMenu
        Divider()
        // (the photos stay in the library, and Undo brings the album back)
        Button(album.folder ? "Delete Folder" : "Delete Album", systemImage: "trash", role: .destructive) { library.run(.deleteAlbum(album.id)) }
    }

    /// What dragging does, without dragging.
    private var moveMenu: some View {
        Menu("Move To", systemImage: "folder") {
            if parent != nil { Button("Top Level") { library.run(.moveAlbum(album.id, into: nil)) } }
            let inside = Set([album].flattened.map(\.id))
            ForEach(library.albums.flattened.filter { $0.folder && $0.id != parent && !inside.contains($0.id) }) { folder in
                Button(folder.name) { library.run(.moveAlbum(album.id, into: folder.id)) }
            }
        }
    }
}

private struct FolderRow: View {
    let folder: LibraryFolder
    let act: (SidebarView.Action) -> Void
    @Environment(LibraryModel.self) private var library

    var body: some View {
        if folder.children.isEmpty {
            label
        } else {
            DisclosureGroup { ForEach(folder.children) { FolderRow(folder: $0, act: act) } } label: { label }
        }
    }

    private var label: some View {
        Label {
            Text(folder.name)
        } icon: {
            Image(systemName: folder.label == nil ? "folder" : "folder.fill").foregroundStyle(folder.label.map { Color(uiColor: .label($0)) } ?? .accentColor)
        }
            .badge(Text(folder.count, format: .number).foregroundStyle(Design.quiet))
            .accessibilityValue(folder.label.map(PhotoActions.title(ofLabel:)) ?? "")
            .tag(SidebarChoice.source(.folder(folder.path)))
            .contextMenu {
                Button("Look for Changes", systemImage: "arrow.triangle.2.circlepath") { library.perform([.synchronizeFolder(folder.path)]) }
                Button("Rename on Disk…", systemImage: "pencil") { act(.renameOnDisk(folder)) }
                Button("Move on Disk…", systemImage: "folder") { act(.moveOnDisk(folder)) }
                Menu("Color Label", systemImage: "circle.hexagongrid") {
                    ForEach(PhotoActions.labels + ["none"], id: \.self) { label in
                        Button(PhotoActions.title(ofLabel: label), systemImage: (folder.label ?? "none") == label ? "checkmark" : "circle.fill") {
                            library.run(.labelFolder(folder.path, label))
                        }
                        .tint(label == "none" ? nil : Color(uiColor: .label(label)))
                    }
                }
                Menu("Metadata Files", systemImage: "doc.text") {
                    Button("Save Metadata to Files", systemImage: "square.and.arrow.down") { act(.metadata(folder, save: true)) }
                    Button("Read Metadata from Files", systemImage: "square.and.arrow.up") { act(.metadata(folder, save: false)) }
                }
                Divider()
                Button("Remove from Library…", systemImage: "minus.circle", role: .destructive) { act(.remove(folder)) }
            }
    }
}
