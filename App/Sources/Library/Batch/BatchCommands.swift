import Foundation

nonisolated extension Call {
    /// Of the active photo. `groups` `nil`: everything but what belongs to one picture (crop, masks, spots…).
    static func copySettings(_ groups: [SettingsGroup]? = nil) -> Call { settings("develop.copy", groups) }
    static func pasteSettings(_ ids: [UInt64]?) -> Call { on(ids, "develop.paste") }
    static func pastePrevious(_ ids: [UInt64]?) -> Call { on(ids, "develop.pastePrevious") }
    /// From the active photo to all selected ones.
    static func syncSettings(_ groups: [SettingsGroup]? = nil) -> Call { settings("develop.sync", groups) }
    static func autoSettings(_ ids: [UInt64]?) -> Call { on(ids, "develop.auto") }
    static func resetSettings(_ ids: [UInt64]?) -> Call { on(ids, "develop.reset") }
    /// To the active photo's.
    static func matchExposure(_ ids: [UInt64]?) -> Call { on(ids, "develop.matchExposure") }

    /// `by` is added to each photo's own value. One undo step.
    static func quickAdjust(_ control: String, by delta: Double, _ ids: [UInt64]? = nil) -> Call {
        on(ids, "develop.quickAdjust", ["control": JSON(control), "delta": JSON(delta)])
    }
    static func autoSync(_ on: Bool) -> Call { Call("develop.autoSync", ["on": JSON(on)]) }

    private static func settings(_ id: String, _ groups: [SettingsGroup]?) -> Call {
        Call(id, groups.map { ["groups": JSON($0.map(\.rawValue))] } ?? [:])
    }
}

/// What can be copied from one photo to another, by the engine's names.
nonisolated enum SettingsGroup: String, CaseIterable, Identifiable, Sendable {
    case profile, treatment, whiteBalance, light, toneCurve, color, colorMixer, colorGrading, channelMixer, calibration
    case effects, vignette, grain, lensBlur, detail, optics, geometry, crop, masks, spots, redEye
    case convertNegative, negativeMeasurement

    var id: String { rawValue }
    /// What fits one picture and rarely the next is off until the person chooses it.
    static let usual = Set(allCases).subtracting([.crop, .masks, .spots, .redEye, .lensBlur])

    var title: String {
        switch self {
        case .profile: String(localized: "Profile")
        case .treatment: String(localized: "Color or Black & White")
        case .whiteBalance: String(localized: "White Balance")
        case .light: String(localized: "Light")
        case .toneCurve: String(localized: "Tone Curve")
        case .color: String(localized: "Color")
        case .colorMixer: String(localized: "Color Mixer")
        case .colorGrading: String(localized: "Color Grading")
        case .channelMixer: String(localized: "Channel Mixer")
        case .calibration: String(localized: "Calibration")
        case .effects: String(localized: "Effects")
        case .vignette: String(localized: "Vignette")
        case .grain: String(localized: "Grain")
        case .lensBlur: String(localized: "Lens Blur")
        case .detail: String(localized: "Detail")
        case .optics: String(localized: "Optics")
        case .geometry: String(localized: "Geometry")
        case .crop: String(localized: "Crop")
        case .masks: String(localized: "Masks")
        case .spots: String(localized: "Removed Spots")
        case .redEye: String(localized: "Red Eye")
        case .convertNegative: String(localized: "Film Negative")
        case .negativeMeasurement: String(localized: "Film Negative Measurement")
        }
    }
}
