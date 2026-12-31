import LightCraftBridge
import SwiftUI

/// One photo on an iPhone: as large as it can be, its tools at the thumb. A tool opens its panel between the two and closes it again.
struct PhoneEditor: View {
    let photo: UInt64
    @State private var editor: EditorModel
    @State private var open: PhoneTool?
    @Environment(LibraryModel.self) private var library
    @Environment(Router.self) private var router

    init(photo: UInt64, library: LibraryModel) {
        self.photo = photo
        _editor = State(initialValue: EditorModel(library: library))
    }

    private var shown: GridPhoto? {
        let id = editor.photo ?? photo
        return library.photos.first { $0.id == id }
    }

    var body: some View {
        GeometryReader { window in
            let lies = window.size.width > window.size.height
            let layout = lies ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            if let shown, shown.video {
                VStack(spacing: 0) {
                    VideoStage(photo: shown).frame(maxWidth: .infinity, maxHeight: .infinity)
                    marks(shown)
                }
            } else {
                layout {
                    VStack(spacing: 0) {
                        stage
                        if open == nil, let shown { marks(shown) }
                    }
                    if let open {
                        PhonePanel(editor: editor, tool: open) { self.open = nil }
                            .frame(width: lies ? 330 : nil, height: lies ? nil : height(of: open, in: window.size.height))
                            .transition(.move(edge: lies ? .trailing : .bottom).combined(with: .opacity))
                    }
                    strip(lies: lies)
                }
            }
        }
        .background(Design.surround)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.hidden, for: .tabBar)
        .toolbar { toolbar }
        .runs(editor, photo: photo)
        // (also when the crop is done, or another device's tool is taken over)
        .onChange(of: editor.tool, initial: true) {
            guard open?.tool != editor.tool else { return }
            withAnimation(.snappy) { open = PhoneTool(editor.tool) }
            if open == nil { editor.tool = .adjust }
        }
        .onChange(of: open) { editor.tool = open?.tool ?? .adjust }
    }

    /// The photo stays at least as large as its panel.
    private func height(of tool: PhoneTool, in all: Double) -> Double { all * (tool == .crop ? 0.4 : tool.section == nil ? 0.46 : 0.38) }

    private func marks(_ photo: GridPhoto) -> some View {
        CullBar(photo: GridPhotoMarks(photo), isCompact: true).frame(maxWidth: .infinity).background(Design.panel)
    }

    private var stage: some View {
        ZStack {
            LoupeView(editor: editor)
            switch editor.tool {
            case .crop: CropOverlay(editor: editor)
            case .adjust: AdjustOverlay(editor: editor)
            case .presets, .history, .info, .remove, .mask: EmptyView()
            }
            PictureState(editor: editor)
        }
        .clipped()
        .overlay(alignment: .topLeading) { if editor.showsBefore { Text("Before").badge() } }
        .overlay(alignment: .top) { OfflineNotice(photo: editor.photo ?? photo) }
        .overlay(alignment: .top) { NoticeView() }
        .overlay(alignment: .bottom) {
            // (nobody should change several photos without knowing it)
            if library.isAutoSyncing, library.state.selection.ids.count > 1 {
                Button { library.setAutoSync(false) } label: {
                    Label("Editing \(library.state.selection.ids.count) Together", systemImage: "xmark.circle.fill").font(.subheadline)
                }
                .buttonStyle(.glass)
                .padding(8)
                .accessibilityHint("Edit only this photo")
                .accessibilityIdentifier("auto-sync")
            }
        }
    }

    // MARK: Tools

    private func strip(lies: Bool) -> some View {
        ScrollViewReader { scroller in
            ScrollView(lies ? .vertical : .horizontal) {
                let layout = lies ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
                layout {
                    button("Auto", "wand.and.sparkles", isOn: false) {
                        if let photo = editor.photo { library.run(.autoSettings([photo])) }
                    }
                    .disabled(library.develop?.photo != editor.photo)
                    .accessibilityIdentifier("phone-auto")
                    ForEach(PhoneTool.allCases) { tool in
                        button(tool.title, tool.symbol, isOn: open == tool) { withAnimation(.snappy) { open = open == tool ? nil : tool } }
                            .accessibilityAddTraits(open == tool ? .isSelected : [])
                            .accessibilityIdentifier("phone-\(tool.rawValue)")
                            .id(tool)
                    }
                }
                .padding(.horizontal, lies ? 0 : 8)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: open) { if let open { withAnimation(.snappy) { scroller.scrollTo(open) } } }
        }
        .frame(width: lies ? 76 : nil)
        .background(Design.panel, ignoresSafeAreaEdges: .all)
    }

    private func button(_ title: LocalizedStringKey, _ symbol: String, isOn: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.title3).frame(height: 26)
                Text(title).font(.caption2).lineLimit(1)
            }
            .foregroundStyle(isOn ? Color.accentColor : Design.quiet)
            .frame(minWidth: 68, minHeight: 58)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if shown?.video != true {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Undo", systemImage: "arrow.uturn.backward") { library.run(.undo) }.disabled(library.history.undo == nil).accessibilityIdentifier("phone-undo")
                Button("Redo", systemImage: "arrow.uturn.forward") { library.run(.redo) }.disabled(library.history.redo == nil).accessibilityIdentifier("phone-redo")
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            ExportButton(photos: editor.photo.map { [$0] } ?? [])
            if shown?.video != true { PhoneEditorMenu(editor: editor) }
        }
    }
}

