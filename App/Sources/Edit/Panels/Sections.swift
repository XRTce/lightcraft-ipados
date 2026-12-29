import LightCraftBridge
import SwiftUI

struct LightSection: View {
    let editor: EditorModel
    let develop: Develop
    let edits: Edits

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ControlList(editor: editor, develop: develop, section: .light)
            Toggle("HDR", isOn: Binding { edits.isHDR } set: { editor.library.run(.hdr($0)) }).font(.subheadline).frame(minHeight: Design.row)
            if edits.isHDR {
                Text("Highlights brighter than white are kept for HDR exports. This view and SDR exports use the SDR sliders below.")
                    .font(.footnote).foregroundStyle(Design.quiet)
                ControlList(editor: editor, develop: develop, section: .light, part: .hdr)
            }
        }
    }
}

struct EffectsSection: View {
    let editor: EditorModel
    let develop: Develop

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ControlList(editor: editor, develop: develop, section: .effects)
            ControlList(editor: editor, develop: develop, section: .effects, part: .vignette, title: "Vignette")
            PanelRow(title: "Style") {
                Picker("Vignette Style", selection: style) {
                    Text("Protect Highlights").tag("highlightPriority")
                    Text("Protect Colors").tag("colorPriority")
                    Text("Paint Over").tag("paintOverlay")
                }
                .labelsHidden().fixedSize()
            }
            ControlList(editor: editor, develop: develop, section: .effects, part: .grain, title: "Grain")
        }
    }

    private var style: Binding<String> {
        Binding { develop.vignetteStyle } set: {
            editor.library.run(.merge(["vignette": ["style": JSON($0)]], label: "Vignette Style"))
        }
    }
}

struct GeometrySection: View {
    let editor: EditorModel
    let develop: Develop
    /// What the engine says about a correction that did less than its name.
    @State private var note: String?
    private var library: LibraryModel { editor.library }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PanelRow(title: "Perspective") {
                Picker("Perspective", selection: mode) {
                    Text("Off").tag("off")
                    Text("Auto").tag("auto")
                    Text("Level").tag("level")
                    Text("Vertical").tag("vertical")
                    Text("Full").tag("full")
                    Text("Guided…").tag("guided")
                }
                .labelsHidden()
                .accessibilityIdentifier("perspective")
            }
            if let note { Text(note).font(.footnote).foregroundStyle(Design.quiet) }
            ControlList(editor: editor, develop: develop, section: .geometry)
            Toggle("Keep the Crop Inside the Photo", isOn: Binding { develop.constrainCrop } set: { library.run(.constrainsCrop($0)) })
                .font(.subheadline).frame(minHeight: Design.row)
        }
        .onChange(of: develop.photo) { note = nil }
    }

    private nonisolated struct Correction: Decodable, Sendable { var note: String? }

    private var mode: Binding<String> {
        Binding { develop.upright } set: { mode in
            // Its lines are drawn in the crop tool.
            guard mode != "guided" else { return editor.tool = .crop }
            Task {
                let result = await library.ask(.upright(mode), as: Correction.self)
                note = result?.note.map(translated)
            }
        }
    }
}

struct CalibrationSection: View {
    let editor: EditorModel
    let develop: Develop
    let edits: Edits
    private var library: LibraryModel { editor.library }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ControlList(editor: editor, develop: develop, section: .calibration)
            HStack {
                PartTitle("Channel Mixer")
                Spacer()
                Button("Swap Red and Blue", systemImage: "arrow.left.arrow.right") { library.run(.swapRedAndBlue) }
                    .labelStyle(.iconOnly).buttonStyle(PanelIconStyle())
                AimButton(editor: editor, aim: .mixerNeutral, title: "Pick a Neutral Spot", symbol: "eyedropper")
            }
            ControlList(editor: editor, develop: develop, section: .calibration, part: .channelMixer)
            Toggle("Infrared Colors from the Camera", isOn: Binding { edits.infrared ?? false } set: { library.run(.infrared($0)) })
                .font(.subheadline).frame(minHeight: Design.row)
        }
    }
}

/// A photographed film negative, turned into a positive.
struct NegativeSection: View {
    let editor: EditorModel
    let develop: Develop
    let edits: Edits
    private static let choices = filmChoices()
    private var library: LibraryModel { editor.library }

