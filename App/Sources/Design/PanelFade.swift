import SwiftUI

/// While a control is held, the rest of its panel fades, so that the photo is all there is to look at.
@Observable
final class PanelFade {
    nonisolated static let space = "fading panel"
    /// The held control, in the panel's coordinates.
    fileprivate(set) var held: CGRect?
    /// What stays as it is: the histogram.
    @ObservationIgnored fileprivate var kept: [String: CGRect] = [:]

    nonisolated deinit {}
}

extension View {
    /// For a whole panel. Its background stays.
    func fadesAroundHeldControl() -> some View { modifier(FadingPanel()) }
    /// For a control of a panel.
    func holdsPanel(_ isHeld: Bool) -> some View { modifier(HoldingControl(isHeld: isHeld)) }
    /// For what is looked at while a control is held.
    func staysWhileHeld(_ id: String) -> some View { modifier(StayingView(id: id)) }
}

private struct FadingPanel: ViewModifier {
    @State private var fade = PanelFade()

    func body(content: Content) -> some View {
        let held = fade.held
        content
            .environment(fade)
            .coordinateSpace(.named(PanelFade.space))
            .mask {
                Color.clear.overlay(alignment: .topLeading) {
                    if let held {
                        // (an overlay alone would centre them on each other)
                        ZStack(alignment: .topLeading) {
                            ForEach(Array(([held.insetBy(dx: -8, dy: -4)] + fade.kept.values).enumerated()), id: \.offset) { _, place in
                                RoundedRectangle(cornerRadius: 8).frame(width: place.width, height: place.height).offset(x: place.minX, y: place.minY)
                            }
                        }
                    }
                }
                // (behind, not beside: reaching into the safe area must not move the holes)
                .background { Rectangle().ignoresSafeArea().opacity(held == nil ? 1 : 0.15) }
            }
            .animation(.easeOut(duration: 0.2), value: held == nil)
    }
}

/// Not observed: scrolling moves it all the time.
private final class PlaceInPanel { var frame = CGRect.zero; nonisolated deinit {} }

private struct HoldingControl: ViewModifier {
    let isHeld: Bool
    @State private var place = PlaceInPanel()
    @Environment(PanelFade.self) private var fade: PanelFade?

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PanelFade.space)) } action: { place.frame = $0 }
            .onChange(of: isHeld) { fade?.held = isHeld ? place.frame : nil }
            .onDisappear { if isHeld { fade?.held = nil } }
    }
}

private struct StayingView: ViewModifier {
    let id: String
    @Environment(PanelFade.self) private var fade: PanelFade?

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(PanelFade.space)) } action: { fade?.kept[id] = $0 }
            .onDisappear { fade?.kept[id] = nil }
    }
}
