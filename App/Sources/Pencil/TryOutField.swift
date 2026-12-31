import LightCraftBridge
import SwiftUI
import UIKit

/// A sheet to paint on, with the brush following the Pencil as it does on a photo.
struct TryOutField: UIViewRepresentable {
    let curve: PressureCurve
    let tiltWidens: Bool

    func makeUIView(context: Context) -> TryOutView { TryOutView() }
    func updateUIView(_ view: TryOutView, context: Context) { (view.curve, view.tiltWidens) = (curve, tiltWidens) }
}

final class TryOutView: UIView {
    var curve = PressureCurve()
    var tiltWidens = false
    private let ink = StrokeUIView()
    private var recorder: StrokeRecorder?

    init() {
        super.init(frame: .zero)
        backgroundColor = UIColor(white: 0.12, alpha: 1)
        clipsToBounds = true
        addSubview(ink)
        let tool = ToolTouchRecognizer { [weak self] in self?.pass($0, $1, $2) }
        tool.onLatePressure = { [weak self] in self?.recorder?.correct($0, $1) }
        addGestureRecognizer(tool)
        isAccessibilityElement = true
        accessibilityLabel = String(localized: "Try It Here")
        accessibilityIdentifier = "pencil-try"
        accessibilityTraits = .allowsDirectInteraction
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not in a storyboard") }

    private func pass(_ phase: LoupeTouch.Phase, _ touch: UITouch, _ event: UIEvent?) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        func samples(_ touches: [UITouch]?) -> [LoupeTouch.Sample] {
            (touches ?? []).map {
                let p = $0.preciseLocation(in: self)
                return LoupeTouch.Sample($0, in: self, position: Position(x: p.x / bounds.width, y: p.y / bounds.height))
            }
        }
        if phase == .began {
            let radius = 18 * (tiltWidens && touch.type == .pencil ? PencilTilt.widening(altitude: touch.altitudeAngle) : 1)
            recorder = StrokeRecorder(curve: curve, aspect: bounds.width / bounds.height, radius: radius / bounds.width)
            ink.begin(radius: radius, core: 0.7, color: UIColor(hex: SelectionDisplay.kept.color), frame: bounds)
        }
        guard phase != .cancelled else {
            recorder = nil
            return ink.draw([], predicted: [])
        }
        guard var recorder else { return }
        let new = recorder.add(samples(event?.coalescedTouches(for: touch) ?? [touch]))
        ink.draw(new, predicted: phase == .ended ? [] : recorder.ahead(samples(event?.predictedTouches(for: touch))))
        self.recorder = phase == .ended ? nil : recorder
    }

    nonisolated deinit {}
}
