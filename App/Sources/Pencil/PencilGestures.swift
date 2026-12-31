import UIKit

extension PencilSettings {
    /// Fingers pan and zoom while a tool draws. Until the person decides here, the system's setting counts.
    static var onlyPencilDraws: Bool { UserDefaults.standard.object(forKey: onlyKey) as? Bool ?? UIPencilInteraction.prefersPencilOnlyDrawing }
}

extension PencilAction {
    /// The person's choice in the system's settings, as far as it means something here.
    init(_ preferred: UIPencilPreferredAction) {
        switch preferred {
        case .switchEraser: self = .toggleEraser
        case .switchPrevious: self = .previousTool
        case .showColorPalette, .showInkAttributes, .showContextualPalette: self = .showPalette
        default: self = .nothing // (off, or a shortcut the system runs itself)
        }
    }
}

/// Double-tap and squeeze on the loupe, and taps back into the hand.
final class PencilGestures: NSObject, UIPencilInteractionDelegate {
    private let pencil: PencilControl
    private unowned let view: UIView

    /// `view` keeps this object.
    init(_ pencil: PencilControl, on view: UIView) {
        self.pencil = pencil
        self.view = view
        super.init()
        view.addInteraction(UIPencilInteraction(delegate: self))
        let haptics = UICanvasFeedbackGenerator(view: view)
        pencil.snapped = { [weak view] point in
            guard let view else { return }
            haptics.alignmentOccurred(at: CGPoint(x: point.x + view.bounds.minX, y: point.y + view.bounds.minY))
        }
    }

    func saw(_ touch: UITouch) {
        if touch.maximumPossibleForce > 0 { pencil.showed(.pressure) }
        if touch.rollAngle != 0 { pencil.showed(.roll) }
    }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        pencil.showed(.doubleTap)
        act(PencilSettings.chosen(PencilSettings.tapKey) ?? PencilAction(UIPencilInteraction.preferredTapAction), tap.hoverPose)
    }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        pencil.showed(.squeeze)
        guard squeeze.phase == .ended else { return }
        act(PencilSettings.chosen(PencilSettings.squeezeKey) ?? PencilAction(UIPencilInteraction.preferredSqueezeAction), squeeze.hoverPose)
    }

    private func act(_ action: PencilAction, _ pose: UIPencilHoverPose?) {
        pencil.act(action, at: pose.map { CGPoint(x: $0.location.x - view.bounds.minX, y: $0.location.y - view.bounds.minY) })
    }

    nonisolated deinit {}
}
