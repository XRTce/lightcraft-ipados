import SwiftUI

/// A window: sidebar, grid, and the editor on top.
struct ShellView: View {
    @Environment(LibraryModel.self) private var library
    @State private var router = Router()
    /// Where this window was when the app was closed.
    @SceneStorage("window.photo") private var photo = ""
    @SceneStorage("window.place") private var place = Router.Place.photos
    @Environment(\.horizontalSizeClass) private var width
    @Namespace private var zoom

    var body: some View {
        NavigationSplitView(columnVisibility: $router.sidebar, preferredCompactColumn: $router.column) {
            SidebarView()
                .toolbar {
                    ToolbarItem(placement: .bottomBar) {
                        Button("Settings", systemImage: "gearshape") { router.page = .settings }.accessibilityIdentifier("settings")
                    }
                    ToolbarSpacer(.flexible, placement: .bottomBar)
                    ToolbarItem(placement: .bottomBar) {
                        // (a toolbar is built anew when the window becomes narrow or wide, for a moment without the environment)
                        ActivityButton().environment(library)
                    }
                }
        } detail: {
            switch router.place {
            case .photos:
                NavigationStack(path: $router.path) {
                    LibraryView(zoom: zoom)
                        .navigationDestination(for: UInt64.self) { EditorView(photo: $0, library: library).zoomsFromGrid(in: zoom) }
                }
            case .people: NavigationStack { PeopleView(library: library) { router.place = .photos } }
            case .map: NavigationStack { PhotoMapView { router.place = .photos } }
            case .brackets: NavigationStack { BracketsView() }
            }
        }
        .window(router)
        .onChange(of: width, initial: true) { router.isCompact = width == .compact }
        .task(id: library.albums) { if library.engine != nil { await Spotlight.show(library.albums) } }
        .onChange(of: router.path.isEmpty) { _, isGrid in router.sidebar = isGrid ? .automatic : .detailOnly }
        .task(id: library.photos.isEmpty) { restore() }
        .onChange(of: router.editor?.photo) { _, now in photo = now.map(String.init) ?? "" }
        .onChange(of: router.place) { place = router.place }
    }

    @State private var isRestored = false

    private func restore() {
        guard !isRestored, !library.photos.isEmpty, Engine.libraryFolder != nil else { return }
        isRestored = true
        if place != .photos { router.place = place } else if let id = UInt64(photo), library.photos.contains(where: { $0.id == id }) { router.edit(id) }
    }
}

extension View {
    /// What every window of the app has: its router, menus and keys, sheets, and toasts.
    func window(_ router: Router) -> some View { modifier(WindowModifier(router: router)) }
}

private struct WindowModifier: ViewModifier {
    @Bindable var router: Router
    @Environment(LibraryModel.self) private var library
    @Environment(\.openWindow) private var openWindow
    @Environment(ExportModel.self) private var exporter

    func body(content: Content) -> some View {
        content
            .outputsPhotos(router)
            .overlay(alignment: .bottom) { ToastView(router: router) }
            .fullScreenCover(item: $router.culling) { start in
                CullView(library: library, photos: start.photos) { router.edit($0) }
                    .overlay(alignment: .bottom) { ToastView(router: router) }
                    .background { SecondKeys(router: router) }
            }
            .background {
                // (a view of its own: one view presents one sheet)
                Color.clear.sheet(item: $router.page) { page in
                    switch page {
                    case .settings: SettingsView()
                    case .help: HelpView()
                    case .shortcuts: ShortcutsView()
                    }
                }
            }
            .background { if router.culling == nil { SecondKeys(router: router) } }
            .background { WindowReader(router: router, library: library) }
            .environment(router)
            .focusedSceneValue(\.router, router)
            .onAppear {
                router.openPhoto = { openWindow(value: $0) }
                router.exporter = exporter
            }
    }
}
