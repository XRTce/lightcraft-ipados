import LightCraftBridge
import SwiftUI

struct RemovePanel: View {
    let editor: EditorModel
    @State private var showsPencil = false
    private var tool: RemoveTool { editor.remover }
    private var library: LibraryModel { editor.library }

    var body: some View {
        @Bindable var tool = tool
        VStack(spacing: 0) {
            HStack {
                Text("Remove").font(.headline)
                Spacer()
                Button("Apple Pencil…", systemImage: "applepencil") { showsPencil = true }.labelStyle(.iconOnly).font(.title3).buttonStyle(PanelIconStyle())
            }
            .padding(.horizontal, Design.margin)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    modes
                    Text(hint).font(.footnote).foregroundStyle(Design.quiet)
                    if let note = tool.note { Label(note, systemImage: "info.circle").font(.footnote) }
                    if tool.mode.isEye { eyes } else { spot }
                    if !tool.mode.isEye {
                        Divider()
                        find
                    }
                }
                .padding([.horizontal, .bottom], Design.margin)
            }
            .remembersScroll("remove")
        }
        .sheet(isPresented: $showsPencil) { PencilSettingsView(pencil: editor.pencil) }
    }

    private var modes: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), spacing: 8)], spacing: 8) {
            ForEach(RemoveMode.allCases) { mode in
                Button { tool.setMode(mode) } label: {
                    Label(mode.title, systemImage: mode.symbol).choiceText().choice(tool.mode == mode)
                }
                .buttonStyle(.plain)
                .hoverEffect()
                .accessibilityAddTraits(tool.mode == mode ? .isSelected : [])
                .accessibilityIdentifier("remove-\(mode.rawValue)")
            }
        }
    }

    private var hint: LocalizedStringKey {
        switch tool.mode {
        case .remove: "Tap or paint over what should go. It is rebuilt from a place nearby."
        case .heal: "Texture comes from the source, color and light from around the spot."
        case .clone: "The source is copied as it is."
        case .fill: "The spot is rebuilt from pieces of its surroundings, without a source."
        case .redEye: "Tap the red pupil, or drag from its middle."
        case .petEye: "Tap the shining pupil, or drag from its middle."
        }
    }

    // MARK: The selected spot, or the next one

    private var spot: some View {
        VStack(spacing: 4) {
            if let index = tool.selected, let spot = tool.spot {
                SizeSlider(size: Binding { spot.size } set: { tool.change("size", $0); tool.brush.size = $0 }, onDrag: { $0 ? tool.live.begin() : tool.live.end() })
                slider("Feather", spot.feather) { tool.change("feather", $0); tool.brush.feather = $0 }
                slider("Opacity", spot.opacity, neutral: 100) { tool.change("opacity", $0); tool.opacity = $0 }
                HStack {
                    if spot.mode != "fill" { Button("Other Source", systemImage: "arrow.triangle.2.circlepath") { library.run(.newSource(index)) } }
                    Spacer()
                    Button("Delete", systemImage: "trash", role: .destructive) { tool.deleteSelected() }
                        .keyboardShortcut(.delete, modifiers: [])
                        .accessibilityIdentifier("remove-delete")
                    Button("Done") { library.run(.selectSpot(nil)) }
                }
                .frame(minHeight: Design.row)
            } else {
                @Bindable var tool = tool
                BrushControls(brush: $tool.brush, paints: false, onDrag: tool.preview.hold)
                slider("Opacity", tool.opacity, neutral: 100) { tool.opacity = $0 }
            }
            Text("Spots: \(tool.spots.count)").font(.footnote).foregroundStyle(Design.quiet).frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("remove-count")
        }
    }

    private func slider(_ title: String.LocalizationValue, _ value: Double, neutral: Double = 50, _ onChange: @escaping (Double) -> Void) -> some View {
        ValueSlider(
            title: String(localized: title), value: value, range: 0...100, neutral: neutral, fillsFromStart: true, onChange: onChange,
            onDrag: { on in if tool.selected != nil { on ? tool.live.begin() : tool.live.end() } })
    }

    // MARK: Finding

    private var find: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Make Spots Visible", isOn: Binding { tool.threshold != nil } set: { tool.threshold = $0 ? 50 : nil })
                .frame(minHeight: Design.row)
                .accessibilityIdentifier("remove-visualize")
            if let threshold = tool.threshold {
                ValueSlider(title: String(localized: "Visibility"), value: threshold, range: 0...100, neutral: 50, onChange: { tool.threshold = $0 })
            }
            slider("Sensitivity", tool.sensitivity) { tool.sensitivity = $0 }
            HStack {
                Button("Find Dust", systemImage: "sparkle.magnifyingglass") { Task { await tool.find(.dust) } }.accessibilityIdentifier("remove-dust")
                Menu("Find", systemImage: "ellipsis") {
                    Button("Dust and Scratches on Film", systemImage: "film") { Task { await tool.find(.film) } }
                    Button("Blemishes on Faces", systemImage: "face.smiling") { Task { await tool.find(.blemishes) } }
                }
                .labelStyle(.iconOnly)
                .accessibilityLabel("Find Other Marks")
                .accessibilityIdentifier("remove-find")
                if tool.isSearching { ProgressView() }
            }
            .buttonStyle(.bordered)
            .disabled(tool.isSearching)
            if library.state.selection.ids.count > 1 {
                Button("Repair the Other \(library.state.selection.ids.count - 1) Selected Photos Alike", systemImage: "square.on.square") {
                    library.run(.syncSpots)
                }
                .disabled(tool.spots.isEmpty)
            }
        }
    }

    // MARK: Eyes

    @ViewBuilder private var eyes: some View {
        Text("Eyes: \(tool.eyes.count)").font(.footnote).foregroundStyle(Design.quiet)
        if let index = tool.eye, tool.eyes.indices.contains(index) {
            if tool.eyes[index]["pet"].bool == true {
                Toggle("Catchlight", isOn: Binding { tool.eyes[index]["catchlight"] != .null } set: { library.run(.catchlight(index, $0)) })
                    .frame(minHeight: Design.row)
            }
            Button("Delete", systemImage: "trash", role: .destructive) { tool.deleteSelected() }
                .keyboardShortcut(.delete, modifiers: [])
                .frame(minHeight: Design.row)
        }
    }
}

extension RemoveMode {
    var title: LocalizedStringKey {
        switch self {
        case .remove: "Remove"
        case .heal: "Heal"
        case .clone: "Clone"
        case .fill: "Fill"
        case .redEye: "Red Eye"
        case .petEye: "Pet Eye"
        }
    }

    var symbol: String {
        switch self {
        case .remove: "eraser"
        case .heal: "bandage"
        case .clone: "square.on.square.dashed"
        case .fill: "square.grid.3x3.middle.filled"
        case .redEye: "eye"
        case .petEye: "pawprint"
        }
    }
}
