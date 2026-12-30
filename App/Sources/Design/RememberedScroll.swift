import SwiftUI

extension View {
    /// A scroll view that is where it was when it is shown again in this window. `isReady`: what it scrolls through is there.
    func remembersScroll(_ name: String, isReady: Bool = true) -> some View { modifier(RememberedScroll(name: name, isReady: isReady)) }
}

private struct RememberedScroll: ViewModifier {
    let name: String
    let isReady: Bool
    // (a preview or a test of a single view has none)
    @Environment(Router.self) private var router: Router?
    @State private var position = ScrollPosition()
    @State private var isBack = false

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: Double.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in
                if isBack { router?.scrolled[name] = y }
            }
            .task(id: isReady) {
                guard isReady, !isBack else { return }
                if let y = router?.scrolled[name], y > 1 {
                    // (after its first layout)
                    await Task.yield()
                    position.scrollTo(y: y)
                }
                isBack = true
            }
    }
}
