import LightCraftBridge
import SwiftUI

/// A filter chosen from what the library has: cameras, lenses, people…, with how many photos each has.
struct FacetRow: View {
    let field: String
    let title: String
    @Environment(LibraryModel.self) private var library

    var body: some View {
        NavigationLink {
            FacetList(field: field, title: title)
        } label: {
            LabeledContent(title) {
                Text(library.state.filter[field].string ?? String(localized: "Any")).lineLimit(1)
            }
        }
        .accessibilityIdentifier("facet-\(field)")
    }
}

private struct FacetList: View {
    let field: String
    let title: String
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var values: [FacetValue]?
    @State private var search = ""

    private var chosen: String? { library.state.filter[field].string }

    var body: some View {
        List {
            Section {
                row(String(localized: "Any"), nil, isOn: chosen == nil) { choose(nil) }
                ForEach((values ?? []).filter { search.isEmpty || $0.value.localizedStandardContains(search) }, id: \.value) { value in
                    row(value.value, Int(value.photos), isOn: chosen?.caseInsensitiveCompare(value.value) == .orderedSame) { choose(value.value) }
                }
            } footer: {
                if values?.isEmpty == true { Text("No photo in the library says.").foregroundStyle(Design.quiet) }
            }
        }
        .overlay { if values == nil { ProgressView() } }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: (values?.count ?? 0) > 12 ? .always : .automatic))
        .task { await library.report { values = try await library.engine?.facetValues(field) } }
    }

    private func row(_ text: String, _ count: Int?, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(verbatim: text).foregroundStyle(Color.primary)
                Spacer()
                if let count { Text(count, format: .number).foregroundStyle(Color.secondary) }
                Image(systemName: "checkmark").opacity(isOn ? 1 : 0).fontWeight(.semibold)
            }
            .contentShape(.rect)
        }
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier("facet-value")
    }

    private func choose(_ value: String?) {
        library.run(.filter([field: JSON(value)]))
        dismiss()
    }
}
