import SwiftUI

/// What can be done to a photo on an iPhone. Masks, removing and the finer colour tools need a larger screen: what was made with them on another device
/// is shown and kept here.
enum PhoneTool: String, CaseIterable, Identifiable {
    case presets, crop, light, color, effects, detail, versions, info
    var id: Self { self }

    /// The editor's tool behind it.
    var tool: EditTool {
        switch self {
        case .presets: .presets
        case .crop: .crop
        case .light, .color, .effects, .detail: .adjust
        case .versions: .history
        case .info: .info
        }
    }

    /// The part of the settings it changes, for a panel of sliders.
    var section: AdjustSection? {
        switch self {
        case .light: .light
        case .color: .color
        case .effects: .effects
        case .detail: .detail
        case .presets, .crop, .versions, .info: nil
        }
    }

    /// The one to open for a tool another device had open, or a link asks for. `nil`: there is none, or it is only the photo.
    init?(_ tool: EditTool) {
        switch tool {
        case .presets: self = .presets
        case .crop: self = .crop
        case .history: self = .versions
        case .info: self = .info
        case .adjust, .remove, .mask: return nil
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .presets: "Presets"
        case .crop: "Crop"
        case .light: "Light"
        case .color: "Color"
        case .effects: "Effects"
        case .detail: "Detail"
        case .versions: "Versions"
        case .info: "Info"
        }
    }

    var symbol: String {
        switch self {
        case .light: "sun.max"
        case .color: "thermometer.medium"
        case .effects: "sparkles"
        case .detail: "triangle"
        case .presets, .crop, .versions, .info: tool.symbol
        }
    }
}
