import Foundation
import LightCraftBridge
import Observation

/// What a touch on the photo does for the Edit panel.
nonisolated enum Aim: Hashable, Sendable {
    /// Pick a spot that should be neutral.
    case whiteBalance, mixerNeutral
    /// Pick the unexposed film, or a spot that should be grey.
    case filmBase, filmGray
    case pointColor
    /// Drag up or down on a tone or colour to change it.
    case curve
    case mixer(MixerProperty)
    /// Paint what stays sharp, or what blurs.
    case blurBrush(sharp: Bool)

    var isPicker: Bool {
        switch self {
        case .whiteBalance, .mixerNeutral, .filmBase, .filmGray, .pointColor: true
        case .curve, .mixer, .blurBrush: false
        }
    }
}

nonisolated enum MixerProperty: String, CaseIterable, Identifiable, Sendable {
    case hue, sat, lum
    var id: String { rawValue }
}

/// By the engine's names.
nonisolated enum CurveChannel: String, CaseIterable, Identifiable, Sendable {
    case parametric, master, red, green, blue
    var id: String { rawValue }
}

/// What the Edit panel and its overlay on the photo share. One per window.
@Observable
final class AdjustState {
    var aim: Aim?
    var curveChannel = CurveChannel.parametric
    /// By the engine's names.
    var mixerBand = "red"
    var pointColor = 0
    /// The Clipping view is on, also between drags.
    var showsClipping = false
    /// The brush's radius as a part of the photo's long edge.
    var blurBrushSize = 0.03
    var erasesBlur = false
    /// The Presets panel shows profiles.
    var browsesProfiles = false
    /// What lies over the photo when no slider is dragged.
    var restingOverlay: Overlay { showsClipping ? .clipping : .none }

    nonisolated deinit {}
}

nonisolated extension Edits {
    var isHDR: Bool { hdr?["enabled"].bool ?? false }
    var removesHotPixels: Bool { detail?["nr_outliers"].bool ?? false }
    var isDenoised: Bool { enhance?["denoise_on"].bool ?? ((enhance?["denoise"].double ?? 0) > 0) }
    var isDefringed: Bool { optics?["ai_defringe_on"].bool ?? ((optics?["ai_defringe"].double ?? 0) > 0) }
    var blursLens: Bool { lens_blur?["enabled"].bool ?? false }
    var bokeh: String { lens_blur?["bokeh"].string ?? "circle" }
    /// The mask that stays sharp; `nil`: the photo's subject.
    var focusMask: Int? { (lens_blur?["focus_mask"].double).map { Int($0) } }
    var isNegative: Bool { negative?["enabled"].bool ?? false }
}
