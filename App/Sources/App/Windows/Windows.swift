import SwiftUI
import UIKit

/// A window for one photo: the editor without sidebar and grid. It lives on the same library as every other window.
struct PhotoWindow: View {
    let photo: UInt64?
    @Environment(LibraryModel.self) private var library
    @State private var router = Router(isPhotoWindow: true)

    var body: some View {
        NavigationStack {
            if let photo, library.photos.contains(where: { $0.id == photo }) || router.editor != nil {
                EditorView(photo: photo, library: library)
            } else if library.engine == nil || library.photos.isEmpty {
                ProgressView()
            } else {
                ContentUnavailableView("This Photo Is Not in View", systemImage: "photo", description: Text("It was deleted, or the library shows other photos."))
            }
        }
        .window(router)
    }
}

/// Tells a router its window and when that one gets the keyboard. The engine has one active photo, and sliders and tools
/// work on it: the window the person turns to makes its own photo that one before anything in it is touched.
struct WindowReader: UIViewRepresentable {
    let router: Router
    let library: LibraryModel

    func makeUIView(context: Context) -> Reader { Reader(router: router, library: library) }
    func updateUIView(_ view: Reader, context: Context) {}

    final class Reader: UIView {
        private let router: Router
        private let library: LibraryModel

        init(router: Router, library: LibraryModel) {
            self.router = router
            self.library = library
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey), name: UIWindow.didBecomeKeyNotification, object: nil)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not in a storyboard") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window else { return }
            router.window = window
            window.windowScene?.session.userInfo = [Router.photoWindow: router.isPhotoWindow]
            if window.isKeyWindow { becameKey() }
        }

        @objc private func windowBecameKey(_ note: Notification) {
            guard let window, let other = note.object as? UIWindow else { return }
            // (an alert or a keyboard has a window of its own in the same scene)
            if other === window { becameKey() } else if other.windowScene !== window.windowScene { router.isKey = false }
        }

        private func becameKey() {
            router.isKey = true
            FrontWindow.shared.router = router
            guard router.culling == nil, let photo = router.editor?.photo, library.state.selection.active != photo else { return }
            library.run(.select([photo]))
        }

        nonisolated deinit {}
    }
}

extension Router {
    /// In a scene session's notes, which iPadOS keeps when it takes a window out of memory.
    static let photoWindow = "photoWindow"

    /// Closes a photo's window and shows the photos, in a new window if there is none.
    /// (In this order: a window that is asked to close while another comes to the front stays, and comes back at the next launch.)
    func closeWindow() {
        guard isPhotoWindow, let session = window?.windowScene?.session else { return }
        let app = UIApplication.shared
        app.requestSceneSessionDestruction(session, options: nil)
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            let library = app.openSessions.first { $0 !== session && $0.userInfo?[Self.photoWindow] as? Bool == false }
            guard library?.scene?.activationState != .foregroundActive else { return }
            app.activateSceneSession(for: library.map { UISceneSessionActivationRequest(session: $0) } ?? UISceneSessionActivationRequest())
        }
    }
}

/// In the tool panel of a window that is not in use while another one edits a different photo.
struct ElsewhereView: View {
    var body: some View {
        ContentUnavailableView("Editing in Another Window", systemImage: "macwindow.on.rectangle", description: Text("Tap here to go on with this photo."))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
            .accessibilityIdentifier("editing-elsewhere")
    }
}

/// The window the menu bar's keys are for while nothing in it has the focus yet, as after a launch.
@Observable
final class FrontWindow {
    static let shared = FrontWindow()
    fileprivate(set) weak var router: Router?

    nonisolated deinit {}
}