    private nonisolated struct Conversion: Decodable, Sendable { var notMeasured: String? }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Convert Negative", isOn: Binding { edits.isNegative } set: { set(["on": JSON($0)]) }).font(.subheadline)
                .frame(minHeight: Design.row)
            if edits.isNegative {
                choice("Film", "preset", Self.choices.films, standard: nil)
                ControlList(editor: editor, develop: develop, section: .negative)
                Toggle("Advanced", isOn: Binding { isAdvanced } set: { set(["advanced": JSON($0)]) }).font(.subheadline).frame(minHeight: Design.row)
                if isAdvanced { advanced }
                Button("Measure Again", systemImage: "gauge.with.dots.needle.33percent") { set(["measure": true]) }.font(.subheadline).frame(minHeight: Design.row)
                if library.state.selection.ids.count > 1 {
                    Button("Measure Selected Photos as One Roll", systemImage: "film.stack", action: measureRoll).font(.subheadline).frame(minHeight: Design.row)
                    Text("Every selected frame then gets the same measurement, so a roll of film keeps one look.").font(.footnote).foregroundStyle(Design.quiet)
                }
            } else if !develop.controls(.negative).allSatisfy({ $0.value == $0.defaultValue }) {
                Text("The settings below are kept until you convert again.").font(.footnote).foregroundStyle(Design.quiet)
            }
        }
    }

    private nonisolated struct Roll: Decodable, Sendable {
        nonisolated struct Skipped: Decodable, Sendable { let id: UInt64; let reason: String }
        let skipped: [Skipped]
    }

    private func measureRoll() {
        Task {
            guard let roll = await library.ask(.measureRoll, as: Roll.self), !roll.skipped.isEmpty else { return }
            let names = roll.skipped.map { skipped in "\(library.photos.first { $0.id == skipped.id }?.name ?? ""): \(skipped.reason)" }
            library.failure = String(localized: "Some photos could not be measured:") + "\n" + names.joined(separator: "\n")
        }
    }

    private var isAdvanced: Bool { edits.negative?["advanced"].bool ?? false }

    @ViewBuilder private var advanced: some View {
        choice("Tone", "tone", Self.choices.tones, standard: "Film's Own")
        choice("Colors", "look", Self.choices.looks, standard: "Film's Own")
        choice("White Balance", "wb", Self.choices.whiteBalances.filter { $0 != "as_is" }, standard: "As Shot")
        PanelRow(title: "Film Base") {
            clearButton("base", "clearBase")
            AimButton(editor: editor, aim: .filmBase, title: "Pick the Film Base", symbol: "eyedropper")
        }
        PanelRow(title: "Gray Point") {
            clearButton("gray", "clearGray")
            AimButton(editor: editor, aim: .filmGray, title: "Pick a Gray Spot", symbol: "eyedropper.halffull")
        }
        PanelRow(title: "Balance") {
            Picker("Balance", selection: Binding { edits.negative?["measure_neutral"].bool ?? true } set: { set(["balance": $0 ? "neutral" : "scene"]) }) {
                Text("Neutral").tag(true)
                Text("Keep the Scene's Color").tag(false)
            }
            .labelsHidden()
        }
        ControlList(editor: editor, develop: develop, section: .negative, part: .advanced)
    }

    @ViewBuilder private func clearButton(_ field: String, _ parameter: String) -> some View {
        if !(edits.negative?[field].array.isEmpty ?? true) { Button("Clear") { set([parameter: true]) }.font(.subheadline) }
    }

    /// `standard`: the name of "" (what the film brings).
    private func choice(_ title: LocalizedStringKey, _ field: String, _ names: [String], standard: LocalizedStringKey?) -> some View {
        PanelRow(title: title) {
            Picker(title, selection: Binding { edits.negative?[field].string ?? "" } set: { set([field: JSON($0)]) }) {
                if let standard { Text(standard).tag("") }
                ForEach(names, id: \.self) { Text(verbatim: $0.replacing("_", with: " ").capitalized).tag($0) }
            }
            .labelsHidden()
        }
    }

    /// The engine converts also a scan it could not measure, and says so.
    private func set(_ parameters: [String: JSON]) {
        Task {
            var all = parameters
            if all["on"] == nil { all["on"] = JSON(edits.isNegative) }
            if let why = await library.ask(.negative(all), as: Conversion.self)?.notMeasured { library.failure = why }
        }
    }
}
