import LightCraftBridge
import SwiftUI

struct ColorSection: View {
    let editor: EditorModel
    let develop: Develop

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PanelRow(title: "White Balance") {
                Picker("White Balance", selection: Binding { develop.whiteBalance } set: { editor.library.run(.whiteBalance($0)) }) {
                    Text("As Shot").tag("asShot")
                    Text("Auto").tag("auto")
                    Text("Daylight").tag("daylight")
                    Text("Cloudy").tag("cloudy")
                    Text("Shade").tag("shade")
                    Text("Tungsten").tag("tungsten")
                    Text("Fluorescent").tag("fluorescent")
                    Text("Flash").tag("flash")
                    if develop.whiteBalance == "custom" { Text("Custom").tag("custom") }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("white-balance")
                AimButton(editor: editor, aim: .whiteBalance, title: "Pick a Neutral Spot", symbol: "eyedropper")
            }
            ControlList(editor: editor, develop: develop, section: .color)
        }
    }
}

struct MixerSection: View {
    let editor: EditorModel
    let develop: Develop
    let edits: Edits
    @State private var property = MixerProperty.hue

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if develop.blackAndWhite {
                HStack {
                    Button("Auto Mix", systemImage: "wand.and.sparkles") { editor.library.run(.autoBlackAndWhite) }.buttonStyle(.bordered)
                    Spacer()
                    AimButton(editor: editor, aim: .mixer(.lum), title: "Drag on the Photo", symbol: "hand.draw")
                }
                ControlList(editor: editor, develop: develop, section: .mixer, part: .blackAndWhite)
            } else {
                bands
                ForEach(develop.controls(.mixer).filter { $0.id.hasPrefix("mixer.\(editor.adjust.mixerBand).") }, id: \.id) {
                    ControlSlider(editor: editor, control: $0)
                }
                onPhoto
            }
            PointColorView(editor: editor, samples: edits.point_colors)
        }
        .onChange(of: property) { if case .mixer = editor.adjust.aim { editor.adjust.aim = .mixer(property) } }
    }

    private var bands: some View {
        HStack(spacing: 0) {
            ForEach(Array(MixerBand.names.enumerated()), id: \.element) { index, band in
                let isChosen = editor.adjust.mixerBand == band
                let isEdited = develop.controls.contains { $0.id.hasPrefix("mixer.\(band).") && $0.value != $0.defaultValue }
                Button { editor.adjust.mixerBand = band } label: {
                    VStack(spacing: 3) {
                        Circle().fill(MixerBand.color(index)).frame(width: 24, height: 24)
                            .overlay { Circle().stroke(.white, lineWidth: isChosen ? 2.5 : 0).padding(-3) }
                        Circle().fill(.secondary).frame(width: 4, height: 4).opacity(isEdited ? 1 : 0)
                    }
                    .frame(maxWidth: .infinity, minHeight: Design.row)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(translated(band.capitalized)))
                .accessibilityValue(isEdited ? Text("Edited") : Text(verbatim: ""))
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                .accessibilityIdentifier("band-\(band)")
            }
        }
    }

    private var onPhoto: some View {
        HStack {
            Picker("Drag on the Photo Changes", selection: $property) {
                Text("Hue").tag(MixerProperty.hue)
                Text("Saturation").tag(MixerProperty.sat)
                Text("Luminance").tag(MixerProperty.lum)
            }
            .pickerStyle(.segmented)
            AimButton(editor: editor, aim: .mixer(property), title: "Drag on the Photo", symbol: "hand.draw")
        }
    }
}

/// Up to eight colours picked from the photo, each changed on its own.
struct PointColorView: View {
    let editor: EditorModel
    let samples: [Edits.PointColor]
    @State private var live: LiveEdit
    /// Ahead of the engine's answer.
    @State private var dragged: [Edits.PointColor]?
    @State private var isSliding = false
    @State private var showsRange = false
    private var library: LibraryModel { editor.library }

