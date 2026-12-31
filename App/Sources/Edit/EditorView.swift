import LightCraftBridge
import SwiftUI

/// The editor: the photo, its tools and the tool's panel. Beside the photo in wide windows, below it in narrow ones.
struct EditorView: View {
    let photo: UInt64
    @State private var editor: EditorModel
    @Environment(LibraryModel.self) private var library
    @Environment(Router.self) private var router
    @Environment(ExportModel.self) private var exporter
    @AppStorage("edit.grid") private var grid = GuideGrid.none
    @AppStorage("edit.showsFocus") private var showsFocus = false

    init(photo: UInt64, library: LibraryModel) { self.init(photo: photo, editor: EditorModel(library: library)) }

    init(photo: UInt64, editor: EditorModel) {
        self.photo = photo
        _editor = State(initialValue: editor)
    }

    /// The engine edits photos only: a video is played, and cut into new files.
    private var video: GridPhoto? {
        let shown = editor.photo ?? photo
        return library.photos.first { $0.id == shown && $0.video }
    }

    var body: some View {
        GeometryReader { window in
            // (beside each other only where the photo and its marks keep enough room: not on an iPad mini held upright)
            let wide = window.size.width > 800
            if let video {
                VStack(spacing: 0) {
                    VideoStage(photo: video).frame(maxWidth: .infinity, maxHeight: .infinity)
                    FilmstripView(editor: editor)
                }
            } else {
                let layout = wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                layout {
                    VStack(spacing: 0) {
                        comparison
                        FilmstripView(editor: editor)
                    }
                    ToolPanel(editor: editor)
                        .overlay { if !router.isKey, library.state.selection.active != editor.photo { ElsewhereView().background(Design.panel) } }
                        .frame(width: wide ? 340 : nil, height: wide ? nil : window.size.height * 0.46)
                    ToolRail(editor: editor, vertical: wide)
                }
            }
        }
        .background(Design.surround)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditorToolbar(editor: editor, router: router, exporter: exporter, isVideo: video != nil) }
        .runs(editor, photo: photo)
        // (not in the menu, which would take these keys from a slider or curve that has them)
        .onKeyPress(.leftArrow) { step(-1) }
        .onKeyPress(.rightArrow) { step(1) }
    }

    private func step(_ by: Int) -> KeyPress.Result {
        guard !ArrowKeys.areTaken else { return .ignored }
        editor.step(by)
        return .handled
    }

    /// The unedited photo beside the edited one, or above it where the space is tall.
    private var comparison: some View {
        GeometryReader { space in
            let isWide = space.size.width >= space.size.height
            let layout = isWide ? AnyLayout(HStackLayout(spacing: 2)) : AnyLayout(VStackLayout(spacing: 2))
            layout {
                if editor.isComparing, editor.compare == .sideBySide {
                    BeforePicture(editor: editor).clipped().overlay(alignment: .topLeading) { Text("Before").badge() }
                }
                stage.overlay(alignment: .top) { OfflineNotice(photo: editor.photo ?? photo) }
            }
        }
    }

    private var stage: some View {
        ZStack {
            LoupeView(editor: editor)
            if editor.isComparing, editor.compare == .split { SplitCompare(editor: editor) }
            if showsFocus, !editor.isCropping { FocusOverlay(editor: editor) }
            if grid != .none, !editor.isCropping { GridOverlay(editor: editor, grid: grid) }
            Group {
                switch editor.tool {
                case .crop: CropOverlay(editor: editor)
                case .mask: MaskOverlay(editor: editor)
                case .remove: RemoveOverlay(editor: editor)
                case .adjust: AdjustOverlay(editor: editor)
                case .presets, .history, .info: EmptyView()
                }
            }
            PictureState(editor: editor)
        }
        .clipped()
        .overlay(alignment: .topLeading) { if editor.showsBefore { Text("Before").badge() } }
        .overlay(alignment: .top) { NoticeView() }
        .overlay(alignment: .bottom) { if editor.isProofing, !editor.isCropping { ProofBar(editor: editor) } }
    }
}

extension View {
    /// What makes a view an editor, on iPad and iPhone: it shows `photo`, is dark, and the window, the picture and other devices follow it.
    func runs(_ editor: EditorModel, photo: UInt64) -> some View { modifier(RunningEditor(editor: editor, photo: photo)) }
}

private struct RunningEditor: ViewModifier {
    let editor: EditorModel
    let photo: UInt64
    @Environment(LibraryModel.self) private var library
    @Environment(Router.self) private var router

    func body(content: Content) -> some View {
        content
            .environment(\.colorScheme, .dark)
            .environment(editor)
            // (the bar lies on the dark editor, whatever the rest of the app is)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .task(id: photo) { editor.show(photo) }
            .background { PictureFollower(editor: editor) }
            .background { LiveFollower(photo: editor.photo, part: editor.visiblePart, tool: editor.tool) }
            .onAppear {
                library.editorAppeared()
                router.editor = editor
                if let tool = router.wantedTool { (editor.tool, router.wantedTool) = (tool, nil) }
                (editor.wantedPart, router.wantedPart) = (router.wantedPart, nil)
            }
            .onDisappear {
                library.editorDisappeared()
                if router.editor === editor { router.editor = nil }
            }
    }
}

