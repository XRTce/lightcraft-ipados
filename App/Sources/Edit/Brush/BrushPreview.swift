import Observation
import SwiftUI

/// Whether a dab of the brush is shown on the photo because its settings are being changed.
@Observable
final class BrushPreview {
    private(set) var isShown = false
    @ObservationIgnored private var isHeld = false
    @ObservationIgnored private var hiding: Task<Void, Never>?

    /// A slider was taken (`true`) or let go.
    func hold(_ on: Bool) {
        isHeld = on
        changed()
    }

    /// Shown until a moment after the last change.
    func changed() {
        if !isShown { isShown = true }
        hiding?.cancel()
        guard !isHeld else { return }
        hiding = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            if !Task.isCancelled { self?.isShown = false }
        }
    }

    /// The dab's middle: where the brush was last if that is in view, else the middle of what is; beside the palette if it
    /// would lie under it. A brush too large for that goes where the most of it is seen.
    nonisolated static func place(radius: Double, near: CGPoint?, visible: CGRect, palette: CGRect?) -> CGPoint {
        let base = near.flatMap { visible.contains($0) ? $0 : nil } ?? CGPoint(x: visible.midX, y: visible.midY)
        guard let palette else { return base }
        let reach = radius + 12
        func isClear(_ p: CGPoint) -> Bool {
            let nearest = CGPoint(x: p.x.clamped(to: palette.minX...palette.maxX), y: p.y.clamped(to: palette.minY...palette.maxY))
            return hypot(nearest.x - p.x, nearest.y - p.y) >= radius
        }
        if isClear(base) { return base }
        func inside(_ p: CGPoint) -> CGPoint {
            CGPoint(x: p.x.clamped(to: visible.minX...max(visible.minX, visible.maxX)), y: p.y.clamped(to: visible.minY...max(visible.minY, visible.maxY)))
        }
        let sides = [
            CGPoint(x: palette.maxX + reach, y: base.y), CGPoint(x: palette.minX - reach, y: base.y), CGPoint(x: base.x, y: palette.maxY + reach),
            CGPoint(x: base.x, y: palette.minY - reach),
        ].map(inside)
        func way(_ p: CGPoint) -> Double { hypot(p.x - base.x, p.y - base.y) }
        if let clear = sides.filter(isClear).min(by: { way($0) < way($1) }) { return clear }
        func distance(_ p: CGPoint) -> Double { hypot(p.x - palette.midX, p.y - palette.midY) }
        return sides.max { distance($0) < distance($1) } ?? base
    }

    /// How strongly one dab paints at this part of its radius, as the engine's does.
    nonisolated static func falloff(_ share: Double, feather: Double) -> Double {
        let core = 1 - feather.clamped(to: 0...100) / 100
        guard share > core else { return 1 }
        guard share < 1 else { return 0 }
        let t = (share - core) / (1 - core)
        return 1 - t * t * (3 - 2 * t)
    }

    nonisolated deinit {}
}

/// One dab of the brush on the photo, in its real size, softness and strength, and its ring.
struct BrushPreviewMark: View {
    let preview: BrushPreview
    let editor: EditorModel
    let brush: Brush
    let painter: StrokePainter
    /// Where the open palette points.
    let palette: CGPoint?
    var display = SelectionDisplay.kept
    var erases = false

    var body: some View {
        GeometryReader { space in
            if preview.isShown, !painter.isPainting {
                let radius = brush.size * editor.longEdgeOnScreen
                let at = BrushPreview.place(
                    radius: radius, near: palette ?? editor.hover ?? painter.last.map { editor.onScreen($0) }, visible: editor.visibleFrame,
                    palette: palette.map { PalettePlace.frame(at: $0, in: space.size) })
                ZStack {
                    // (as large as the loupe, not as the brush, which can be many times that)
                    Canvas { context, _ in
                        context.fill(
                            Path(ellipseIn: CGRect(x: at.x - radius, y: at.y - radius, width: radius * 2, height: radius * 2)),
                            with: .radialGradient(gradient, center: at, startRadius: 0, endRadius: radius))
                    }
                    BrushRing(at: at, radius: radius, feather: brush.feather, erases: erases)
                }
                .transition(.opacity)
                .accessibilityHidden(true)
            }
        }
        .animation(.easeOut(duration: 0.2), value: preview.isShown)
        .allowsHitTesting(false)
    }

    private var gradient: SwiftUI.Gradient {
        let color = erases ? Color.white : Color(UIColor(hex: display.color))
        let strength = min(brush.flow, brush.density) / 100 * (display.style.hasColor ? max(display.opacity, 30) / 100 : 0.5)
        return SwiftUI.Gradient(
            stops: (0...24).map { i in
                let share = Double(i) / 24
                return .init(color: color.opacity(strength * BrushPreview.falloff(share, feather: max(brush.feather, 1))), location: share)
            })
    }
}
