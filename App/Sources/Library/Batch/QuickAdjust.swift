import SwiftUI

/// Makes all chosen photos a little brighter, warmer…, each from where it is.
struct QuickAdjustView: View {
    @Environment(LibraryModel.self) private var library

    struct Control: Identifiable {
        let id: String
        let title: LocalizedStringKey
        let small: Double
        let large: Double
        /// What VoiceOver and the label say of the steps.
        let decimals: Int
    }

    static let controls = [
        Control(id: "light.exposure", title: "Exposure", small: 0.25, large: 1, decimals: 2),
        Control(id: "light.contrast", title: "Contrast", small: 5, large: 20, decimals: 0),
        Control(id: "light.highlights", title: "Highlights", small: 5, large: 20, decimals: 0),
        Control(id: "light.shadows", title: "Shadows", small: 5, large: 20, decimals: 0),
        Control(id: "light.whites", title: "Whites", small: 5, large: 20, decimals: 0),
        Control(id: "light.blacks", title: "Blacks", small: 5, large: 20, decimals: 0),
        Control(id: "wb.temp", title: "Temperature", small: 100, large: 500, decimals: 0),
        Control(id: "wb.tint", title: "Tint", small: 2, large: 10, decimals: 0),
        Control(id: "color.vibrance", title: "Vibrance", small: 5, large: 20, decimals: 0),
        Control(id: "color.saturation", title: "Saturation", small: 5, large: 20, decimals: 0),
        Control(id: "effects.clarity", title: "Clarity", small: 5, large: 20, decimals: 0),
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                HStack {
                    Text("Adjust ^[\(library.state.selection.ids.count) Photo](inflect: true)").font(.headline)
                    Spacer()
                    Button("Undo", systemImage: "arrow.uturn.backward") { library.run(.undo) }
                        .labelStyle(.iconOnly)
                        .frame(width: Design.row, height: Design.row)
                        .disabled(library.history.undo == nil)
                    Button("Auto Adjust", systemImage: "wand.and.sparkles") { library.run(.autoSettings(nil)) }
                        .labelStyle(.iconOnly)
                        .frame(width: Design.row, height: Design.row)
                }
                ForEach(Self.controls) { control in
                    HStack(spacing: 4) {
                        Text(control.title).frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
                        step(control, -control.large, "minus.square.fill")
                        step(control, -control.small, "minus")
                        step(control, control.small, "plus")
                        step(control, control.large, "plus.square.fill")
                    }
                }
            }
            .padding()
        }
        .scrollBounceBehavior(.basedOnSize)
        .buttonStyle(.bordered)
        .frame(minWidth: 340, idealWidth: 380, idealHeight: 560)
    }

    private func step(_ control: Control, _ delta: Double, _ symbol: String) -> some View {
        Button { library.run(.quickAdjust(control.id, by: delta)) } label: {
            Image(systemName: symbol).frame(width: 24, height: 28)
        }
        .frame(minWidth: Design.row, minHeight: Design.row)
        .accessibilityLabel(control.title)
        .accessibilityValue(delta.formatted(.number.sign(strategy: .always()).precision(.fractionLength(control.decimals))))
        .accessibilityIdentifier("quick-\(control.id)-\(delta > 0 ? "up" : "down")\(abs(delta) == control.large ? "-large" : "")")
    }
}
