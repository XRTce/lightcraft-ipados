import SwiftUI

/// Own names for the colour labels, and sets of them for different work.
struct LabelNamesView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var names: [String: String] = [:]
    @State private var sets = Sets(sets: [], current: nil)
    @State private var naming = false
    @State private var name = ""
    @FocusState private var focus: String?

    private nonisolated struct Sets: Decodable, Sendable {
        nonisolated struct One: Decodable, Identifiable, Sendable { let name: String; let names: [String]; let builtin: Bool; var id: String { name } }
        var sets: [One]
        var current: String?
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(PhotoActions.labels, id: \.self) { label in
                        HStack {
                            Image(systemName: "circle.fill").foregroundStyle(Color(uiColor: .label(label))).accessibilityHidden(true)
                            TextField(PhotoActions.colorName(ofLabel: label), text: Binding { names[label] ?? "" } set: { names[label] = $0 })
                                .focused($focus, equals: label)
                                .onSubmit { Task { await save() } }
                                .accessibilityLabel(PhotoActions.colorName(ofLabel: label))
                                .accessibilityIdentifier("label-name-\(label)")
                        }
                    }
                } footer: {
                    Text("The names appear in menus and are written into metadata files. An empty name is the color's own.").foregroundStyle(Design.quiet)
                }
                Section("Sets") {
                    ForEach(sets.sets) { set in
                        Button { Task { await change(.applyLabelSet(set.name)) } } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(verbatim: set.name).foregroundStyle(Color.primary)
                                    let own = set.names.filter { !$0.isEmpty }
                                    if !own.isEmpty { Text(verbatim: own.formatted(.list(type: .and))).font(.footnote).foregroundStyle(Color.secondary) }
                                }
                                Spacer()
                                if sets.current == set.name { Image(systemName: "checkmark").fontWeight(.semibold) }
                            }
                            .contentShape(.rect)
                        }
                        .accessibilityAddTraits(sets.current == set.name ? .isSelected : [])
                        .deleteDisabled(set.builtin)
                    }
                    .onDelete { at in for index in at { let set = sets.sets[index]; Task { await change(.deleteLabelSet(set.name)) } } }
                    Button("Save These Names as a Set…", systemImage: "plus") { Task { await save(); name = ""; naming = true } }
                        .disabled(sets.current != nil && names == saved)
                }
            }
            .navigationTitle("Color Label Names")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { Task { await save(); dismiss() } }.accessibilityIdentifier("label-names-done")
                }
            }
            .alert("Save These Names as a Set", isPresented: $naming) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Save") { Task { await change(.saveLabelSet(name)) } }
            }
        }
        .presentationSizing(.form)
        .task { await read() }
        .onChange(of: focus) { Task { await save() } }
    }

    @State private var saved: [String: String] = [:]

    private func read() async {
        if let all: [LabelNames.Name] = await library.ask(.labelNames) {
            LabelNames.set(all)
            saved = Dictionary(all.map { ($0.label, $0.custom ?? "") }) { $1 }
            names = saved
        }
        if let answer: Sets = await library.ask(.labelSets) { sets = answer }
    }

    private func save() async {
        guard names != saved else { return }
        await change(.setLabelNames(names))
    }

    private func change(_ call: Call) async {
        await library.run(call).value
        await read()
    }
}
