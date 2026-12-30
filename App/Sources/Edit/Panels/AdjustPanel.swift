import LightCraftBridge
import SwiftUI

/// Every setting of the photo that belongs to no other tool, in the order an edit usually goes.
struct AdjustPanel: View {
    let editor: EditorModel
    private var library: LibraryModel { editor.library }

    var body: some View {
        if let develop = library.develop, let edits = library.edits, develop.photo == editor.photo {
            GeometryReader { panel in
                let roomy = panel.size.height > 520
                VStack(spacing: 0) {
                    if roomy { ScopePanel(editor: editor, develop: develop).staysWhileHeld("histogram").padding(Design.margin) }
                    ScrollView {
                        VStack(spacing: 0) {
                            if !roomy { ScopePanel(editor: editor, develop: develop, height: 52).staysWhileHeld("histogram").padding(Design.margin) }
                            AdjustActions(editor: editor, develop: develop.withoutControls).equatable()
                            AdjustNotices(editor: editor, develop: develop)
                            if let why = develop.previewOnly {
                                Label(translated(why), systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Design.quiet)
                                    .padding(Design.margin)
                            }
                            ProfileRows(editor: editor, develop: develop).padding(.horizontal, Design.margin)
                            let own = Dictionary(grouping: develop.controls) { AdjustPlace(of: $0.id).section }, rest = develop.withoutControls
                            ForEach(sections(develop)) { section in
                                Divider()
                                AdjustSectionView(editor: editor, section: section, develop: develop, own: own[section] ?? [], rest: rest, edits: edits).equatable()
                            }
                        }
                        .padding(.bottom, 24)
                    }
                    .remembersScroll("adjust")
                    .accessibilityIdentifier("adjust-panel")
                }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func sections(_ develop: Develop) -> [AdjustSection] {
        AdjustSection.allCases.filter { $0 != .profile && ($0 != .other || !develop.controls(.other).isEmpty) }
    }
}

/// Auto, copy and paste, and resetting it all.
private struct AdjustActions: View, Equatable {
    let editor: EditorModel
    /// Without its sliders.
    let develop: Develop
    @AppStorage("edit.showsHelp") private var showsHelp = false
    @State private var isChoosing = false
    private var library: LibraryModel { editor.library }

    nonisolated static func == (a: Self, b: Self) -> Bool { a.editor === b.editor && a.develop == b.develop }

    var body: some View {
        HStack(spacing: 8) {
            Button("Auto", systemImage: "wand.and.sparkles") { library.run(.autoSettings([develop.photo])) }
                .buttonStyle(.bordered)
                .lineLimit(1)
                .fixedSize()
            Picker("Treatment", selection: Binding { develop.blackAndWhite } set: { library.run(.blackAndWhite($0)) }) {
                Text("Color").tag(false)
                Text("B&W").tag(true)
            }
            .pickerStyle(.segmented)
            Menu {
                Section {
                    Button("Copy Settings", systemImage: "doc.on.doc") { library.run(.copySettings()) }
                    Button("Copy Chosen Settings…", systemImage: "checklist") { isChoosing = true }
                    Button("Paste Settings", systemImage: "doc.on.clipboard") { library.run(.pasteSettings([develop.photo])) }
                        .disabled(!library.state.clipboard)
                    Button("Paste from Previous Photo", systemImage: "arrow.uturn.left.square") { library.run(.pastePrevious([develop.photo])) }
                }
                if library.state.selection.ids.count > 1 {
                    Section {
                        Toggle("Edit Together", systemImage: "slider.horizontal.2.square.on.square", isOn: Binding { develop.autoSync } set: { library.run(.autoSync($0)) })
                    }
                }
                Section {
                    Button("Auto Fix", systemImage: "wand.and.stars.inverse") { library.run(.autoFix) }
                    Toggle("Help View While Dragging", systemImage: "eye", isOn: $showsHelp)
                }
                Section {
                    Button("Reset Settings", systemImage: "arrow.counterclockwise", role: .destructive) { library.run(.resetSettings([develop.photo])) }
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: Design.row, height: Design.row).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("More")
            .accessibilityIdentifier("adjust-more")
        }
        .padding(.horizontal, Design.margin)
        .sheet(isPresented: $isChoosing) {
            SettingsChecklist(title: "Copy Settings", action: "Copy") { library.run(.copySettings($0)) }
        }
    }
}

/// What the person should know before editing: that other photos change too, and that a newer process exists.
private struct AdjustNotices: View {
    let editor: EditorModel
    let develop: Develop
    private var library: LibraryModel { editor.library }

    var body: some View {
        let others = library.state.selection.ids.count - 1
        VStack(spacing: 8) {
            if develop.autoSync, others > 0 {
                notice("Edits also change \(others) other selected photos.", "slider.horizontal.2.square.on.square", action: "Stop") { library.run(.autoSync(false)) }
                    .accessibilityIdentifier("auto-sync-notice")
            }
            if develop.outdatedProcess {
                notice(
                    "This photo was edited with an older version of the processing. Updating can change its look a little.", "clock.badge.exclamationmark",
                    action: "Update"
                ) { library.run(.updateProcess([develop.photo])) }
            }
        }
        .padding(.horizontal, Design.margin)
    }

    private func notice(_ text: LocalizedStringKey, _ symbol: String, action: LocalizedStringKey, _ perform: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(Color.accentColor)
            Text(text).font(.footnote)
            Spacer(minLength: 4)
            Button(action, action: perform).font(.footnote.bold()).frame(minWidth: Design.row, minHeight: Design.row)
        }
        .padding(.horizontal, 12)
        .background(Design.raised, in: .rect(cornerRadius: 10))
        .padding(.top, 8)
        .accessibilityElement(children: .contain)
    }
}

/// Which settings to take along.
struct SettingsChecklist: View {
    let title: LocalizedStringKey
    let action: LocalizedStringKey
    let onDone: ([SettingsGroup]) -> Void
    @State private var chosen = SettingsGroup.usual
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form { SettingsToggles(chosen: $chosen) }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(action) {
                            onDone(SettingsGroup.allCases.filter(chosen.contains))
                            dismiss()
                        }
                        .disabled(chosen.isEmpty)
                    }
                }
        }
    }
}

