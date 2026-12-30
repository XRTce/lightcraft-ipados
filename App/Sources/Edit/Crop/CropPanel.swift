import LightCraftBridge
import SwiftUI

struct CropPanel: View {
    let editor: EditorModel
    @State private var suggestions: [CropSuggestions.Suggestion] = []
    @State private var next = 0
    @State private var newAspect = false
    @State private var width = 3.0
    @State private var height = 2.0

    private var tool: CropTool { editor.crop }
    private var library: LibraryModel { editor.library }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Crop").font(.headline)
                Spacer()
                if tool.isSearching { ProgressView() }
                more
            }
            .frame(minHeight: Design.row)
            .padding(.horizontal, Design.margin)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    turnButtons
                    aspects
                    angle
                    guides
                    if let note = tool.note { Label(note, systemImage: "info.circle").font(.footnote).foregroundStyle(Design.quiet) }
                }
                .padding(Design.margin)
                Divider()
                PanelSection(String(localized: "Perspective"), id: "crop.perspective") { perspective }
            }
            .remembersScroll("crop")
            Divider()
            HStack {
                Button("Cancel") { tool.cancel() }.accessibilityIdentifier("crop-cancel").keyboardShortcut(.cancelAction)
                Spacer()
                Button("Reset") { library.run(.resetCrop) }.accessibilityIdentifier("crop-reset")
                Spacer()
                Button("Done") { tool.finish() }.bold().accessibilityIdentifier("crop-done").keyboardShortcut(.defaultAction)
            }
            .frame(minHeight: Design.row)
            .padding(.horizontal, Design.margin)
        }
        .onChange(of: library.edits?.crop) { if let edits = library.edits, !suggestions.isEmpty, !isSuggested(edits.crop) { suggestions = [] } }
        .sheet(isPresented: $newAspect) { newAspectForm }
    }

    private var more: some View {
        Menu("More", systemImage: "ellipsis.circle") {
            Toggle("Draw a New Crop", systemImage: "rectangle.dashed", isOn: Binding { tool.drawsBox } set: { (tool.drawsBox, tool.drawsGuides) = ($0, false) })
                .accessibilityIdentifier("crop-draw")
            Button("Crop to Film Frame", systemImage: "film") { Task { await tool.cropToFilmFrame() } }.disabled(tool.isSearching)
            let hidden = tool.allAspects.filter(\.hidden)
            if !hidden.isEmpty {
                Menu("Show Hidden Aspect", systemImage: "eye") {
                    ForEach(hidden) { aspect in Button(aspect.builtin ? translated(aspect.name) : aspect.name) { tool.change(.hideAspect(aspect.aspect, false)) } }
                }
            }
        }
        .labelStyle(.iconOnly).font(.title3)
        .accessibilityIdentifier("crop-more")
    }

    // MARK: Turn and flip

    private var turnButtons: some View {
        HStack(spacing: 8) {
            button("Rotate Left", "rotate.left") { photo in library.run(.rotateLeft(photo)) }
            button("Rotate Right", "rotate.right") { photo in library.run(.rotateRight(photo)) }
            button("Flip Horizontally", "arrow.left.and.right.righttriangle.left.righttriangle.right") { photo in library.run(.flipHorizontal(photo)) }
            button("Flip Vertically", "arrow.up.and.down.righttriangle.up.righttriangle.down") { photo in library.run(.flipVertical(photo)) }
        }
    }

    private func button(_ title: LocalizedStringKey, _ symbol: String, _ action: @escaping (UInt64) -> Void) -> some View {
        Button { if let photo = editor.photo { action(photo) } } label: {
            Image(systemName: symbol).font(.title3).frame(maxWidth: .infinity, minHeight: Design.row).background(Design.raised, in: .rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .hoverEffect()
        .help(title)
        .accessibilityLabel(title)
    }

    // MARK: Aspect

    private var aspects: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Aspect").font(.headline)
                Spacer()
                Button(tool.isLocked ? "Unlock Aspect" : "Lock Aspect", systemImage: tool.isLocked ? "lock.fill" : "lock.open") {
                    library.run(.cropAspect("toggle"))
                }
                .accessibilityIdentifier("crop-lock")
                Button("Turn Crop", systemImage: "rectangle.portrait.rotate") { library.run(.turnCrop) }
                Button("New Aspect…", systemImage: "plus") { newAspect = true }
            }
            .labelStyle(.iconOnly).buttonStyle(PanelIconStyle())
            .frame(minHeight: Design.row)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 86), spacing: 8)], spacing: 8) {
                ForEach(tool.aspects) { aspect in
                    Button { library.run(.cropAspect(aspect.aspect)) } label: {
                        Text(aspect.builtin ? translated(aspect.name) : aspect.name)
                            .choiceText().choice(isCurrent(aspect))
                    }
                    .buttonStyle(.plain)
                    .hoverEffect()
                    .accessibilityAddTraits(isCurrent(aspect) ? .isSelected : [])
                    .contextMenu { actions(aspect) }
                }
            }
        }
    }

    @ViewBuilder private func actions(_ aspect: CropAspects.Aspect) -> some View {
        if aspect.builtin {
            if aspect.aspect != "free", aspect.aspect != "original" {
                Button("Hide Aspect", systemImage: "eye.slash") { tool.change(.hideAspect(aspect.aspect, true)) }
            }
        } else {
            let own = tool.aspects.filter { !$0.builtin }, place = own.firstIndex(of: aspect) ?? 0
            Button("Move Forward", systemImage: "arrow.left") { tool.change(.moveAspect(aspect.name, to: place - 1)) }.disabled(place == 0)
            Button("Move Back", systemImage: "arrow.right") { tool.change(.moveAspect(aspect.name, to: place + 1)) }.disabled(place == own.count - 1)
            Button("Delete Aspect", systemImage: "trash", role: .destructive) { tool.change(.deleteAspect(aspect.name)) }
        }
    }

    /// The engine keeps only the ratio, so equal ratios are the same choice.
    private func isCurrent(_ aspect: CropAspects.Aspect) -> Bool {
        guard let lock = tool.crop?.aspect, lock.count == 2, lock[0] > 0, lock[1] > 0 else { return aspect.aspect == "free" }
        let ratio = max(lock[0], lock[1]) / min(lock[0], lock[1])
        let sides: [Double] =
            if aspect.aspect == "original" {
                editor.photoSize.map { [$0.width, $0.height] } ?? []
            } else if let name = aspect.aspect.string {
                name.split(separator: "x").compactMap { Double($0) }
            } else {
                aspect.aspect.array.compactMap(\.double)
            }
        guard sides.count == 2, sides[0] > 0, sides[1] > 0 else { return false }
        return abs(max(sides[0], sides[1]) / min(sides[0], sides[1]) - ratio) < 0.004
    }

    private var newAspectForm: some View {
        NavigationStack {
            Form {
                TextField("Width", value: $width, format: .number).keyboardType(.decimalPad)
                TextField("Height", value: $height, format: .number).keyboardType(.decimalPad)
            }
            .navigationTitle("New Aspect")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { newAspect = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        newAspect = false
                        let name = "\(width.formatted()) × \(height.formatted())"
                        tool.change(.saveAspect(name, width, height))
                        library.run(.cropAspect(.array([JSON(width), JSON(height)])))
                    }
                    .disabled(!(width > 0 && height > 0 && max(width, height) / min(width, height) <= 20))
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: Angle

    private var angle: some View {
        VStack(alignment: .leading, spacing: 10) {
            ValueSlider(
                title: String(localized: "Angle"), value: tool.seenAngle, range: -45...45, step: 0.1, decimals: 1, onChange: tool.setAngle,
                onDrag: { $0 ? tool.beginTurn() : tool.endTurn() })
            HStack {
                Button("Straighten", systemImage: "level") { library.run(.autoStraighten) }.accessibilityIdentifier("crop-straighten")
                Button("Suggest", systemImage: "wand.and.stars") { Task { await suggest() } }.accessibilityLabel("Suggest a Crop")
            }
            .buttonStyle(.bordered)
        }
    }

    /// Each tap shows the next suggestion.
    private func suggest() async {
        if suggestions.isEmpty { (suggestions, next) = (await tool.suggest(), 0) }
        guard !suggestions.isEmpty else { return }
        let suggestion = suggestions[next % suggestions.count]
        // (applying one makes the engine's others stale: only the frame is used from the second on)
        if next == 0 {
            library.run(.applyCrop(suggestion))
        } else if let rect = rect(suggestion) {
            library.run(.crop(rect, angle: tool.crop?.geometry.angle ?? 0))
        }
        next += 1
    }

    private func rect(_ suggestion: CropSuggestions.Suggestion) -> Edits.Rect? {
        let v = suggestion.rect.array.compactMap(\.double)
        return v.count == 4 ? Edits.Rect(x0: v[0], y0: v[1], x1: v[2], y1: v[3]) : nil
    }

    private func isSuggested(_ crop: Edits.Crop) -> Bool {
        suggestions.compactMap(rect).contains { abs($0.x0 - crop.geometry.rect.x0) + abs($0.y1 - crop.geometry.rect.y1) < 0.002 }
    }

    // MARK: Guides

    private var guides: some View {
        @Bindable var tool = tool
        return HStack {
            Text("Composition Lines").font(.subheadline)
            Spacer()
            guidePicker($tool.guide)
        }
        .frame(minHeight: Design.row)
    }

    private func guidePicker(_ guide: Binding<CropGuide>) -> some View {
        Picker("Composition Lines", selection: guide) {
            Text("None").tag(CropGuide.none)
            Text("Thirds").tag(CropGuide.thirds)
            Text("Grid").tag(CropGuide.grid)
            Text("Golden Ratio").tag(CropGuide.golden)
            Text("Diagonals").tag(CropGuide.diagonals)
            Text("Triangles").tag(CropGuide.triangles)
        }
        .labelsHidden()
    }

    // MARK: Perspective

    private var perspective: some View {
        VStack(alignment: .leading, spacing: 8) {
            let mode = library.develop?.upright ?? "off"
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 86), spacing: 8)], spacing: 8) {
                choice("Off", "off", mode)
                choice("Automatic", "auto", mode)
                choice("Level", "level", mode)
                choice("Vertical", "vertical", mode)
                choice("Full", "full", mode)
                Button { (tool.drawsGuides, tool.drawsBox) = (!tool.drawsGuides, false) } label: { label("By Lines", mode == "guided" || tool.drawsGuides) }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(tool.drawsGuides ? .isSelected : [])
            }
            if tool.drawsGuides {
                Text("Draw two to four lines along edges that should be level or upright.").font(.footnote).foregroundStyle(Design.quiet)
                HStack {
                    Button("Remove Lines") { library.run(.guides([])) }.disabled(library.edits?.geometry.guides.isEmpty ?? true)
                    Spacer()
                    Button("Finish Lines") { tool.drawsGuides = false }.bold()
                }
                .frame(minHeight: Design.row)
            }
            Toggle("Keep the Crop Inside the Photo", isOn: Binding { library.develop?.constrainCrop ?? false } set: { library.run(.constrainCrop($0)) })
                .frame(minHeight: Design.row)
            ForEach(library.develop?.controls.filter { $0.section == "geometry" } ?? [], id: \.id) { control in
                ValueSlider(
                    title: control.label, value: control.value, range: control.min...control.max, neutral: control.defaultValue, step: control.step,
                    decimals: Int(control.decimals), onChange: { library.set(control.id, to: $0) },
                    onDrag: { if $0 { library.beginDrag() } else { library.endDrag() } }, onReset: { library.reset(control.id) })
            }
        }
    }

    private func choice(_ title: LocalizedStringKey, _ id: String, _ mode: String) -> some View {
        Button {
            tool.drawsGuides = false
            Task { await tool.correctPerspective(id) }
        } label: {
            label(title, mode == id && !tool.drawsGuides)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(mode == id ? .isSelected : [])
    }

    private func label(_ title: LocalizedStringKey, _ isOn: Bool) -> some View {
        Text(title).choiceText().choice(isOn).contentShape(.rect)
    }
}
