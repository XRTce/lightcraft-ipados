import SwiftUI
import UIKit

/// A photo grows out of its place in the grid into the editor, and shrinks back into it.
///
/// The grid's cells are UIKit's and the navigation is SwiftUI's: for the way in, a picture of the cell lies over it as the
/// source; for the way back, the editor's page is told to ask the grid for the cell, which may be another photo's by then.
struct GridPlace: Equatable {
    var photo: UInt64
    var frame: CGRect
    var picture: UIImage?
}

/// The picture of the cell that was tapped, exactly over it.
struct GridPlaceView: View {
    static let id = "photo"
    let place: GridPlace
    let namespace: Namespace.ID

    var body: some View {
        ZStack {
            if let picture = place.picture { Image(uiImage: picture).resizable().scaledToFill() } else { Color(uiColor: .secondarySystemBackground) }
        }
        .frame(width: place.frame.width, height: place.frame.height)
        .clipped()
        .matchedTransitionSource(id: Self.id, in: namespace)
        .offset(x: place.frame.minX, y: place.frame.minY)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// On the editor's page.
    func zoomsFromGrid(in namespace: Namespace.ID) -> some View {
        navigationTransition(.zoom(sourceID: GridPlaceView.id, in: namespace)).background { ShrinksIntoGrid().accessibilityHidden(true) }
    }
}

private struct ShrinksIntoGrid: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Page { Page() }
    func updateUIViewController(_ controller: Page, context: Context) {}

    final class Page: UIViewController {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            var page: UIViewController = self
            while let parent = page.parent, !(parent is UINavigationController) { page = parent }
            guard page.parent is UINavigationController else { return }
            let options = UIViewController.Transition.ZoomOptions()
            // (swipes down and pinches on the photo are the editor's; only the swipe from the edge goes back)
            options.interactiveDismissShouldBegin = { $0.willBegin && $0.location.x < 30 && abs($0.velocity.dx) > abs($0.velocity.dy) }
            page.preferredTransition = .zoom(options: options) { Self.grid(in: $0.sourceViewController)?.cellToReturnTo() }
        }

        private static func grid(in controller: UIViewController) -> PhotoGridController? {
            controller as? PhotoGridController ?? controller.children.lazy.compactMap(grid(in:)).first
        }

        nonisolated deinit {}
    }
}
