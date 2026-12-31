import LightCraftBridge
import SwiftUI

/// The grid with everything around it: search, filter, choosing photos, culling.
struct LibraryView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(Router.self) private var router
    /// Of the zoom from a cell into the editor.
    let zoom: Namespace.ID
    @State private var opened: GridPlace?
    @State private var covered = PhotoGrid.Contents.Bars()
    @AppStorage("grid.style") private var style = GridStyle.justified
    @AppStorage("grid.size") private var size = GridGeometry.usualSize
    @State private var isSelecting = false
    /// Beside the sidebar; the toolbar has as much room.
    @State private var room = Double.infinity
    @Environment(StorageModel.self) private var storage
    @Environment(SyncModel.self) private var sync
    @Environment(ExportModel.self) private var exporter
    @Environment(MergeModel.self) private var merger
    @Environment(\.scenePhase) private var phase
    @State private var work = FileWork()
    @State private var renaming: Chosen?
    @State private var moving: FilesToMove?
    @State private var namesLabels = false
    @State private var locating: UInt64?
    @AppStorage(NewPhotosFolder.key) private var watchesFolder = false
    @State private var search = ""
    @State private var isSearching = false
    @State private var isFiltering = false
    @State private var purpose: SettingsPurpose?
    @State private var assists = false
    @State private var deleting: Deleting?

    private struct Deleting { var ids: [UInt64]?; var count: Int }
    private struct Chosen: Identifiable { var photos: [UInt64]; let id = UUID() }

    var body: some View {
        @Bindable var router = router
        supplied(content)
            // (inside the title and toolbar: around them, it keeps both from the navigation bar)
            .inspector(isPresented: $router.showsInfo) { supplied(InfoPanel()).inspectorColumnWidth(min: 280, ideal: 320, max: 420) }
            .onGeometryChange(for: Double.self) { $0.size.width } action: { room = $0 }
            .navigationTitle(isSelecting ? String(localized: "\(library.sweptCount ?? library.state.selection.ids.count) Selected") : library.state.title)
            .navigationSubtitle(isSelecting ? "" : counted("^[\(library.photos.count) photo](inflect: true)"))
            .navigationBarTitleDisplayMode(.inline)
            // (beside the buttons a narrow window leaves it one letter)
            .toolbar(removing: router.isCompact && !isSelecting ? .title : nil)
            .toolbar { toolbar }
            // (the bar for the chosen photos lies there)
            .toolbarVisibility(Device.isPhone && isSelecting ? .hidden : .automatic, for: .tabBar)
            .importsPhotos()
            .modifier(LibrarySearch(text: $search, isPresented: $isSearching))
            .sheet(item: $purpose) { SettingsChooser(purpose: $0) }
            .sheet(isPresented: $assists) { AssistedCullingView(photos: chosenOrAll) }
            .confirmationDialog(
                "Delete Permanently?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }, titleVisibility: .visible, presenting: deleting
            ) { photos in
                Button("Remove ^[\(photos.count) Photo](inflect: true) from the Library", role: .destructive) { library.run(.deletePermanently(photos.ids)) }
            } message: { _ in
                Text("Their edits are lost. The files stay in Files.")
            }
            .onChange(of: router.request, initial: true) { answer() }
            .modifier(FileSheets(renaming: Binding { renaming?.photos } set: { if $0 == nil { renaming = nil } }, moving: $moving, locating: $locating, namesLabels: $namesLabels))
            .overlay(alignment: .bottom) { NoticeView() }
            .task(id: WatchChange(isOpen: library.engine != nil, isActive: phase == .active, isOn: watchesFolder)) {
                if phase == .active { await NewPhotosFolder.watch(for: library) }
            }
            // Commands work on every selected photo, so the person always sees which these are.
            .onChange(of: library.state.selection.ids.count > 1, initial: true) { _, several in if several { isSelecting = true } }
    }

    /// When the window becomes narrow or wide, an inspector builds the page beside it anew, for a moment without the environment, which stops
    /// the app.
    private func supplied(_ page: some View) -> some View {
        page.environment(library).environment(router).environment(storage).environment(exporter).environment(merger).environment(sync)
    }

    // MARK: Grid

    private var content: some View {
        PhotoGrid(
            library: library, contents: contents, positions: router.grids, onSelecting: { isSelecting = $0 }, onSize: { size = $0 }, onOpen: open, onCovered: { opened = nil },
            menu: { ids, active in PhotoActions.sections(for: library.target(ids, active: active, isMissing: storage.isOffline(active), sync)) }, perform: perform
        )
        .overlay(alignment: .topLeading) { if let opened { GridPlaceView(place: opened, namespace: zoom) } }
        .ignoresSafeArea()
        .overlay { if library.engine != nil, library.photos.isEmpty { nothing } }
        // (over the grid, which is told their heights: a safe area inset does not reach a grid that ignores the safe area)
        .overlay(alignment: .top) { bars.onGeometryChange(for: Double.self) { $0.size.height } action: { covered.top = $0 } }
        .overlay(alignment: .bottom) {
            ZStack { if isSelecting { SelectionBar(perform: perform) } }
                .onGeometryChange(for: Double.self) { $0.size.height } action: { covered.bottom = $0 }
        }
    }

    private var contents: PhotoGrid.Contents {
        // (read here, so that a new version alone also updates the grid)
        let (all, each) = (library.version, library.versions)
        let missing = Set(storage.offline.map(\.id))
        return PhotoGrid.Contents(
            engine: library.engine, photos: library.photos, groups: library.groups, selection: library.state.selection, source: PhotoSource(library.state),
            version: { all + each[$0, default: 0] }, missing: missing, standIns: storage.standIns, sync: sync.marks, orderedAlbum: library.ordinaryAlbum, style: style, size: size,
            isSelecting: isSelecting, bars: covered)
    }

    private var bars: some View {
        VStack(spacing: 0) {
            FilterBar { isFiltering = true }
            if PhotoSource(library.state) == .recentlyDeleted { RecentlyDeletedBar() }
            FileWorkBar(work: work)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var nothing: some View {
        let isFiltered = !FilterText.chips(library.state.filter).isEmpty || library.state.filter["text"].string?.isEmpty == false
        if isFiltered {
            ContentUnavailableView {
                Label("No Matching Photos", systemImage: "line.3.horizontal.decrease")
            } actions: {
                Button("Clear Filters") { search = ""; library.run(.clearFilter) }.buttonStyle(.glass)
            }
        } else if PhotoSource(library.state) == .all {
            WelcomeView()
        } else {
            ContentUnavailableView("Nothing Here", systemImage: "photo.on.rectangle")
        }
    }

    private struct WatchChange: Equatable { var isOpen: Bool, isActive: Bool, isOn: Bool }

    /// The zoom's source has to be on screen before the way there begins.
    private func open(_ place: GridPlace) {
        opened = place
        Task { router.edit(place.photo) }
    }

    // MARK: Actions

    private var chosenOrAll: [GridPhoto] {
        guard library.state.selection.ids.count > 1 else { return library.photos }
        let chosen = Set(library.state.selection.ids)
        return library.photos.filter { chosen.contains($0.id) }
    }

    private func perform(_ effect: PhotoAction.Effect) {
        switch effect {
        case .openWindow(let photo): router.openPhoto(photo)
        case .run(let calls): library.perform(calls)
        case .edit(let photo): router.edit(photo)
        case .compare: router.culling = CullStart(photos: library.photos.map(\.id).filter(Set(library.state.selection.ids).contains))
        case .chooseSettings(let purpose): self.purpose = purpose
        case .rename(let ids): renaming = Chosen(photos: named(ids))
        case .moveFiles(let ids): moving = .photos(named(ids))
        case .duplicateFiles(let ids): library.perform([.duplicateFiles(named(ids))])
        case .convertToDNG(let ids): work.convertToDNG(named(ids), in: library)
        case .locate(let photo): locating = photo
        case .toggleTarget(let ids): library.toggleTarget(ids)
        case .editTogether(let photo):
            library.setAutoSync(true)
            router.edit(photo)
        case .sendToImmich(let ids): sync.sendNow(named(ids))
        case .freeUp(let ids): Task { await sync.askToFree(named(ids)) }
        case .downloadOriginals(let ids): sync.download(named(ids))
        case .deletePermanently(let ids): deleting = Deleting(ids: ids, count: ids?.count ?? library.state.selection.ids.count)
        }
    }

    /// In the grid's order.
    private func named(_ ids: [UInt64]?) -> [UInt64] {
        let chosen = Set(ids ?? library.state.selection.ids)
        return library.photos.map(\.id).filter(chosen.contains)
    }

    private func setSelecting(_ on: Bool) {
        isSelecting = on
        if on { library.run(.selectNone) } else if library.state.selection.ids.count > 1, let active = library.state.selection.active {
            library.run(.select([active]))
        }
    }

    /// What the menu bar asks for.
    private func answer() {
        if router.take(.find) { router.openSearch() }
        if router.take(.filter) { isFiltering = true }
        if router.take(.selecting(true)) { isSelecting = true }
        if router.take(.selecting(false)) { setSelecting(false) }
        if router.take(.chooseSettings) { purpose = .copy }
        if router.take(.rename) { perform(.rename(nil)) }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if needsSidebarButton {
            ToolbarItem(placement: .topBarLeading) {
                Button("Show Sidebar", systemImage: "sidebar.leading") { router.act(.sidebar, library) }
            }
        }
        // (a title in the middle has no room beside the buttons)
        if Device.isPhone, !isSelecting {
            ToolbarItem(placement: .topBarLeading) {
                Text(library.state.title).font(.headline).lineLimit(1).frame(maxWidth: 130, alignment: .leading).fixedSize().accessibilityAddTraits(.isHeader).accessibilityIdentifier("library-title")
            }
            .sharedBackgroundVisibility(.hidden)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if showsCull { cull }
            Button("Filter", systemImage: FilterText.chips(library.state.filter).isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill") {
                isFiltering = true
            }
            .popover(isPresented: $isFiltering) { FilterPanel().environment(library) }
            .accessibilityIdentifier("filter")
            if !isNarrow {
                SortMenu(library: library, style: $style)
                info
            }
            more
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            Button(isSelecting ? "Done" : "Select") { setSelecting(!isSelecting) }
                .disabled(library.photos.isEmpty && !isSelecting)
                .accessibilityIdentifier("select")
        }
    }

    // The system shortens the title and hides the last buttons first where they do not fit: the number of chosen photos, and Select.
    // So the buttons needed less often go into the menu before.
    private var isNarrow: Bool { room < 580 }

    /// iPadOS 26 leaves its own button out where a page has an inspector and the app sets the sidebar's visibility.
    private var needsSidebarButton: Bool {
        if #available(iOS 27, *) { false } else { !router.isCompact && !router.isSidebarBeside }
    }
    private var showsCull: Bool { !isNarrow || (room >= 480 && !isSelecting) }

    private var cull: some View {
        Button("Go Through Photos", systemImage: "rectangle.on.rectangle.angled") { router.act(.cull, library) }
            .disabled(library.photos.isEmpty)
            .accessibilityIdentifier("cull")
    }

    private var info: some View {
        Button("Info", systemImage: "info.circle") { router.showsInfo.toggle() }.accessibilityIdentifier("info")
    }

    private var more: some View {
        Menu("More", systemImage: "ellipsis") {
            if isNarrow {
                Section {
                    if !showsCull { cull }
                    info
                    SortMenu(library: library, style: $style)
                }
            }
            Section {
                Button(library.history.undo.map { String(localized: "Undo \($0)") } ?? String(localized: "Undo"), systemImage: "arrow.uturn.backward") { library.run(.undo) }
                    .disabled(library.history.undo == nil)
                Button(library.history.redo.map { String(localized: "Redo \($0)") } ?? String(localized: "Redo"), systemImage: "arrow.uturn.forward") { library.run(.redo) }
                    .disabled(library.history.redo == nil)
            }
            Section {
                Button("Find Blurred and Similar…", systemImage: "camera.metering.spot") { assists = true }.disabled(library.photos.isEmpty)
                if let active = library.state.selection.active {
                    Button("Show Similar Photos", systemImage: "square.on.square.dashed") { library.run(.findSimilar(to: active)) }
                }
                Menu("Stacks", systemImage: "square.stack.3d.up") {
                    Button("Stack Photos Taken Within 10 Seconds") { library.run(.autoStack(gap: 10)) }
                    Button("Stack Photos Taken Within a Minute") { library.run(.autoStack(gap: 60)) }
                    Button("Expand All") { library.run(.expandStacks) }
                    Button("Collapse All") { library.run(.collapseStacks) }
                }
            }
            Section { Button("Color Label Names…", systemImage: "circle.hexagongrid") { namesLabels = true } }
        }
        .accessibilityIdentifier("more")
    }
}

/// What to do with the chosen photos.
private struct SelectionBar: View {
    @Environment(LibraryModel.self) private var library
    @Environment(StorageModel.self) private var storage
    @Environment(SyncModel.self) private var sync
    let perform: (PhotoAction.Effect) -> Void
    @State private var adjusting = false

    var body: some View {
        let ids = library.state.selection.ids
        HStack(spacing: 4) {
            Menu("Select") {
                SelectByItems()
            }
            .frame(minHeight: Design.row)
            .accessibilityIdentifier("select-by")
            Spacer(minLength: 8)
            if let active = library.state.selection.active, !ids.isEmpty {
                let sections = PhotoActions.sections(for: library.target(nil, active: active, isMissing: storage.isOffline(active), sync))
                ExportButton(photos: ids).labelStyle(.iconOnly).frame(minWidth: Design.row, minHeight: Design.row)
                Button("Compare", systemImage: "rectangle.split.2x1") { perform(.compare) }
                    .labelStyle(.iconOnly)
                    .frame(minWidth: Design.row, minHeight: Design.row)
                    .disabled(ids.count < 2)
                    .accessibilityIdentifier("compare")
                Button("Adjust", systemImage: "slider.horizontal.3") { adjusting = true }
                    .labelStyle(.iconOnly)
                    .frame(minWidth: Design.row, minHeight: Design.row)
                    .popover(isPresented: $adjusting) {
                        QuickAdjustView().presentationBackground(.regularMaterial).presentationBackgroundInteraction(.enabled).presentationDetents([.medium, .large])
                    }
                    .accessibilityIdentifier("quick-adjust")
                Menu("Actions", systemImage: "ellipsis.circle") {
                    if ids.count > 1 { Section { MergeMenu(photos: ids) } }
                    PhotoActionItems(sections: sections, perform: perform)
                }
                // (else it opens at its end, as it is at the bottom of the screen)
                .menuOrder(.fixed)
                .labelStyle(ActionsLabelStyle())
                .frame(minWidth: Design.row, minHeight: Design.row)
                .accessibilityIdentifier("actions")
                if PhotoSource(library.state) != .recentlyDeleted {
                    Button("Delete", systemImage: "trash", role: .destructive) { library.perform(Call.deleteChosen) }
                        .labelStyle(.iconOnly)
                        .frame(minWidth: Design.row, minHeight: Design.row)
                        .accessibilityIdentifier("delete-selected")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        // (over photos, glass alone is too clear to read on)
        .background(.regularMaterial, in: .capsule)
        .glassEffect(in: .capsule)
        .padding(.horizontal, Design.margin)
        .padding(.bottom, 8)
        .frame(maxWidth: 640)
    }
}

/// Everything in view, or what has a flag, stars or a label.
private struct SelectByItems: View {
    @Environment(LibraryModel.self) private var library

    var body: some View {
        Button("All Photos", systemImage: "checkmark.circle") { library.run(.selectAll) }
        Button("None", systemImage: "circle") { library.run(.selectNone) }
        Section {
            item("Picks", "flag.fill", ["flag": "pick"])
            item("Rejects", "flag.slash.fill", ["flag": "reject"])
            item("Without a Flag", "flag", ["flag": "none"])
        }
        Menu("Rating", systemImage: "star") {
            ForEach((1...5).reversed(), id: \.self) { stars in
                Button(stars == 5 ? "★★★★★" : "\(String(repeating: "★", count: stars)) or More") { library.run(.selectBy(["rating": JSON(stars)])) }
            }
            item("No Rating", "star.slash", ["rating": 0, "ratingOp": "eq"])
        }
        Menu("Color Label", systemImage: "circle.hexagongrid") {
            ForEach(PhotoActions.labels + ["none"], id: \.self) { label in
                Button(PhotoActions.title(ofLabel: label), systemImage: label == "none" ? "circle" : "circle.fill") { library.run(.selectBy(["label": JSON(label)])) }
                    .tint(label == "none" ? nil : Color(uiColor: .label(label)))
            }
        }
    }

    private func item(_ title: LocalizedStringKey, _ symbol: String, _ what: [String: JSON]) -> some View {
        Button(title, systemImage: symbol) { library.run(.selectBy(what)) }
    }
}

/// The system's search field. It knows the engine's search words (`rating:>=3`, `iso:>800`, `keyword:"blue hour"`…).
private struct LibrarySearch: ViewModifier {
    @Environment(LibraryModel.self) private var library
    @Binding var text: String
    @Binding var isPresented: Bool
    @State private var keywords: [FilterPanel.Keyword] = []

    func body(content: Content) -> some View {
        let sought = library.state.filter["text"].string ?? ""
        content
            .searchable(text: $text, isPresented: $isPresented, placement: .toolbar, prompt: "Names, keywords, places, cameras")
            .searchSuggestions {
                ForEach(suggestions) { keyword in
                    Label("\(keyword.path.replacing("|", with: " › ")) (\(keyword.count))", systemImage: "tag").searchCompletion("keyword:\"\(keyword.path)\"")
                }
            }
            .textInputAutocapitalization(.never)
            .task(id: text) {
                guard text != sought, (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
                library.run(.filter(["text": JSON(text)]))
            }
            .onChange(of: sought) { if !isPresented, text != sought { text = sought } }
            .onChange(of: isPresented) { if isPresented { Task { keywords = (await library.ask(.keywords, as: [FilterPanel.Keyword].self) ?? []).flatMap(\.all) } } }
    }

    private var suggestions: [FilterPanel.Keyword] {
        guard !text.isEmpty, !text.contains(":") else { return [] }
        return Array(keywords.filter { $0.path.localizedStandardContains(text) }.prefix(8))
    }
}

/// With its word where there is room for it.
private struct ActionsLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        if Device.isPhone { Label(configuration).labelStyle(.iconOnly) } else { Label(configuration).labelStyle(.titleAndIcon) }
    }
}
