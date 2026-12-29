import Foundation
import LightCraftBridge
import os

/// The sections of the Edit panel, in order.
nonisolated enum AdjustSection: String, CaseIterable, Identifiable, Sendable {
    case profile, light, curve, color, mixer, grading, effects, detail, optics, geometry, lensBlur, calibration, negative
    /// Sliders a newer engine has and this file does not know.
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .profile: String(localized: "Profile")
        case .light: String(localized: "Light")
        case .curve: String(localized: "Tone Curve")
        case .color: String(localized: "Color")
        case .mixer: String(localized: "Color Mixer")
        case .grading: String(localized: "Color Grading")
        case .effects: String(localized: "Effects")
        case .detail: String(localized: "Detail")
        case .optics: String(localized: "Optics")
        case .geometry: String(localized: "Geometry")
        case .lensBlur: String(localized: "Lens Blur")
        case .calibration: String(localized: "Calibration")
        case .negative: String(localized: "Film Negative")
        case .other: String(localized: "More")
        }
    }

    /// The engine's sections, for resetting.
    var engineSections: [String] {
        switch self {
        case .mixer: ["mixer", "bwMix", "pointColor"]
        case .effects: ["effects", "vignette", "grain"]
        case .calibration: ["calibration", "channelMixer"]
        case .other: []
        default: [rawValue]
        }
    }

    /// The names of the engine's switches that show the photo without this section. Light's switch also covers the curve,
    /// Color's the mixer and grading.
    var switches: [String] {
        switch self {
        case .light, .color, .effects, .detail, .optics, .geometry: [rawValue]
        case .calibration: ["calibration", "channelMixer"]
        default: []
        }
    }
}

/// Where in the Edit panel a slider is.
nonisolated struct AdjustPlace: Hashable, Sendable {
    enum Part: String, Sendable {
        case main, hdr, blackAndWhite, vignette, grain, denoise, sharpening, noise, lensProfile, fringes, defringe, channelMixer
        case advanced
    }
    var section: AdjustSection
    var part = Part.main

    /// The first prefix that fits wins.
    private static let table: [(String, AdjustSection, Part)] = [
        ("profile.", .profile, .main),
        ("light.", .light, .main), ("hdr.", .light, .hdr),
        ("curve.", .curve, .main),
        ("wb.", .color, .main), ("color.", .color, .main),
        ("mixer.", .mixer, .main), ("bw.", .mixer, .blackAndWhite),
        ("grading.", .grading, .main),
        ("effects.", .effects, .main), ("vignette.", .effects, .vignette), ("grain.", .effects, .grain),
        ("enhance.", .detail, .denoise), ("detail.nr", .detail, .noise), ("detail.", .detail, .sharpening),
        ("optics.profile", .optics, .lensProfile), ("optics.ca", .optics, .fringes), ("optics.aiDefringe", .optics, .defringe),
        ("optics.defringe", .optics, .defringe), ("optics.", .optics, .main),
        ("geometry.", .geometry, .main), ("crop.angle", .geometry, .main),
        ("lensBlur.", .lensBlur, .main),
        ("calibration.", .calibration, .main), ("channelMixer.", .calibration, .channelMixer),
        ("negative.exposure", .negative, .main), ("negative.brightness", .negative, .main), ("negative.contrast", .negative, .main),
        ("negative.saturation", .negative, .main), ("negative.temp", .negative, .main), ("negative.tint", .negative, .main),
        ("negative.", .negative, .advanced),
    ]

    init(of control: String) {
        self = Self.known.withLock { known in
            if let place = known[control] { return place }
            let row = Self.table.first { control.hasPrefix($0.0) }
            let place = Self(section: row?.1 ?? .other, part: row?.2 ?? .main)
            known[control] = place
            return place
        }
    }

    init(section: AdjustSection, part: Part = .main) { (self.section, self.part) = (section, part) }

    /// (the panel asks for every slider at every step of a drag)
    private static let known = OSAllocatedUnfairLock<[String: Self]>(initialState: [:])
}

nonisolated extension Develop {
    func controls(_ section: AdjustSection, _ part: AdjustPlace.Part = .main) -> [DevelopControl] {
        controls.filter { let place = AdjustPlace(of: $0.id); return place.section == section && place.part == part }
    }

    func controls(_ section: AdjustSection) -> [DevelopControl] { controls.filter { AdjustPlace(of: $0.id).section == section } }

    /// Everything but the sliders.
    var withoutControls: Develop {
        Develop(
            photo: photo, controls: [], blackAndWhite: blackAndWhite, whiteBalance: whiteBalance, profile: profile, profileName: profileName,
            vignetteStyle: vignetteStyle, removeChromaticAberration: removeChromaticAberration, lensCorrections: lensCorrections,
            embeddedLensProfile: embeddedLensProfile, previewOnly: previewOnly, upright: upright, constrainCrop: constrainCrop,
            outdatedProcess: outdatedProcess, autoSync: autoSync)
    }

    func control(_ id: String) -> DevelopControl? { controls.first { $0.id == id } }

    /// The Temp slider, which has another scale on photos that are not raw.
    var temperature: DevelopControl? { controls.first { $0.id.hasPrefix("wb.temp") } }
}

/// A slider label or another English text of the engine, in the person's language.
nonisolated func translated(_ english: String) -> String {
    func found(_ text: String) -> String? {
        for table in [nil, "Engine"] {
            let answer = Bundle.main.localizedString(forKey: text, value: "\u{0}", table: table)
            if answer != "\u{0}" { return answer }
        }
        return nil
    }
    if let text = found(english) { return text }
    // (steps that carry a name)
    for step in ["Reset ", "Preset: ", "Quick Develop: "] where english.hasPrefix(step) {
        let name = String(english.dropFirst(step.count))
        return switch step {
        case "Reset ": String(localized: "Reset \(found(name) ?? name)")
        case "Preset: ": String(localized: "Preset: \(found(name) ?? name)")
        default: String(localized: "Quick Edit: \(found(name) ?? name)")
        }
    }
    // (a mask nobody has named)
    if let number = english.wholeMatch(of: /Mask (\d+)/)?.1, let number = Int(number) { return String(localized: "Mask \(number)") }
    return english
}
