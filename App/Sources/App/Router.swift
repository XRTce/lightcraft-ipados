import LightCraftBridge
import MapKit
import SwiftUI
import UIKit

/// Where one window is, and what its menu bar, keys and toolbars ask for. Views change it instead of holding navigation
/// state of their own.
@Observable
final class Router {
    /// What the big part of the window shows.
    nonisolated enum Place: String, Sendable { case photos, people, map, brackets, immich }

    /// The editor lies over the page it was opened from, and closes when another takes over, whoever changes this.
    var place = Place.photos {
        willSet { if newValue != place, !path.isEmpty { path = [] } }
    }
    /// How far each page and panel was scrolled, by name. See `remembersScroll`.
    @ObservationIgnored var scrolled: [String: Double] = [:]
    /// Where the grid was in each source.
    @ObservationIgnored let grids = GridPositions()
    /// The part of the map last seen.
    @ObservationIgnored var mapRegion: MKCoordinateRegion?
    /// A photo the map shows when it opens.
    var mapped: UInt64?
    /// The photo open in the editor, on top of the grid. `edit` opens one.
    var path: [UInt64] = [] {
        didSet {
            turn(to: .detail)
        }
    }
    var sidebar = NavigationSplitViewVisibility.automatic
    /// The sidebar stands beside the page, not over it: measured, as `automatic` does not say which it is.
    var isSidebarBeside = false
    var showsSidebar: Bool { sidebar == .automatic ? isSidebarBeside : sidebar != .detailOnly }
    /// What a narrow window shows, where sidebar and photos take turns.
    var column = NavigationSplitViewColumn.detail
    /// Metadata beside the grid.
    var showsInfo = false
    /// Export, print or merge, over the window.
    var output: OutputSheet?
    var slideshow: Slideshow?
    var culling: CullStart?
    var page: Page?
    var toast: Toast?

    enum Page: String, Identifiable { case settings, help, shortcuts; var id: Self { self } }

    /// What the menu bar wants of a view that keeps the state for it. The view that does it takes it away.
    enum Request: Equatable {
        case find, filter, selecting(Bool), chooseSettings, rename, newAlbum, newFolder, newSmartAlbum, importPhotos, importFromPhotos, importFromFiles
    }
    var request: Request?

    /// Set by these views while they are on screen.
    @ObservationIgnored weak var window: UIWindow?
    var editor: EditorModel?
    var cull: CullModel?
    /// The window has the keyboard. With several windows, only this one's photo is the engine's active one.
    var isKey = true
    /// A window for one photo has no grid to go back to.
    let isPhotoWindow: Bool
    @ObservationIgnored var openPhoto: (UInt64) -> Void = { _ in }
    @ObservationIgnored var exporter: ExportModel?
    /// The tool the next editor opens with.
    @ObservationIgnored var wantedTool: EditTool?
    /// And the part of the photo it shows.
    @ObservationIgnored var wantedPart: Part?
    /// The device whose photo this window shows live.
    var follows: String?
    /// The slider `.` and `,` chose.
    @ObservationIgnored var slider: String?

    init(isPhotoWindow: Bool = false) { self.isPhotoWindow = isPhotoWindow }

    /// Over the page that is on screen, so that Back leads there again.
    func edit(_ photo: UInt64) { path = [photo] }

    func show(_ place: Place) {
        path = []
        self.place = place
    }

    /// The window is so narrow that sidebar and photos take turns.
    var isCompact = false

    /// In a narrow window sidebar and photos take turns, on one navigation stack. SwiftUI does not go back to the sidebar when
    /// the preferred column changes, so this does what the back button does. The other way, `SidebarView` chooses its row again.
    func turn(to wanted: NavigationSplitViewColumn) {
        if wanted == .sidebar, let stack = narrowStack, stack.viewControllers.count > 1 { stack.popToRootViewController(animated: true) }
        column = wanted
    }

    var showsSidebarAlone: Bool { narrowStack?.viewControllers.count == 1 }

    private var narrowStack: UINavigationController? {
        guard let split, split.isCollapsed else { return nil }
        return split.children.lazy.compactMap { $0 as? UINavigationController }.first
    }

    private var split: UISplitViewController? {
        func find(_ controller: UIViewController?) -> UISplitViewController? {
            (controller as? UISplitViewController) ?? controller?.children.lazy.compactMap(find).first
        }
        return find(window?.rootViewController)
    }

    /// Something is over the window, so its keys are not for the photos.
    var isCovered: Bool { output != nil || slideshow != nil || page != nil || follows != nil }

    /// The window can show other photos.
    var canLeave: Bool { !isCovered && !isPhotoWindow && culling == nil }

    func take(_ wanted: Request) -> Bool {
        guard request == wanted else { return false }
        request = nil
        return true
    }

    // MARK: Toasts

    struct Toast: Equatable, Identifiable {
        let id = UUID()
        var text: String
        var canUndo = false
    }

    /// Say what a key did. Also spoken: what changed may be far from the focus.
    func say(_ text: String, canUndo: Bool = false) {
        toast = Toast(text: text, canUndo: canUndo)
        AccessibilityNotification.Announcement(text).post()
    }

    nonisolated deinit {}
}

extension FocusedValues {
    /// The window the menu bar is for.
    @Entry var router: Router?
}

/// Over the bottom of a window, for a moment.
struct ToastView: View {
    let router: Router
    @Environment(LibraryModel.self) private var library

    var body: some View {
        ZStack {
            if let toast = router.toast {
                HStack(spacing: 12) {
                    Text(toast.text).font(.callout.weight(.medium)).lineLimit(2)
                    if toast.canUndo {
                        Button("Undo") { router.toast = nil; library.run(.undo) }.font(.callout.bold()).frame(minHeight: Design.row)
                    }
                }
                .padding(.horizontal, 20)
                .frame(minHeight: Design.row)
                .glassEffect(in: .capsule)
                .padding(.bottom, 72)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityIdentifier("toast")
                .task(id: toast.id) {
                    if (try? await Task.sleep(for: .seconds(toast.canUndo ? 4 : 1.6))) != nil { router.toast = nil }
                }
            }
        }
        .animation(.snappy, value: router.toast)
    }
}
