import LightCraftBridge
import SwiftUI

/// The photo's saved versions and every step of its editing.
struct HistoryPanel: View {
    let editor: EditorModel
    @State private var history: PhotoHistory?
    @State private var isNaming = false
    @State private var renaming: Int?
    @State private var name = ""
    @State private var deleting: Int?
    @State private var isClearing = false
    private var library: LibraryModel { editor.library }

    /// What the lists depend on.
    private struct Key: Equatable { let photo: UInt64?; let active: UInt64?; let history: EditHistory }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                PanelSection(String(localized: "Versions"), id: "versions", isOpen: true) { versions } accessory: {
                    Button("Save Version", systemImage: "plus") {
                        name = Date.now.formatted(date: .abbreviated, time: .shortened)
                        isNaming = true
                    }
                    .labelStyle(.iconOnly).buttonStyle(PanelIconStyle())
                    .accessibilityIdentifier("version-add")
                }
                Divider()
                PanelSection(String(localized: "History"), id: "history", isOpen: true) { steps } accessory: {
                    let last = (history?.history.count ?? 0) - 1
                    Group {
                        // (down the list are the older steps)
                        Button("Previous Step", systemImage: "chevron.down") { change(.stepBack) }
                            .disabled((history?.cursor ?? 0) <= 0).accessibilityIdentifier("history-previous")
                        Button("Next Step", systemImage: "chevron.up") { change(.stepForward) }
                            .disabled(history?.cursor.map { $0 >= last } ?? true).accessibilityIdentifier("history-next")
                        Button("Clear History", systemImage: "trash") { isClearing = true }.disabled(last < 0)
                    }
                    .labelStyle(.iconOnly).buttonStyle(PanelIconStyle())
                }
            }
            .padding(.bottom, 24)
        }
        .remembersScroll("history")
        .task(id: Key(photo: editor.photo, active: library.develop?.photo, history: library.history)) { await load() }
        .onDisappear { editor.trial = nil }
        .alert("Save Version", isPresented: $isNaming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { change(.createVersion(name)) }.disabled(name.isEmpty)
        }
        .alert("Rename Version", isPresented: Binding { renaming != nil } set: { if !$0 { renaming = nil } }) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { if let renaming { change(.renameVersion(renaming, name)) } }.disabled(name.isEmpty)
        }
        .confirmationDialog("Delete This Version?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if let deleting { change(.deleteVersion(deleting)) } }
        }
        .confirmationDialog("Clear the History?", isPresented: $isClearing, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) { change(.clearHistory) }
        } message: {
            Text("The photo keeps its current look. Earlier steps can no longer be returned to.")
        }
    }

    // MARK: Versions

    @ViewBuilder private var versions: some View {
        if let versions = history?.versions, !versions.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 10)], spacing: 12) {
                ForEach(Array(versions.enumerated()), id: \.offset) { index, version in
                    VersionCell(editor: editor, index: index, version: version) { change(.restoreVersion(index)) }
                        .contextMenu {
                            Button("Update with Current Settings", systemImage: "arrow.triangle.2.circlepath") { change(.updateVersion(index)) }
                            Button("Compare with This Version", systemImage: "square.split.2x1") {
                                Task {
                                    await library.run(.beforeIsVersion(version.name)).value
                                    editor.compare = .sideBySide
                                    editor.invalidate()
                                }
                            }
                            Button("Rename…", systemImage: "pencil") { name = version.name; renaming = index }
                            Button("Delete…", systemImage: "trash", role: .destructive) { deleting = index }
                        }
                }
            }
        } else {
            Text("Save a version to come back to this look later.").font(.footnote).foregroundStyle(Design.quiet)
        }
    }

    // MARK: History

    @ViewBuilder private var steps: some View {
        if let history, !history.history.isEmpty {
            ForEach(Array(history.history.enumerated()).reversed(), id: \.offset) { index, label in
                let isNow = index == history.cursor
                let look = Look.step(index: UInt32(index))
                Button { editor.trial = nil; change(.goTo(step: index)) } label: {
                    HStack {
                        Text(translated(label)).foregroundStyle(index > history.cursor ?? .max ? .tertiary : .primary)
                        Spacer()
                        if isNow { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                    }
                    .font(.subheadline)
                    .frame(minHeight: Design.row)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .hoverEffect()
                .onHover { over in if over { editor.trial = look } else if editor.trial == look { editor.trial = nil } }
                .accessibilityAddTraits(isNow ? .isSelected : [])
                .accessibilityIdentifier("history-\(index)")
            }
        } else {
            Text("Edits appear here, the newest first.").font(.footnote).foregroundStyle(Design.quiet)
        }
    }

    private func load() async {
        guard library.develop?.photo == editor.photo else { return }
        history = await library.ask(.photoHistory)
    }

    private func change(_ call: Call) {
        Task {
            await library.run(call).value
            await load()
        }
    }
}

private struct VersionCell: View {
    let editor: EditorModel
    let index: Int
    let version: PhotoHistory.Version
    let onTap: () -> Void
    @State private var image: CGImage?
    @Environment(LibraryModel.self) private var library

    private var look: Look { .version(index: UInt32(index)) }
    private struct Key: Equatable { let photo: UInt64?; let version: PhotoHistory.Version; let changes: Int }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 4) {
                Color(white: 0.16).aspectRatio(1.4, contentMode: .fit)
                    .overlay { if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
                    .clipShape(.rect(cornerRadius: 6))
                Text(version.name).font(.caption).lineLimit(1)
                if let date { Text(date, format: .dateTime.day().month().hour().minute()).font(.caption2).foregroundStyle(Design.quiet) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect()
        .onHover { over in if over { editor.trial = look } else if editor.trial == look { editor.trial = nil } }
        .accessibilityLabel(version.name)
        .accessibilityHint("Goes back to this version.")
        .accessibilityIdentifier("version-\(index)")
        .task(id: Key(photo: editor.photo, version: version, changes: editor.photo.map(library.version(of:)) ?? 0)) {
            guard let photo = editor.photo else { return }
            // (just deleted: the list follows)
            image = try? await library.engine?.tryLook(look, on: photo, width: 280, height: 280, small: true)
        }
    }

    /// Local time without a zone.
    private var date: Date? { try? Date(version.created, strategy: Date.ISO8601FormatStyle(timeZone: .current).year().month().day().time(includingFractionalSeconds: false)) }
}
