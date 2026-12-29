import LightCraftBridge
import SwiftUI

/// `keyword.sets`: nine keywords at a time, one tap or ⌥1 to ⌥9 away. The first set is the last used ones.
nonisolated struct KeywordSets: Decodable, Equatable, Sendable {
    nonisolated struct One: Decodable, Equatable, Identifiable, Sendable { let name: String; let keywords: [String]; var id: String { name } }
    let sets: [One]
    let current: String
    /// Of the set in use; empty where a place is free.
    let keywords: [String]

    /// The engine's own set, which cannot be changed.
    static let recent = "Recent Keywords"
    static func title(_ name: String) -> String { name == recent ? String(localized: "Recent Keywords") : name }
}

/// In Info: the set in use as buttons that give the photos a keyword or take it from them.
struct KeywordSetBar: View {
    let info: PhotoInfo
    let ids: [UInt64]
    @Environment(LibraryModel.self) private var library
    @State private var sets: KeywordSets?
    @State private var favorites: [String] = []
    @State private var edits = false

    private func isOn(_ keyword: String) -> Bool { info.keywords.contains { $0.path.caseInsensitiveCompare(keyword) == .orderedSame && $0.photos == info.count } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Menu {
                    Picker("Keyword Set", selection: Binding { sets?.current ?? "" } set: { change(.useKeywordSet($0)) }) {
                        ForEach(sets?.sets ?? []) { Text(KeywordSets.title($0.name)).tag($0.name) }
                    }
                    Button("Edit Keyword Sets…", systemImage: "pencil") { edits = true }
                } label: {
                    HStack(spacing: 4) {
                        Text(KeywordSets.title(sets?.current ?? KeywordSets.recent))
                        Image(systemName: "chevron.up.chevron.down").imageScale(.small)
                    }
                    .font(.subheadline)
                    .frame(minHeight: Design.row)
                    .contentShape(.rect)
                }
                .accessibilityIdentifier("keyword-set")
                Spacer()
                if !favorites.isEmpty {
                    Button { library.run(.toggleKeywordShortcut(of: ids)) } label: {
                        Image(systemName: favorites.allSatisfy(isOn) ? "star.fill" : "star").frame(width: Design.row, height: Design.row).contentShape(.rect)
                    }
                    .accessibilityLabel("Favorite Keywords: \(favorites.map(Keywords.shown).formatted())")
                    .accessibilityAddTraits(favorites.allSatisfy(isOn) ? .isSelected : [])
                }
            }
            if let sets, sets.keywords.contains(where: { !$0.isEmpty }) {
                FlowLayout(spacing: 6) {
                    ForEach(Array(sets.keywords.enumerated()), id: \.offset) { slot, keyword in
                        if !keyword.isEmpty { button(keyword, slot: slot + 1) }
                    }
                }
            } else if sets != nil {
                Text("Keywords you add appear here, to use again.").font(.footnote).foregroundStyle(Design.quiet)
            }
        }
        .background { keys }
        .task(id: info.keywords) { await load() }
        .sheet(isPresented: $edits, onDismiss: { Task { await load() } }) { KeywordSetsView() }
    }

    private func button(_ keyword: String, slot: Int) -> some View {
        let on = isOn(keyword)
        return Button { library.run(.toggleKeyword(inSlot: slot, of: ids)) } label: {
            Text(Keywords.shown(keyword).split(separator: "›").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? keyword)
                .keywordChip(on ? AnyShapeStyle(Color.accentColor.opacity(0.35)) : AnyShapeStyle(.quaternary.opacity(0.4)))
        }
        .buttonStyle(.plain)
        .hoverEffect()
        .keyboardShortcut(KeyEquivalent(Character("\(slot)")), modifiers: .option)
        .accessibilityLabel(Keywords.shown(keyword))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var keys: some View {
        ZStack {
            Button("Next Keyword Set") { change(.nextKeywordSet) }.keyboardShortcut("0", modifiers: .option)
            Button("Previous Keyword Set") { change(.previousKeywordSet) }.keyboardShortcut("0", modifiers: [.option, .shift])
        }
        .invisibleKeys()
    }

    private func change(_ call: Call) {
        Task {
            await library.run(call).value
            await load()
        }
    }

    private func load() async {
        guard let engine = library.engine else { return }
        await library.report {
            sets = try await engine.ask(.keywordSets)
            favorites = try await engine.keywordMarks().shortcut
        }
    }
}

/// The sets, to make, change and delete.
struct KeywordSetsView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var sets: KeywordSets?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(sets?.sets ?? []) { set in
                        if set.name == KeywordSets.recent {
                            row(set)
                        } else {
                            NavigationLink { KeywordSetForm(set: set) { await load() } } label: { row(set) }
                                .swipeActions { Button("Delete", role: .destructive) { change(.deleteKeywordSet(set.name)) } }
                                .contextMenu { Button("Delete", systemImage: "trash", role: .destructive) { change(.deleteKeywordSet(set.name)) } }
                        }
                    }
                } footer: {
                    Text("A set holds nine keywords for one kind of work. In Info they are buttons, and with a keyboard Option-1 to Option-9. Option-0 goes to the next set.").foregroundStyle(Design.quiet)
                }
                NavigationLink { KeywordSetForm(set: nil) { await load() } } label: { Label("New Set…", systemImage: "plus") }
                    .accessibilityIdentifier("keyword-set-new")
            }
            .navigationTitle("Keyword Sets")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .task { await load() }
    }

    private func row(_ set: KeywordSets.One) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(KeywordSets.title(set.name))
                if set.name == sets?.current { Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityLabel("In Use") }
            }
            let words = set.keywords.filter { !$0.isEmpty }.map(Keywords.shown)
            Text(words.isEmpty ? String(localized: "Empty") : words.formatted()).font(.footnote).foregroundStyle(Design.quiet).lineLimit(2)
        }
    }

    private func change(_ call: Call) {
        Task {
            await library.run(call).value
            await load()
        }
    }

    private func load() async { sets = await library.ask(.keywordSets) }
}

private struct KeywordSetForm: View {
    let set: KeywordSets.One?
    let saved: () async -> Void
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var keywords = Array(repeating: "", count: 9)

    var body: some View {
        Form {
            TextField("Name", text: $name).accessibilityIdentifier("keyword-set-name")
            Section {
                ForEach(0..<9, id: \.self) { slot in
                    HStack {
                        Text(slot + 1, format: .number).foregroundStyle(Design.quiet).monospacedDigit().accessibilityHidden(true)
                        TextField("Keyword", text: $keywords[slot]).autocorrectionDisabled().accessibilityLabel("Keyword \(slot + 1)")
                            .accessibilityIdentifier("keyword-slot-\(slot + 1)")
                    }
                }
            } footer: {
                Text("Travel > Alps puts Alps inside Travel.").foregroundStyle(Design.quiet)
            }
        }
        .navigationTitle(set.map { $0.name } ?? String(localized: "New Set"))
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await save() } }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty).accessibilityIdentifier("keyword-set-save")
            }
        }
        .onAppear {
            guard let set else { return }
            name = set.name
            for (slot, keyword) in set.keywords.prefix(9).enumerated() { keywords[slot] = keyword.replacing("|", with: " > ") }
        }
    }

    private func save() async {
        // (an empty place stays one, so the others keep their number)
        let typed = keywords.map { Keywords.typed($0.replacing(",", with: " ")).first ?? "" }
        var done = false
        await library.report {
            try await library.engine?.run(.saveKeywordSet(name.trimmingCharacters(in: .whitespaces), typed, replacing: set?.name))
            done = true
        }
        await saved()
        if done { dismiss() }
    }
}
