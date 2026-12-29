import SwiftUI

/// The items of ``PhotoActions`` in a SwiftUI menu.
struct PhotoActionItems: View {
    let sections: [PhotoActionSection]
    let perform: (PhotoAction.Effect) -> Void

    var body: some View {
        ForEach(sections) { section in
            if let title = section.title {
                Menu(title, systemImage: section.symbol) { items(section.actions) }
            } else {
                Section { items(section.actions) }
            }
        }
    }

    private func items(_ actions: [PhotoAction]) -> some View {
        ForEach(actions) { action in
            Button(role: action.isDestructive ? .destructive : nil) {
                perform(action.effect)
            } label: {
                Label(action.title, systemImage: action.isOn ? "checkmark" : action.symbol)
            }
        }
    }
}

extension View {
    /// Buttons that are only there for their keyboard shortcuts.
    func invisibleKeys() -> some View { frame(width: 0, height: 0).opacity(0).allowsHitTesting(false).accessibilityHidden(true) }
}

/// Which settings to copy from the active photo, or to bring to all chosen ones.
struct SettingsChooser: View {
    let purpose: SettingsPurpose
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @AppStorage("settings.chosen") private var stored = ""
    @State private var chosen = SettingsGroup.usual

    var body: some View {
        NavigationStack {
            List(SettingsGroup.allCases) { group in
                Toggle(group.title, isOn: Binding { chosen.contains(group) } set: { if $0 { chosen.insert(group) } else { chosen.remove(group) } })
                    .accessibilityIdentifier("group-\(group.rawValue)")
            }
            .navigationTitle(purpose == .copy ? "Copy Settings" : "Sync Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("All") { chosen = Set(SettingsGroup.allCases) }
                    Button("None") { chosen = [] }
                    Button("Usual") { chosen = SettingsGroup.usual }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(purpose == .copy ? "Copy" : "Sync", action: finish).disabled(chosen.isEmpty)
                }
            }
        }
        .presentationSizing(.form)
        .onAppear {
            let last = stored.split(separator: ",").compactMap { SettingsGroup(rawValue: String($0)) }
            if !last.isEmpty { chosen = Set(last) }
        }
    }

    private func finish() {
        let groups = SettingsGroup.allCases.filter(chosen.contains)
        stored = groups.map(\.rawValue).joined(separator: ",")
        library.perform([purpose == .copy ? .copySettings(groups) : .syncSettings(groups)])
        dismiss()
    }
}