/// What is needed less often than the tools.
private struct PhoneEditorMenu: View {
    let editor: EditorModel
    @Environment(LibraryModel.self) private var library
    @Environment(SyncModel.self) private var sync

    var body: some View {
        Menu("More", systemImage: "ellipsis") {
            Toggle("Before", systemImage: "square.split.2x1", isOn: Binding { editor.showsBefore } set: { editor.showsBefore = $0 }).accessibilityIdentifier("before")
            Section {
                Button("Copy Settings", systemImage: "doc.on.doc") { library.run(.copySettings()) }
                Button("Paste Settings", systemImage: "doc.on.clipboard") { if let photo = editor.photo { library.run(.pasteSettings([photo])) } }.disabled(!library.state.clipboard)
            }
            // (they open what is in Immich)
            if let photo = editor.photo, sync.photos[photo]?.asset != nil, !sync.devicesNear.isEmpty {
                Section {
                    ForEach(sync.devicesNear) { device in
                        Button("Continue on \(device.name)", systemImage: device.symbol) { Task { await sync.handOver(to: device) } }
                    }
                }
            }
            Section {
                Button("Reset Settings", systemImage: "arrow.counterclockwise", role: .destructive) { if let photo = editor.photo { library.run(.resetSettings([photo])) } }
                    .accessibilityIdentifier("phone-reset")
            }
        }
        .accessibilityIdentifier("phone-more")
    }
}

/// The open tool.
private struct PhonePanel: View {
    let editor: EditorModel
    let tool: PhoneTool
    let close: () -> Void
    private var library: LibraryModel { editor.library }

    var body: some View {
        Group {
            switch tool {
            case .presets: PresetsPanel(editor: editor)
            case .crop: CropPanel(editor: editor)
            case .versions: HistoryPanel(editor: editor)
            case .info: InfoPanel()
            case .light, .color, .effects, .detail: sliders
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
        .background(Design.panel)
    }

    @ViewBuilder private var sliders: some View {
        if let develop = library.develop, let edits = library.edits, develop.photo == editor.photo, let section = tool.section {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Text(tool.title).font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Reset", systemImage: "arrow.counterclockwise") { for name in section.engineSections { library.run(.resetSection(name)) } }
                        .accessibilityIdentifier("phone-reset-section")
                    Button("Close", systemImage: "chevron.down", action: close).accessibilityIdentifier("phone-close")
                }
                .labelStyle(.iconOnly).buttonStyle(PanelIconStyle())
                .padding(.leading, Design.margin)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        if let why = develop.previewOnly { Label(translated(why), systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Design.quiet) }
                        switch tool {
                        case .light: LightSection(editor: editor, develop: develop, edits: edits)
                        case .color:
                            Picker("Treatment", selection: Binding { develop.blackAndWhite } set: { library.run(.blackAndWhite($0)) }) {
                                Text("Color").tag(false)
                                Text("B&W").tag(true)
                            }
                            .pickerStyle(.segmented)
                            ColorSection(editor: editor, develop: develop)
                        case .effects: EffectsSection(editor: editor, develop: develop)
                        default:
                            // (AI Denoise is left to the larger devices: nobody has tried yet whether an iPhone has the memory for it)
                            ControlList(editor: editor, develop: develop, section: .detail, part: .sharpening, title: "Sharpening")
                            ControlList(editor: editor, develop: develop, section: .detail, part: .noise, title: "Noise Reduction")
                        }
                    }
                    .padding(.horizontal, Design.margin)
                    .padding(.bottom, 16)
                }
                .remembersScroll("phone.\(tool.rawValue)")
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
