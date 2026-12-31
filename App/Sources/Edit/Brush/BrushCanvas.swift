import LightCraftBridge
import SwiftUI
import UIKit

/// The stroke under the finger, drawn at once. The engine's picture replaces it when it is there.
@Observable
final class StrokeCanvas: StrokeDrawing {
    @ObservationIgnored fileprivate let view = StrokeUIView()
    /// A finished stroke is still shown because the engine's picture does not have it yet.
    private(set) var isWaiting = false
    private var timeout: Task<Void, Never>?

    func begin(radius: Double, feather: Double, erases: Bool, frame: CGRect) {
        clear()
        view.begin(radius: radius, core: 1 - feather / 100, color: erases ? .white : UIColor(hex: SelectionDisplay.kept.color), frame: frame)
    }

    func draw(_ dabs: ArraySlice<StrokeRecorder.Dab>, predicted: [StrokeRecorder.Dab]) { view.draw(dabs, predicted: predicted) }

    func finish() {
        view.draw([], predicted: [])
        isWaiting = true
        // (a stroke that changes nothing brings no new picture)
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self?.clear() }
        }
    }

    func clear() {
        timeout?.cancel()
        view.clear()
        if isWaiting { isWaiting = false }
    }

    /// The picture moved: what is drawn moves along.
    fileprivate func follow(_ frame: CGRect) { view.follow(frame) }

    nonisolated deinit {}
}

struct StrokeCanvasView: UIViewRepresentable {
    let canvas: StrokeCanvas
    let editor: EditorModel

    func makeUIView(context: Context) -> StrokeUIView { canvas.view }
    func updateUIView(_ view: StrokeUIView, context: Context) { canvas.follow(editor.frame) }
}

/// The stroke in pieces that are never drawn again, so its length costs nothing per frame. Both layers are one flat colour
/// with one opacity for the whole, so where pieces overlap nothing gets darker.
final class StrokeUIView: UIView {
    private let edge = CALayer(), core = CALayer(), holder = CALayer()
    /// The pieces at the end: one that still grows, and what is only predicted.
    private var piece = UIBezierPath(), corePiece = UIBezierPath()
    private var pieceLayer = CAShapeLayer(), corePieceLayer = CAShapeLayer(), ahead = CAShapeLayer()
    private var inPiece = 0
    private var last: (point: CGPoint, radius: Double)?
    private var radius = 0.0, coreShare = 0.0
    private var color = UIColor.red.cgColor
    private var start = CGRect.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.addSublayer(holder)
        holder.anchorPoint = .zero
        for (part, opacity) in [(edge, Float(0.28)), (core, 0.3)] {
            part.opacity = opacity
            part.allowsGroupOpacity = true
            holder.addSublayer(part)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not in a storyboard") }

    func begin(radius: Double, core share: Double, color: UIColor, frame: CGRect) {
        (self.radius, coreShare, self.color, start, last) = (radius, share, color.cgColor, frame, nil)
        follow(frame)
        ahead = shape(in: edge)
        newPiece()
    }

    func clear() {
        for part in [edge, core] { part.sublayers?.forEach { $0.removeFromSuperlayer() } }
        last = nil
    }

    func follow(_ frame: CGRect) {
        guard start.width > 0 else { return }
        without {
            let scale = frame.width / start.width
            holder.setAffineTransform(CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: frame.minX - start.minX * scale, ty: frame.minY - start.minY * scale))
        }
    }

    func draw(_ dabs: ArraySlice<StrokeRecorder.Dab>, predicted: [StrokeRecorder.Dab]) {
        for dab in dabs {
            let next = place(dab)
            append(next, after: last, to: piece, share: 1)
            append(next, after: last, to: corePiece, share: coreShare)
            last = next
            inPiece += 1
        }
        let future = UIBezierPath()
        var before = last
        for dab in predicted {
            let next = place(dab)
            append(next, after: before, to: future, share: 1)
            before = next
        }
        without {
            pieceLayer.path = piece.cgPath
            corePieceLayer.path = corePiece.cgPath
            ahead.path = future.cgPath
        }
        if inPiece > 48 { newPiece() }
    }

    /// What the next frame has to draw anew.
    var pointsInChangingPieces: Int { [piece, corePiece].reduce(0) { sum, path in
        var count = 0
        path.cgPath.applyWithBlock { _ in count += 1 }
        return sum + count
    } }

    private func newPiece() {
        (piece, corePiece, inPiece) = (UIBezierPath(), UIBezierPath(), 0)
        (pieceLayer, corePieceLayer) = (shape(in: edge), shape(in: core))
    }

    private func shape(in parent: CALayer) -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.fillColor = color
        without { parent.addSublayer(layer) }
        return layer
    }

    private func place(_ dab: StrokeRecorder.Dab) -> (point: CGPoint, radius: Double) {
        (CGPoint(x: start.minX + dab.position.x * start.width, y: start.minY + dab.position.y * start.height), Brush.radius(radius, pressure: dab.pressure))
    }

    /// A disc, and the band to it from the one before.
    private func append(_ dab: (point: CGPoint, radius: Double), after last: (point: CGPoint, radius: Double)?, to path: UIBezierPath, share: Double) {
        let r = dab.radius * share, p = dab.point
        guard r > 0.25 else { return }
        path.move(to: CGPoint(x: p.x + r, y: p.y))
        path.addArc(withCenter: p, radius: r, startAngle: 0, endAngle: 2 * .pi, clockwise: true)
        path.close()
        guard let last else { return }
        let dx = p.x - last.point.x, dy = p.y - last.point.y, length = hypot(dx, dy)
        guard length > 0.01 else { return }
        let nx = -dy / length, ny = dx / length, before = last.radius * share
        // (the same way round as the discs, or the overlap would be a hole)
        path.move(to: CGPoint(x: last.point.x - nx * before, y: last.point.y - ny * before))
        path.addLine(to: CGPoint(x: p.x - nx * r, y: p.y - ny * r))
        path.addLine(to: CGPoint(x: p.x + nx * r, y: p.y + ny * r))
        path.addLine(to: CGPoint(x: last.point.x + nx * before, y: last.point.y + ny * before))
        path.close()
    }

    private func without(_ work: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        work()
        CATransaction.commit()
    }

    nonisolated deinit {}
}

/// The brush in its real size where the Pencil hovers or paints: outside it paints nothing, inside the dashes fully.
struct BrushRing: View {
    let at: CGPoint
    let radius: Double
    let feather: Double
    var erases = false

    var body: some View {
        ZStack {
            ring(radius, StrokeStyle(lineWidth: 1.5))
            if feather > 2, radius > 12 { ring(radius * (1 - feather / 100), StrokeStyle(lineWidth: 1, dash: [3, 3])) }
            if erases { Image(systemName: "minus").font(.caption2.bold()).foregroundStyle(.white).shadow(radius: 1) }
        }
        .position(at)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func ring(_ radius: Double, _ style: StrokeStyle) -> some View {
        Circle().stroke(.white, style: style).frame(width: max(2, radius * 2), height: max(2, radius * 2)).shadow(color: .black.opacity(0.8), radius: 1)
    }
}
