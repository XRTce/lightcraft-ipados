import LightCraftBridge
import SwiftUI
import UIKit

/// Gives a connected display that is not used for windows a scene of its own. Every other scene is SwiftUI's.
final class AppDelegate: UIResponder, UIApplicationDelegate {
    static var library: LibraryModel?

    /// iPadOS puts an "Open…" for documents into the File menu, which SwiftUI cannot take out. The app has none.
    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        if builder.system == .main { builder.remove(menu: .open) }
    }

    /// Uploads ended while the app was closed.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        Uploads.whenDone = completionHandler
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        if session.role == .windowExternalDisplayNonInteractive { configuration.delegateClass = ExternalDisplayDelegate.self }
        return configuration
    }

    nonisolated deinit {}
}

final class ExternalDisplayDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene, let library = AppDelegate.library else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: ExternalDisplayView(library: library))
        window.isHidden = false
        self.window = window
    }

    nonisolated deinit {}
}

/// The photo in use, alone on black, as large as the display.
struct ExternalDisplayView: View {
    let library: LibraryModel
    @Environment(\.displayScale) private var scale
    @State private var picture: CGImage?

    private struct Shown: Equatable { var photo: UInt64?; var version: Int; var edits: Edits?; var values: [Double]; var size: CGSize }

    var body: some View {
        GeometryReader { space in
            ZStack {
                Color.black
                if let picture { Image(decorative: picture, scale: scale).resizable().scaledToFit() }
            }
            .task(id: shown(space.size)) { await render(space.size) }
        }
        .ignoresSafeArea()
        .accessibilityIdentifier("external-photo")
    }

    private func shown(_ size: CGSize) -> Shown {
        let photo = library.state.selection.active
        return Shown(
            photo: photo, version: (photo.map(library.version) ?? 0) + library.steps, edits: library.edits,
            values: library.develop?.controls.map(\.value) ?? [], size: size)
    }

    private func render(_ size: CGSize) async {
        guard let photo = library.state.selection.active, let engine = library.engine, size.width > 0 else { picture = nil; return }
        let request = ViewRequest(
            photo: photo, maxWidth: UInt32(size.width * scale), maxHeight: UInt32(size.height * scale), draft: library.isDragging, cropped: true, before: false,
            overlay: .none, part: nil)
        // (a photo that cannot be shown leaves the one before it; the iPad says why)
        if let image = try? await engine.view(request).image, !Task.isCancelled { picture = image }
    }
}
