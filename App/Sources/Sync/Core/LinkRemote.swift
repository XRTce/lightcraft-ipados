import Foundation

/// Something a remote control asks a device to do. Words and not an enumeration: a device ignores what it does not know yet, instead of failing at
/// the whole message.
nonisolated struct LinkAsk: Codable, Sendable, Equatable {
    /// `value` pixels, the longer side of the picture; 0: no longer.
    static let watch = "watch"
    /// Open a photo, if none is.
    static let open = "open"
    /// `value` photos on (1) or back (-1).
    static let step = "step"
    /// `value` stars.
    static let rate = "rate"
    /// `name`: `pick`, `reject` or `none`.
    static let flag = "flag"
    /// `name`: `red`…, or `none`.
    static let label = "label"
    static let undo = "undo", redo = "redo", auto = "auto"
    /// The unedited photo while `value` is 1.
    static let before = "before"
    /// A slider, `name`, is held; it goes to `value`; it is let go. Together one step to undo.
    static let hold = "hold", set = "set", letGo = "letGo"
    static let reset = "reset"

    var what: String
    var name: String?
    var value: Double?
    init(_ what: String, _ name: String? = nil, _ value: Double? = nil) { (self.what, self.name, self.value) = (what, name, value) }
}

/// What a remote control shows of the device it controls. What is added later has to be optional.
nonisolated struct LinkRemote: Codable, Sendable, Equatable {
    nonisolated struct Slider: Codable, Sendable, Equatable, Identifiable {
        let id: String
        /// English, for the other device to translate.
        var label: String
        var value: Double, min: Double, max: Double, neutral: Double, step: Double
        var decimals: Int
        /// `nil`: yes.
        var works: Bool?
    }

    /// `nil`: no photo is open.
    var name: String?
    /// The person allows it there.
    var isAllowed = true
    var rating = 0
    var flag = "none"
    var label: String?
    var canUndo = false, canRedo = false
    /// `nil`: it can't show the unedited photo.
    var showsBefore: Bool?
    var sliders: [Slider] = []

    /// The sliders a small screen has room for, in their order. (Of the two for temperature a photo has one.)
    static let sliderIDs = [
        "light.exposure", "light.contrast", "light.highlights", "light.shadows", "light.whites", "light.blacks", "wb.temp", "wb.tempRel", "wb.tint", "color.vibrance", "color.saturation",
        "effects.texture", "effects.clarity", "effects.dehaze",
    ]
}
