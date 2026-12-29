import LightCraftBridge
import SwiftUI

/// A slider in a form, with its value.
struct NumberSlider: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    var unit = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) { Text(value.formatted(.number.precision(.fractionLength(0...1))) + unit).monospacedDigit() }
                .accessibilityHidden(true)
            Slider(value: $value, in: range, step: range.upperBound - range.lowerBound >= 50 ? 1 : 0.1) { Text(title) }
                .accessibilityValue(Text(value.formatted(.number.precision(.fractionLength(0...1))) + unit))
        }
    }
}

/// A number the person types, kept inside `range`.
struct NumberField: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    @State private var typed: Double?
    @FocusState private var focused: Bool

    var body: some View {
        LabeledContent(title) {
            TextField(title, value: $typed, format: .number.grouping(.never))
                .multilineTextAlignment(.trailing)
                .keyboardType(.decimalPad)
                .focused($focused)
                .onSubmit(take)
                .frame(maxWidth: 120)
        }
        .onAppear { typed = value }
        .onChange(of: value) { if !focused { typed = value } }
        .onChange(of: focused) { if !focused { take() } }
        .onChange(of: typed) {
            // (what is out of range while typing is on its way to a longer number)
            if focused, let typed, range.contains(typed) { value = typed }
        }
    }

    private func take() {
        if let typed { value = typed.clamped(to: range) }
        typed = value
    }
}

/// A file-name template with its tags in a menu and what it makes of a photo.
struct NameTemplateField: View {
    let title: LocalizedStringKey
    @Binding var template: String
    /// Of the library, or else a file of an import by name and capture time.
    var photo: UInt64?
    var file: (name: String, captured: String?)?
    var start = 1
    @Environment(LibraryModel.self) private var library
    @State private var tokens: [Token] = []

    private nonisolated struct Tokens: Decodable { let tokens: [Token] }
    private nonisolated struct Token: Decodable, Hashable { let tag: String; let meaning: String }

    private var example: String {
        let known = photo.flatMap { id in library.photos.first { $0.id == id } }
        return nameExample(
            template: template.isEmpty ? "{name}" : template, name: known?.name ?? file?.name, captured: known?.captured ?? file?.captured, number: UInt32(clamping: start))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                TextField(title, text: $template).textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityIdentifier("name-template")
                Menu("Insert", systemImage: "plus.circle") {
                    ForEach(tokens, id: \.self) { token in Button("\(token.tag)  \(token.meaning)") { template += token.tag } }
                }
                .labelStyle(.iconOnly)
                .frame(minWidth: Design.row, minHeight: Design.row)
            }
            Text("Example: \(example)").font(.footnote).foregroundStyle(Design.quiet).accessibilityIdentifier("name-example")
        }
        .task { tokens = await library.ask(.nameTokens, as: Tokens.self)?.tokens ?? [] }
    }
}

extension View {
    /// The bar over a preview with a form beside it: one color across both, or the bar shows where they meet.
    func barAcrossPreviewAndForm() -> some View {
        toolbarBackground(Color(.systemGroupedBackground), for: .navigationBar).toolbarBackgroundVisibility(.visible, for: .navigationBar)
    }

    /// A form beside a preview: beside another view the system leaves its rows without a margin on that side.
    func formBesidePreview() -> some View { contentMargins(.horizontal, 20, for: .scrollContent) }
}

/// A menu as a row of a form. (A plain `Menu` opens only when its words are touched, and the rest of the row is dead.)
struct RowMenu<Items: View>: View {
    let title: LocalizedStringKey
    var symbol: String?
    @ViewBuilder let items: Items

    var body: some View {
        Menu { items } label: {
            ZStack { if let symbol { Label(title, systemImage: symbol) } else { Text(title) } }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        }
    }
}
