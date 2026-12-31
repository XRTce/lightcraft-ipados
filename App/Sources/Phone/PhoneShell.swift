import SwiftUI

/// The app on an iPhone: photos, where they come from, and the person's other devices. The editor lies over the photos.
struct PhoneShell: View {
    private enum Page: Hashable { case photos, albums, remote }

    @Environment(LibraryModel.self) private var library
    @State private var router = Router()
    @State private var page = Page.photos
    /// The photo that was open when the app was closed.
    @SceneStorage("window.photo") private var photo = ""
    @State private var isRestored = false
    @Namespace private var zoom

    var body: some View {
        TabView(selection: $page) {
            Tab("Photos", systemImage: "photo.on.rectangle.angled", value: Page.photos) {
                NavigationStack(path: $router.path) {
                    LibraryView(zoom: zoom)
                        .navigationDestination(for: UInt64.self) { PhoneEditor(photo: $0, library: library).zoomsFromGrid(in: zoom) }
                }
            }
            .accessibilityIdentifier("tab-photos")
            Tab("Albums", systemImage: "rectangle.stack", value: Page.albums) {
                NavigationStack(path: places) {
                    SidebarView()
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) { ActivityButton(library: library) }
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Settings", systemImage: "gearshape") { router.page = .settings }.accessibilityIdentifier("settings")
                            }
                        }
                        .navigationDestination(for: Router.Place.self, destination: view)
                }
            }
            .accessibilityIdentifier("tab-albums")
            Tab("Remote", systemImage: "av.remote", value: Page.remote) {
                NavigationStack { RemoteView() }
            }
            .accessibilityIdentifier("tab-remote")
        }
        .window(router)
        .onAppear { router.isCompact = true }
        .task(id: library.albums) { if library.engine != nil { await Spotlight.show(library.albums) } }
        // Whoever changes the router brings its page to the front.
        .onChange(of: router.column) { page = router.column == .sidebar || router.place != .photos ? .albums : .photos }
        .onChange(of: router.place) { page = router.place == .photos && router.column == .detail ? .photos : .albums }
        .onChange(of: router.path) { if !router.path.isEmpty { page = .photos } }
        .onChange(of: page) {
            if page == .albums, router.place == .photos { router.column = .sidebar }
            if page == .photos, router.place == .photos { router.column = .detail }
        }
        .onChange(of: router.path.isEmpty) { if router.path.isEmpty { library.setAutoSync(false) } }
        .task(id: library.photos.isEmpty) { restore() }
        .onChange(of: router.editor?.photo) { _, now in photo = now.map(String.init) ?? "" }
    }

    /// People, the map and the others are pages on top of the albums.
    private var places: Binding<[Router.Place]> {
        Binding { router.place == .photos ? [] : [router.place] } set: { new in
            guard new.isEmpty, router.place != .photos else { return }
            // (first, or the photos would come to the front)
            router.column = .sidebar
            router.place = .photos
        }
    }

    @ViewBuilder private func view(of place: Router.Place) -> some View {
        switch place {
        case .photos: EmptyView()
        case .people: PeopleView(library: library, showPhotos: showPhotos)
        case .map: PhotoMapView(showPhotos: showPhotos)
        case .brackets: BracketsView()
        case .immich: InImmichView()
        }
    }

    private func showPhotos() {
        router.place = .photos
        router.column = .detail
    }

    private func restore() {
        guard !isRestored, !library.photos.isEmpty, Engine.libraryFolder != nil else { return }
        isRestored = true
        if let id = UInt64(photo), library.photos.contains(where: { $0.id == id }) { router.edit(id) }
    }
}