    init(editor: EditorModel, samples: [Edits.PointColor]) {
        self.editor = editor
        self.samples = samples
        _live = State(initialValue: LiveEdit(library: editor.library))
    }

    private var index: Int { min(editor.adjust.pointColor, samples.count - 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                PartTitle("Point Color")
                Spacer()
                AimButton(editor: editor, aim: .pointColor, title: "Pick a Color", symbol: "eyedropper")
                    .disabled(samples.count >= 8)
                    .accessibilityIdentifier("point-color-pick")
            }
            if samples.isEmpty {
                Text("Pick a color in the photo to change only that color.").font(.footnote).foregroundStyle(Design.quiet)
            } else {
                swatches
                sliders
            }
        }
        .onChange(of: showsRange) { showRange() }
        .onChange(of: index) { showRange() }
        .onDisappear { if showsRange { editor.overlay = editor.adjust.restingOverlay } }
    }

    private var swatches: some View {
        HStack(spacing: 0) {
            ForEach(samples.indices, id: \.self) { i in
                Button { editor.adjust.pointColor = i } label: {
                    RoundedRectangle(cornerRadius: 6).fill(samples[i].color).frame(width: 28, height: 28)
                        .overlay { RoundedRectangle(cornerRadius: 8).stroke(.white, lineWidth: i == index ? 2.5 : 0).padding(-3) }
                        .frame(minWidth: 36, minHeight: Design.row)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Color \(i + 1)"))
                .accessibilityAddTraits(i == index ? .isSelected : [])
            }
            Spacer()
            Toggle("Show Range", systemImage: "eye", isOn: $showsRange).toggleStyle(.button).labelStyle(.iconOnly)
            Button("Delete Color", systemImage: "trash") {
                showsRange = false
                library.run(.deletePointColor(index))
            }
            .labelStyle(.iconOnly).buttonStyle(PanelIconStyle())
        }
    }

    @ViewBuilder private var sliders: some View {
        slider("Hue Shift", \.hue_shift)
        slider("Saturation Shift", \.sat_shift)
        slider("Luminance Shift", \.lum_shift)
        slider("Variance", \.variance)
        slider("Range", \.range, 0...100, neutral: 50)
        slider("Hue Range", \.hue_range, 0...100, neutral: 50)
        slider("Saturation Range", \.sat_range, 0...100, neutral: 50)
        slider("Luminance Range", \.lum_range, 0...100, neutral: 50)
    }

    private func slider(
        _ title: String.LocalizationValue, _ field: WritableKeyPath<Edits.PointColor, Double>, _ range: ClosedRange<Double> = -100...100, neutral: Double = 0
    ) -> some View {
        let shown = dragged ?? samples
        let index = index
        return ValueSlider(
            title: String(localized: title), value: shown.indices.contains(index) ? shown[index][keyPath: field] : neutral, range: range, neutral: neutral,
            onChange: { value in
                var all = dragged ?? samples
                guard all.indices.contains(index) else { return }
                all[index][keyPath: field] = value
                dragged = all
                guard !isSliding else { return live.step { .pointColors(all) } }
                live.run(.pointColors(all))
                settle()
            },
            onDrag: { begins in
                isSliding = begins
                if begins {
                    live.begin()
                } else {
                    live.end()
                    settle()
                }
            })
    }

    private func settle() {
        live.then {
            Task {
                try? await Task.sleep(for: .milliseconds(200))
                if !isSliding { dragged = nil }
            }
        }
    }

    private func showRange() {
        editor.overlay = showsRange && index >= 0 ? .pointColor(index: UInt8(index)) : editor.adjust.restingOverlay
    }
}

extension Edits.PointColor {
    /// The sampled colour (the engine keeps it in OKLCh).
    var color: Color {
        let a = chroma * cos(hue * .pi / 180), b = chroma * sin(hue * .pi / 180)
        let l = pow(lum + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m = pow(lum - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s = pow(lum - 0.0894841775 * a - 1.2914855480 * b, 3)
        return Color(
            .sRGBLinear, red: 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s, green: -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
            blue: -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
    }
}