/// Draws the photo again when its edits change. Apart from the editor, which would otherwise be laid out anew, with its
/// toolbar and menus, at every step of a slider.
private struct PictureFollower: View {
    let editor: EditorModel
    @Environment(LibraryModel.self) private var library

    /// What the picture depends on, beside the loupe itself.
    private struct Look: Equatable { let photo: UInt64?; let version: Int; let values: [Double]; let edits: Edits? }
    private var look: Look {
        let develop = library.develop?.photo == editor.photo ? library.develop : nil
        return Look(
            photo: editor.photo, version: (editor.photo.map(library.version(of:)) ?? 0) + library.steps, values: develop?.controls.map(\.value) ?? [], edits: develop == nil ? nil : library.edits)
    }

    var body: some View {
        Color.clear
            .onChange(of: look) { old, new in
                // (or a slider seems to do nothing)
                if old.photo == new.photo, old.edits != nil, new.edits != nil, (old.values, old.edits) != (new.values, new.edits) { editor.showsBefore = false }
                editor.invalidate()
            }
            // (the draft on screen becomes a whole picture; the beginning of a drag changes nothing yet)
            .onChange(of: library.isDragging) { if !library.isDragging { editor.invalidate() } }
    }
}

/// Instead of a photo that is not there yet, or cannot be shown.
struct PictureState: View {
    let editor: EditorModel

    var body: some View {
        if let failure = editor.failure {
            ContentUnavailableView("This Photo Can't Be Shown", systemImage: "exclamationmark.triangle", description: Text(failure))
        } else if editor.picture == nil {
            ProgressView()
        }
    }
}

private struct ToolPanel: View {
    let editor: EditorModel

    var body: some View {
        Group {
            switch editor.tool {
            case .adjust: AdjustPanel(editor: editor)
            case .presets: PresetsPanel(editor: editor)
            case .crop: CropPanel(editor: editor)
            case .remove: RemovePanel(editor: editor)
            case .mask: MaskPanel(editor: editor)
            case .history: HistoryPanel(editor: editor)
            case .info: InfoPanel()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // (what is scrolled ends below the toolbar, whose buttons float)
        .mask { Rectangle().ignoresSafeArea(edges: [.bottom, .horizontal]) }
        .fadesAroundHeldControl()
        .background(Design.panel)
    }
}

private struct ToolRail: View {
    let editor: EditorModel
    let vertical: Bool

    var body: some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
        layout {
            ForEach(EditTool.allCases) { tool in
                Button { editor.tool = tool } label: {
                    Image(systemName: tool.symbol)
                        .font(.title3)
                        .frame(width: 48, height: 48)
                        .foregroundStyle(editor.tool == tool ? Color.accentColor : .secondary)
                        .background(editor.tool == tool ? Design.raised : .clear, in: .rect(cornerRadius: 10))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .hoverEffect()
                .help(tool.title)
                .accessibilityLabel(tool.title)
                .accessibilityAddTraits(editor.tool == tool ? .isSelected : [])
                .accessibilityIdentifier("tool-\(tool.rawValue)")
            }
        }
        .padding(6)
        .frame(maxWidth: vertical ? nil : .infinity, maxHeight: vertical ? .infinity : nil, alignment: vertical ? .top : .center)
        .background(Design.panel)
    }
}

private struct EditorToolbar: ToolbarContent {
    let editor: EditorModel
    let router: Router
    let exporter: ExportModel
    /// Videos have no edits to undo, compare or proof.
    let isVideo: Bool
    private var library: LibraryModel { editor.library }

    var body: some ToolbarContent {
        if !isVideo {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Undo", systemImage: "arrow.uturn.backward") { library.run(.undo) }
                    .disabled(library.history.undo == nil)
                Button("Redo", systemImage: "arrow.uturn.forward") { library.run(.redo) }
                    .disabled(library.history.redo == nil)
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) { BeforeButton(editor: editor) }
            ToolbarItem(placement: .primaryAction) { ViewMenu(editor: editor) }
        }
        ToolbarItem(placement: .primaryAction) {
            // (a toolbar is built anew when the window becomes narrow or wide, for a moment without the environment)
            ExportButton(photos: editor.photo.map { [$0] } ?? []).environment(library).environment(router).environment(exporter)
        }
    }
}

/// Switches between the unedited photo and the edited one. (A finger resting on the photo does so while it rests.)
private struct BeforeButton: View {
    let editor: EditorModel

    var body: some View {
        Toggle("Before", systemImage: "square.split.2x1", isOn: Binding { editor.showsBefore } set: { editor.showsBefore = $0 })
            .accessibilityIdentifier("before")
    }
}

extension EditTool {
    var title: LocalizedStringKey {
        switch self {
        case .adjust: "Edit"
        case .presets: "Presets"
        case .crop: "Crop"
        case .remove: "Remove"
        case .mask: "Masks"
        case .history: "Versions"
        case .info: "Info"
        }
    }

    var symbol: String {
        switch self {
        case .adjust: "slider.horizontal.3"
        case .presets: "camera.filters"
        case .crop: "crop.rotate"
        case .remove: "bandage"
        case .mask: "circle.dashed"
        case .history: "clock.arrow.circlepath"
        case .info: "info.circle"
        }
    }
}