struct SettingsToggles: View {
    @Binding var chosen: Set<SettingsGroup>

    var body: some View {
        ForEach(SettingsGroup.allCases) { group in
            Toggle(group.title, isOn: Binding { chosen.contains(group) } set: { if $0 { chosen.insert(group) } else { chosen.remove(group) } })
        }
    }
}

/// The profile and how strong it is.
private struct ProfileRows: View {
    let editor: EditorModel
    let develop: Develop

    var body: some View {
        VStack(spacing: 4) {
            PanelRow(title: "Profile") {
                Button {
                    editor.adjust.browsesProfiles = true
                    editor.tool = .presets
                } label: {
                    HStack(spacing: 4) {
                        Text(translated(develop.profileName)).lineLimit(1)
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                    .frame(minHeight: Design.row)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("profile-button")
            }
            ForEach(develop.controls(.profile), id: \.id) { ControlSlider(editor: editor, control: $0, title: String(localized: "Profile Amount")) }
        }
    }
}

/// Drawn again only when something of this section changes, not at every step of a slider in another one.
private struct AdjustSectionView: View, Equatable {
    let editor: EditorModel
    let section: AdjustSection
    let develop: Develop
    /// The sliders of ``develop`` that are in this section, and all in it that is no slider.
    let own: [DevelopControl]
    let rest: Develop
    let edits: Edits
    private var library: LibraryModel { editor.library }

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.editor === b.editor && a.section == b.section && a.own == b.own && a.rest == b.rest && a.edits == b.edits
    }

    private var isOn: Bool { !section.switches.contains { edits.disabled_sections.contains($0) } }

    var body: some View {
        PanelSection(section.title, id: section.rawValue, isOpen: section == .light || section == .color) {
            content.opacity(isOn ? 1 : 0.5)
        } accessory: {
            if section != .other { SectionMenu(editor: editor, section: section, isOn: isOn).equatable() }
        }
    }

    @ViewBuilder private var content: some View {
        switch section {
        case .light: LightSection(editor: editor, develop: develop, edits: edits)
        case .curve: CurveSection(editor: editor, develop: develop, edits: edits)
        case .color: ColorSection(editor: editor, develop: develop)
        case .mixer: MixerSection(editor: editor, develop: develop, edits: edits)
        case .grading: GradingSection(editor: editor, develop: develop)
        case .effects: EffectsSection(editor: editor, develop: develop)
        case .detail: DetailSection(editor: editor, develop: develop, edits: edits)
        case .optics: OpticsSection(editor: editor, develop: develop, edits: edits)
        case .geometry: GeometrySection(editor: editor, develop: develop)
        case .lensBlur: LensBlurSection(editor: editor, develop: develop, edits: edits)
        case .calibration: CalibrationSection(editor: editor, develop: develop, edits: edits)
        case .negative: NegativeSection(editor: editor, develop: develop, edits: edits)
        case .profile, .other: ControlList(editor: editor, develop: develop, section: section)
        }
    }
}

/// (menus are among the most expensive of all views to update)
private struct SectionMenu: View, Equatable {
    let editor: EditorModel
    let section: AdjustSection
    let isOn: Bool
    private var library: LibraryModel { editor.library }

    nonisolated static func == (a: Self, b: Self) -> Bool { a.editor === b.editor && a.section == b.section && a.isOn == b.isOn }

    var body: some View {
        Menu {
            Button("Reset \(section.title)", systemImage: "arrow.counterclockwise") { reset() }
            if !section.switches.isEmpty {
                Toggle("Show in Photo", systemImage: "eye", isOn: Binding { isOn } set: { show($0) })
            }
        } label: {
            Image(systemName: isOn ? "ellipsis" : "eye.slash").foregroundStyle(.secondary).frame(width: Design.row, height: Design.row)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(section.title) Options"))
        .accessibilityIdentifier("section-\(section.rawValue)")
    }

    /// One undo step.
    private func reset() {
        library.beginDrag()
        for name in section.engineSections { library.run(.resetSection(name)) }
        library.endDrag()
    }

    private func show(_ on: Bool) {
        library.beginDrag()
        for name in section.switches { library.run(.section(name, on: on)) }
        library.endDrag()
    }
}
