import LightCraftBridge
import SwiftUI

/// A slider of the engine's.
struct ControlSlider: View, Equatable {
    let editor: EditorModel
    let control: DevelopControl
    var title: String?
    /// While it is dragged, show what the slider looks at (edges for Masking…) instead of the photo.
    @AppStorage("edit.showsHelp") private var showsHelp = false

    nonisolated static func == (a: Self, b: Self) -> Bool { a.editor === b.editor && a.control == b.control && a.title == b.title }

    private var library: LibraryModel { editor.library }
    /// Kelvin is the only scale that is not even.
    private var isKelvin: Bool { control.id == "wb.temp" }

    var body: some View {
        let id = control.id
        ValueSlider(
            title: title ?? translated(control.label), value: control.value, range: control.min...control.max, neutral: control.defaultValue,
            step: control.step, decimals: Int(control.decimals), track: control.track.style,
            position: isKelvin ? { sliderPosition(id: id, value: $0) } : nil, valueAt: isKelvin ? { sliderValue(id: id, position: $0) } : nil,
            onChange: { library.set(id, to: $0) }, onDrag: drag, onReset: { library.reset(id) })
            .disabled(!control.works)
    }

    private func drag(_ begins: Bool) {
        if begins {
            library.beginDrag()
            if showsHelp {
                editor.overlay = .control(id: control.id)
            } else if ["light.whites", "light.blacks"].contains(control.id) {
                editor.overlay = .clipping
            }
        } else {
            library.endDrag()
            editor.overlay = editor.adjust.restingOverlay
        }
    }
}

/// The sliders of one part of a section, with a small title where the part needs one.
struct ControlList: View {
    let editor: EditorModel
    let develop: Develop
    let section: AdjustSection
    var part = AdjustPlace.Part.main
    var title: LocalizedStringKey?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title { PartTitle(title) }
            ForEach(develop.controls(section, part), id: \.id) { ControlSlider(editor: editor, control: $0).equatable() }
        }
    }
}

struct PartTitle: View {
    private let title: LocalizedStringKey
    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View {
        Text(title).font(.subheadline.bold()).foregroundStyle(Design.quiet).padding(.top, 10).accessibilityAddTraits(.isHeader)
    }
}

/// A small button of a panel: neutral, and as large as a finger needs.
struct PanelIconStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? .secondary : .quaternary)
            .frame(width: Design.row, height: Design.row)
            .contentShape(.rect)
            .opacity(configuration.isPressed ? 0.5 : 1)
            .hoverEffect()
    }
}

/// A row with a title and a control at its end.
struct PanelRow<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack {
            Text(title).font(.subheadline)
            Spacer(minLength: 8)
            content().lineLimit(1)
        }
        .frame(minHeight: Design.row)
    }
}

/// Starts and stops a tool on the photo.
struct AimButton: View {
    let editor: EditorModel
    let aim: Aim
    let title: LocalizedStringKey
    let symbol: String

    private var isOn: Bool { editor.adjust.aim == aim }

    var body: some View {
        Button { editor.adjust.aim = isOn ? nil : aim } label: {
            Image(systemName: symbol)
                .foregroundStyle(isOn ? Color.accentColor : .primary)
                .frame(width: Design.row, height: Design.row)
                .background(isOn ? Design.raised : .clear, in: .rect(cornerRadius: 10))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect()
        .help(title)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Hues of the mixer's bands, as the engine has them.
enum MixerBand {
    static let names = ["red", "orange", "yellow", "green", "aqua", "blue", "purple", "magenta"]
    private static let hues = [0.0, 30, 60, 120, 180, 225, 270, 315]

    static func color(_ band: Int, turned: Double = 0, saturation: Double = 0.8, brightness: Double = 0.85) -> Color {
        let hue = (hues[band % hues.count] + turned + 360).truncatingRemainder(dividingBy: 360)
        return Color(hue: hue / 360, saturation: saturation, brightness: brightness)
    }
}

extension SliderTrack {
    var style: AnyShapeStyle {
        let colors: [Color]
        switch self {
        case .plain, .centered: return AnyShapeStyle(Color.white.opacity(0.18))
        case .temperature: colors = [Color(hex: "#3a78d8"), Color(hex: "#9a9a9a"), Color(hex: "#e0b030")]
        case .tint: colors = [Color(hex: "#3aa040"), Color(hex: "#9a9a9a"), Color(hex: "#c040b0")]
        case .gradient(let from, let to): colors = [Color(hex: from), Color(hex: to)]
        case .hue(let band): colors = [-30.0, 0, 30].map { MixerBand.color(Int(band), turned: $0) }
        case .saturation(let band): colors = [MixerBand.color(Int(band), saturation: 0, brightness: 0.5), MixerBand.color(Int(band))]
        case .luminance(let band): colors = [MixerBand.color(Int(band), brightness: 0.15), MixerBand.color(Int(band), saturation: 0.45, brightness: 1)]
        case .rainbow: colors = (0...6).map { Color(hue: Double($0) / 6, saturation: 0.8, brightness: 0.85) }
        }
        return AnyShapeStyle(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
    }
}

extension Color {
    /// `#rrggbb`.
    init(hex: String) {
        let number = UInt32(hex.dropFirst(), radix: 16) ?? 0
        self.init(red: Double(number >> 16 & 255) / 255, green: Double(number >> 8 & 255) / 255, blue: Double(number & 255) / 255)
    }
}
