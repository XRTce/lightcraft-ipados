import CoreGraphics
import Observation

/// One editor's Pencil, as its tools see it. ``PencilGestures`` fills it.
@Observable
final class PencilControl {
    /// What the Pencil has shown it can do since the editor opened. The system does not say which model it is.
    enum Skill: CaseIterable { case pressure, hover, roll, doubleTap, squeeze }
    private(set) var skills: Set<Skill> = []

    /// Set by the tool in use; `false`: it has no use for the action now. The place is the tip's, in the loupe's coordinates, if the Pencil hovers.
    @ObservationIgnored var onAction: ((PencilAction, CGPoint?) -> Bool)?
    /// Set by the editor, for what the tool in use leaves.
    @ObservationIgnored var otherwise: (PencilAction) -> Void = { _ in }

    func act(_ action: PencilAction, at tip: CGPoint?) {
        guard action != .nothing, onAction?(action, tip) != true else { return }
        otherwise(action)
    }
    /// The real pressure of an earlier sample, by its ``LoupeTouch/Sample/update``. Set by the tool in use.
    @ObservationIgnored var onLatePressure: ((_ update: Int, _ pressure: Double) -> Void)?
    /// Something snapped into place at this point of the loupe: a tap in the hand.
    @ObservationIgnored var snapped: (CGPoint) -> Void = { _ in }

    func showed(_ skill: Skill) { if !skills.contains(skill) { skills.insert(skill) } }

    nonisolated deinit {}
}
