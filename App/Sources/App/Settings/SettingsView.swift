import SwiftUI

/// The app's settings, in a sheet. Each one does something as soon as it is changed.
struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryModel.self) private var library
    @AppStorage("debugOverlay") private var debugOverlay = false
    @AppStorage("cull.advance") private var advances = true
    @AppStorage(CullSwipe.upKey) private var swipeUp = CullSwipe.pick
    @AppStorage(CullSwipe.downKey) private var swipeDown = CullSwipe.reject
    @AppStorage("filmstrip.shown") private var filmstrip = true
    @AppStorage("edit.showsHelp") private var showsHelp = false
    @AppStorage("cull.hint") private var showsHint = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    link("New Photos and Previews", "photo.badge.plus", "preferences") { LibraryPreferencesView() }
                    link("Metadata", "tag", "metadata") { MetadataSettingsView() }
                    link("Library Upkeep", "wrench.and.screwdriver", "upkeep") { LibraryUpkeepView() }
                    link("Library Backup", "externaldrive.badge.timemachine", "backup") { BackupView() }
                    link("Photos on Drives", "externaldrive", "storage") { StorageView() }
                    link("Photo Servers", "network", "servers") { ServersView() }
                    link("Sync", "arrow.triangle.2.circlepath.icloud", "sync") { SyncView() }
                    link("Outbox", "tray.and.arrow.up", "outbox") { OutboxView() }
                } header: {
                    Text("Library").foregroundStyle(Design.quiet)
                }
                Section {
                    Picker("Swipe Up", selection: $swipeUp) { swipes }.accessibilityIdentifier("settings-swipe-up")
                    Picker("Swipe Down", selection: $swipeDown) { swipes }.accessibilityIdentifier("settings-swipe-down")
                    Toggle("Go to Next Photo Automatically", isOn: $advances)
                    if !showsHint { Button("Show the Gestures Again") { showsHint = true } }
                } header: {
                    Text("Going Through Photos").foregroundStyle(Design.quiet)
                } footer: {
                    Text("Swiping left and right always goes to the next and the previous photo.").foregroundStyle(Design.quiet)
                }
                Section {
                    if !Device.isPhone { button("Apple Pencil", "applepencil", .pencil) }
                    link("AI Features", "sparkles", "ai") { AIFeaturesView() }
                    if !Device.isPhone { Toggle("Show Filmstrip", isOn: $filmstrip) }
                    Toggle("Help View While Dragging", isOn: $showsHelp)
                } header: {
                    Text("Editing").foregroundStyle(Design.quiet)
                }
                Section {
                    link("LightCraft Help", "questionmark.circle", "help") { HelpView(isPushed: true) }
                    if !Device.isPhone { link("Keyboard Shortcuts", "keyboard", "shortcuts") { ShortcutsView(isPushed: true) } }
                } header: {
                    Text("Help").foregroundStyle(Design.quiet)
                }
                Section {
                    LabeledContent("Version", value: Bundle.main.version).accessibilityIdentifier("settings-version")
                    link("Licences", "doc.text", "licences") { LicencesView() }
                    Link(destination: Links.source) { Label("Source Code", systemImage: "chevron.left.forwardslash.chevron.right") }
                } header: {
                    Text("About").foregroundStyle(Design.quiet)
                } footer: {
                    Text("A community app based on LightCraft by the ArtCraft team. It is not made or supported by them.").foregroundStyle(Design.quiet)
                }
                Section {
                    Toggle("Show Measurements", isOn: $debugOverlay).accessibilityIdentifier("settings-measurements")
                    link("Report for Developers", "stethoscope", "report") { ReportView() }
                } header: {
                    Text("Developers").foregroundStyle(Design.quiet)
                } footer: {
                    Text("Frame time, memory and where pictures are calculated, for reports about slow or failing devices.").foregroundStyle(Design.quiet)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("settings-done") } }
        }
        .presentationSizing(.page)
        // (these have a navigation bar of their own, as in the editor)
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .pencil: PencilSettingsView()
            }
        }
    }

    private enum Sheet: String, Identifiable { case pencil; var id: Self { self } }
    @State private var sheet: Sheet?

    private func button(_ title: LocalizedStringKey, _ symbol: String, _ sheet: Sheet) -> some View {
        Button { self.sheet = sheet } label: { Label { Text(title).foregroundStyle(Color.primary) } icon: { Image(systemName: symbol) } }.accessibilityIdentifier("settings-\(sheet.rawValue)")
    }

    private var swipes: some View { ForEach(CullSwipe.allCases) { Text($0.title).tag($0) } }

    private func link(_ title: LocalizedStringKey, _ symbol: String, _ id: String, @ViewBuilder _ to: () -> some View) -> some View {
        NavigationLink(destination: to) { Label(title, systemImage: symbol) }.accessibilityIdentifier("settings-\(id)")
    }
}

nonisolated enum Links {
    static let source = URL(string: "https://github.com/XRTce/lightcraft-ipados")!
    static let upstream = URL(string: "https://github.com/storytold/lightcraft")!
}

extension Bundle {
    /// `1.2.3 (45)`
    var version: String { "\(infoDictionary?["CFBundleShortVersionString"] as? String ?? "") (\(infoDictionary?["CFBundleVersion"] as? String ?? ""))" }
}

/// What a vertical swipe does while going through photos.
nonisolated enum CullSwipe: String, CaseIterable, Identifiable, Sendable {
    case nothing, pick, reject, unflag, starMore, starLess
    static let upKey = "cull.swipeUp", downKey = "cull.swipeDown"
    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .nothing: "Does Nothing"
        case .pick: "Pick"
        case .reject: "Reject"
        case .unflag: "No Flag"
        case .starMore: "One Star More"
        case .starLess: "One Star Less"
        }
    }

    var symbol: String {
        switch self {
        case .nothing: "minus"
        case .pick: "flag.fill"
        case .reject: "flag.slash.fill"
        case .unflag: "flag"
        case .starMore: "star.fill"
        case .starLess: "star.leadinghalf.filled"
        }
    }

    /// `ids` `nil`: the selection.
    func call(_ ids: [UInt64]?, advance: Bool) -> Call? {
        switch self {
        case .nothing: nil
        case .pick: .flag("pick", ids, advance: advance)
        case .reject: .flag("reject", ids, advance: advance)
        case .unflag: .flag("none", ids, advance: advance)
        // (stars are given one after another, so these stay)
        case .starMore: .on(ids, "photo.increaseRating")
        case .starLess: .on(ids, "photo.decreaseRating")
        }
    }
}
