import SwiftUI
import UIKit

/// How the Pencil draws, and what the one in use can do.
struct PencilSettingsView: View {
    /// `nil` outside the editor.
    var pencil: PencilControl?
    @AppStorage(PencilSettings.firmnessKey) private var firmness = 0.0
    @AppStorage(PencilSettings.amountKey) private var amount = PencilSettings.usualAmount
    @AppStorage(PencilSettings.tiltKey) private var tiltWidens = false
    @AppStorage(PencilSettings.rollKey) private var rollTurns = true
    @AppStorage(PencilSettings.tapKey) private var tap = ""
    @AppStorage(PencilSettings.squeezeKey) private var squeeze = ""
    @State private var onlyPencil = PencilSettings.onlyPencilDraws
    /// Another number, another empty field.
    @State private var sheet = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Only Pencil Draws", isOn: $onlyPencil)
                        .onChange(of: onlyPencil) { UserDefaults.standard.set(onlyPencil, forKey: PencilSettings.onlyKey) }
                        .accessibilityIdentifier("pencil-only")
                } footer: {
                    Text("One finger moves the photo while a brush is in use. Off: one finger paints, two move the photo.").foregroundStyle(Design.quiet)
                }
                Section {
                    TryOutField(curve: curve, tiltWidens: tiltWidens).id(sheet).frame(height: 150).listRowInsets(EdgeInsets())
                        .overlay(alignment: .topLeading) { Text("Try It Here").font(.footnote).foregroundStyle(.white.opacity(0.75)).padding(10).allowsHitTesting(false) }
                        .overlay(alignment: .topTrailing) { Button("Clear") { sheet += 1 }.buttonStyle(.borderless).font(.footnote).padding(10) }
                    PressureGraph(curve: curve).frame(height: 90)
                    VStack(alignment: .leading) {
                        Text("Pressure Changes the Brush")
                        Slider(value: $amount, in: 0...1, step: 0.1) { Text("Pressure Changes the Brush") } minimumValueLabel: { Text("Off") } maximumValueLabel: { Text("Full") }
                            .accessibilityValue(Text(amount.formatted(.percent.precision(.fractionLength(0)))))
                            .accessibilityIdentifier("pencil-amount")
                    }
                    VStack(alignment: .leading) {
                        Text("Hand")
                        Slider(value: $firmness, in: -1...1, step: 0.1) { Text("Hand") } minimumValueLabel: { Text("Gentle") } maximumValueLabel: { Text("Firm") }
                            .disabled(amount == 0)
                            .accessibilityValue(Text(firmness.formatted(.number.precision(.fractionLength(0...1)))))
                            .accessibilityIdentifier("pencil-pressure")
                    }
                    Toggle("Tilt Widens the Brush", isOn: $tiltWidens)
                    Toggle("Roll Turns Gradients", isOn: $rollTurns)
                } header: {
                    Text("Pressure, Tilt and Roll")
                } footer: {
                    Text("Pressure changes how wide and how strongly a mask's brush paints. The Remove brush and a finger always paint fully.").foregroundStyle(Design.quiet)
                }
                Section {
                    gesture("Double-Tap", $tap, UIPencilInteraction.preferredTapAction).accessibilityIdentifier("pencil-tap")
                    gesture("Squeeze", $squeeze, UIPencilInteraction.preferredSqueezeAction)
                } header: {
                    Text("Gestures")
                } footer: {
                    Text("As in Settings follows Settings › Apple Pencil. Where a tool has no eraser or palette, those show the photo without its edits. Everything the gestures do is also in the tool's panel.").foregroundStyle(Design.quiet)
                }
                if let pencil {
                    Section {
                        ForEach(PencilControl.Skill.allCases, id: \.self) { skill in
                            let isSeen = pencil.skills.contains(skill)
                            // (a label as the value of `LabeledContent` makes the row several times too high)
                            HStack {
                                Text(title(skill))
                                Spacer()
                                Text(isSeen ? "Works" : "Not Seen Yet").foregroundStyle(.secondary)
                                Image(systemName: isSeen ? "checkmark.circle.fill" : "circle.dotted")
                                    .foregroundStyle(isSeen ? Color.green : .secondary).accessibilityHidden(true)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    } header: {
                        Text("Your Pencil")
                    } footer: {
                        Text(
                            "Seen since this photo was opened. Pressure needs Apple Pencil 1, 2 or Pro; hover needs Pencil 2, Pro or USB-C and an iPad that supports it; double-tap needs Pencil 2 or Pro; squeeze and roll need Pencil Pro."
                        )
                        .foregroundStyle(Design.quiet)
                    }
                }
            }
            .navigationTitle("Apple Pencil")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private var curve: PressureCurve { PressureCurve(firmness: firmness, amount: amount) }

    private func title(_ skill: PencilControl.Skill) -> LocalizedStringKey {
        switch skill {
        case .pressure: "Pressure"
        case .hover: "Hover"
        case .roll: "Roll"
        case .doubleTap: "Double-Tap"
        case .squeeze: "Squeeze"
        }
    }

    private func gesture(_ title: LocalizedStringKey, _ choice: Binding<String>, _ preferred: UIPencilPreferredAction) -> some View {
        Picker(title, selection: choice) {
            Text("As in Settings (\(preferred == .runSystemShortcut ? String(localized: "Shortcut") : name(PencilAction(preferred))))").tag("")
            Divider()
            ForEach(PencilAction.allCases) { Text(name($0)).tag($0.rawValue) }
        }
    }

    private func name(_ action: PencilAction) -> String {
        switch action {
        case .toggleEraser: String(localized: "Paint or Erase")
        case .previousTool: String(localized: "Last Tool")
        case .showPalette: String(localized: "Brush Palette")
        case .showOriginal: String(localized: "Show Original")
        case .undo: String(localized: "Undo")
        case .nothing: String(localized: "Off")
        }
    }
}

/// How wide the brush is, from no pressure on the left to all on the right.
private struct PressureGraph: View {
    let curve: PressureCurve

    var body: some View {
        Canvas { context, size in
            var line = Path()
            for step in 0...60 {
                let x = Double(step) / 60, p = CGPoint(x: x * size.width, y: (1 - Brush.radius(1, pressure: curve.paint(x))) * (size.height - 4) + 2)
                if step == 0 { line.move(to: p) } else { line.addLine(to: p) }
            }
            context.stroke(line, with: .color(.accentColor), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        }
        .accessibilityHidden(true)
    }
}
