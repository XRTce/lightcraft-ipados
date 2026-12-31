import LightCraftBridge
import SwiftUI

struct MaskPanel: View {
    let editor: EditorModel
    @State private var renaming: Renaming?
    @State private var newName = ""
    @State private var confirmsDeletion = false
    @State private var showsPencil = false
    @State private var showsDisplay = false

    private struct Renaming: Identifiable { let mask: Int; var component: Int?; var id: Int { mask * 1000 + (component ?? 999) } }
    private var tool: MaskTool { editor.masks }
    private var library: LibraryModel { editor.library }

    var body: some View {
        @Bindable var tool = tool
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    status
                    ForEach(tool.masks) { mask in
                        row(mask)
                        if mask.id == tool.mask?.id { components(mask) }
                        Divider()
                    }
                    if tool.hand == .brush {
                        brush($tool.brush, $tool.erases)
                        Divider()
                    }
                    if let mask = tool.mask {
                        MaskShapeControls(tool: tool, mask: mask).padding(.horizontal, Design.margin)
                        MaskAdjustments(tool: tool, library: library, mask: mask)
                    }
                }
                .padding(.bottom, 24)
            }
            .remembersScroll("mask")
        }
        .overlay {
            if tool.masks.isEmpty, tool.hand == nil, !tool.isSearching {
                ContentUnavailableView {
                    Label("No Masks", systemImage: "circle.dashed")
                } description: {
                    Text("A mask edits only a part of the photo.")
                } actions: {
                    Menu("New Mask") { kinds(nil) }.buttonStyle(.borderedProminent).foregroundStyle(Design.onAccent)
                }
            }
        }
        .alert("Rename", isPresented: Binding { renaming != nil } set: { if !$0 { renaming = nil } }, presenting: renaming) { target in
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                if let component = target.component {
                    library.run(.maskComponent(target.mask, component, "rename", ["name": JSON(newName)]))
                } else if !newName.isEmpty {
                    library.run(.renameMask(target.mask, newName))
                }
            }
        }
        .confirmationDialog("Delete All Masks?", isPresented: $confirmsDeletion, titleVisibility: .visible) {
            Button("Delete All", role: .destructive) { library.run(.deleteAllMasks) }
        }
        .sheet(isPresented: $showsPencil) { PencilSettingsView(pencil: editor.pencil) }
    }

    // MARK: Header

    private var header: some View {
        @Bindable var tool = tool
        return HStack {
            Text("Masks").font(.headline)
            Spacer()
            Toggle("Show Selection", systemImage: tool.showsTint ? "eye.circle.fill" : "eye.circle", isOn: $tool.showsTint)
                .toggleStyle(.button).labelStyle(.iconOnly)
                .accessibilityIdentifier("mask-tint")
            Menu("More", systemImage: "ellipsis.circle") {
                Toggle("Show Photo Without Masks", systemImage: "eye.slash", isOn: $tool.hidesMasks).disabled(tool.masks.isEmpty)
                Button("Selection Display…", systemImage: "circle.lefthalf.filled.righthalf.striped.horizontal") { showsDisplay = true }
                Button("Apple Pencil…", systemImage: "applepencil") { showsPencil = true }
                Button("Delete All Masks", systemImage: "trash", role: .destructive) { confirmsDeletion = true }.disabled(tool.masks.isEmpty)
            }
            .labelStyle(.iconOnly)
            .accessibilityIdentifier("mask-more")
            .popover(isPresented: $showsDisplay) { SelectionDisplayView(display: $tool.display).preferredColorScheme(.dark) }
            Menu("New Mask", systemImage: "plus") { kinds(nil) }.labelStyle(.iconOnly).menuStyle(.button).buttonStyle(PanelIconStyle()).accessibilityIdentifier("mask-add")
        }
        .font(.title3)
        .frame(minHeight: Design.row)
        .padding(.horizontal, Design.margin)
    }

    private func kinds(_ op: MaskOp?) -> some View {
        ForEach(MaskKind.allCases) { kind in
            Button(kind.title, systemImage: kind.symbol) { tool.add(kind, op: op) }.accessibilityIdentifier("mask-add-\(kind.rawValue)")
        }
    }

    @ViewBuilder private var status: some View {
        VStack(alignment: .leading, spacing: 8) {
            if tool.hidesMasks {
                HStack {
                    Label("The masks are hidden.", systemImage: "eye.slash")
                    Spacer()
                    Button("Show") { tool.hidesMasks = false }.frame(minHeight: Design.row)
                }
            }
            if tool.isLoadingModel {
                HStack { ProgressView(); Text("The system is loading its model for tapped objects. This is only needed once.") }
            } else if tool.isSearching {
                HStack { ProgressView(); Text("Finding it in the photo…") }
            }
            switch tool.hand {
            case .gradient(let radial, _):
                hint(radial ? "Drag from the middle of the area outwards." : "Drag from where the edit is full to where it ends.")
            case .object: hint("Tap an object in the photo.")
            case .correctObject(true): hint("Tap what is missing from the object.")
            case .correctObject(false): hint("Tap what does not belong to the object.")
            case .colors: hint("Tap a color, or drag over an area with the colors. Each adds to the selection.")
            case .pointColor: hint("Tap the color to change.")
            case .brush, nil: EmptyView()
            }
            if let note = tool.note { Label(note, systemImage: "info.circle") }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.horizontal, Design.margin)
    }

    private func hint(_ text: LocalizedStringKey) -> some View {
        HStack {
            Label(text, systemImage: "hand.tap")
            Spacer()
            Button("Done") { tool.hand = nil }.frame(minHeight: Design.row)
        }
    }

    // MARK: List

    private func row(_ mask: Edits.Mask) -> some View {
        let isOn = mask.id == tool.mask?.id
        return HStack(spacing: 8) {
            Button {
                tool.component = nil
                tool.hand = nil
                library.run(.selectMask(isOn ? nil : mask.id))
            } label: {
                HStack {
                    Image(systemName: mask.components.last.map { MaskKind.of($0).symbol } ?? "circle.dashed").frame(width: 24)
                    Text(translated(mask.name)).lineLimit(1)
                    if mask.invert { Image(systemName: "circle.lefthalf.filled").foregroundStyle(.secondary).accessibilityLabel("Inverted") }
                    Spacer()
                }
                .frame(minHeight: Design.row)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isOn ? .isSelected : [])
            .accessibilityIdentifier("mask-row-\(mask.id)")
            Button(mask.visible ? "Hide Mask" : "Show Mask", systemImage: mask.visible ? "eye" : "eye.slash") {
                library.run(.showMask(mask.id, !mask.visible))
            }
            .labelStyle(.iconOnly).buttonStyle(.plain).frame(width: Design.row, height: Design.row)
            Menu("Mask Actions", systemImage: "ellipsis") { actions(mask) }.labelStyle(.iconOnly).frame(width: Design.row, height: Design.row)
        }
        .padding(.horizontal, Design.margin)
        .background(isOn ? Design.raised.opacity(0.6) : .clear)
        .contextMenu { actions(mask) }
    }

    @ViewBuilder private func actions(_ mask: Edits.Mask) -> some View {
        Button("Rename…", systemImage: "pencil") {
            newName = mask.name
            renaming = Renaming(mask: mask.id)
        }
        Button("Invert", systemImage: "circle.lefthalf.filled") { library.run(.invertMask(mask.id)) }
        Button("Duplicate", systemImage: "plus.square.on.square") { library.run(.duplicateMask(mask.id)) }
        Button("Duplicate and Invert", systemImage: "square.filled.on.square") { library.run(.duplicateMask(mask.id, inverted: true)) }
        if library.state.selection.ids.count > 1 {
            Button("Copy to the Other Selected Photos", systemImage: "square.stack") {
                Task { await tool.copyToSelected(mask) }
            }
        }
        Button("Move Up", systemImage: "arrow.up") { library.run(.moveMask(mask.id, by: -1)) }.disabled(tool.masks.first?.id == mask.id)
        Button("Move Down", systemImage: "arrow.down") { library.run(.moveMask(mask.id, by: 1)) }.disabled(tool.masks.last?.id == mask.id)
        Button("Delete", systemImage: "trash", role: .destructive) { library.run(.deleteMask(mask.id)) }
    }

    private func components(_ mask: Edits.Mask) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(mask.components.enumerated()), id: \.offset) { index, component in
                let isOn = index == tool.componentIndex
                HStack {
                    Button { select(index, component) } label: {
                        HStack {
                            Image(systemName: MaskOp(rawValue: component.op)?.symbol ?? "plus").font(.caption.bold()).foregroundStyle(.secondary).frame(width: 18)
                                .accessibilityLabel(MaskOp(rawValue: component.op)?.title ?? "Add")
                            Image(systemName: MaskKind.of(component).symbol).frame(width: 22)
                            Group { if let name = component.name { Text(name) } else { Text(MaskKind.of(component).title) } }.lineLimit(1)
                            if component.invert { Image(systemName: "circle.lefthalf.filled").foregroundStyle(.secondary).accessibilityLabel("Inverted") }
                            Spacer()
                        }
                        .foregroundStyle(isOn ? Color.accentColor : .primary)
                        .frame(minHeight: Design.row)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                    Menu("Component Actions", systemImage: "ellipsis") {
                        ForEach(MaskOp.allCases) { op in
                            Button(op.title, systemImage: op.symbol) { library.run(.maskComponent(mask.id, index, "op", ["op": JSON(op.rawValue)])) }
                                .disabled(component.op == op.rawValue)
                        }
                        Divider()
                        Button("Invert", systemImage: "circle.lefthalf.filled") { library.run(.maskComponent(mask.id, index, "invert")) }
                        Button("Duplicate", systemImage: "plus.square.on.square") { library.run(.maskComponent(mask.id, index, "duplicate")) }
                        Button("Rename…", systemImage: "pencil") {
                            newName = component.name ?? ""
                            renaming = Renaming(mask: mask.id, component: index)
                        }
                        Button("Delete", systemImage: "trash", role: .destructive) { library.run(.maskComponent(mask.id, index, "delete")) }
                    }
                    .labelStyle(.iconOnly).frame(width: Design.row, height: Design.row)
                }
            }
            HStack {
                ForEach(MaskOp.allCases) { op in
                    Menu(op.title, systemImage: op.symbol) { kinds(op) }.frame(maxWidth: .infinity, minHeight: Design.row)
                        .accessibilityIdentifier("mask-op-\(op.rawValue)")
                }
            }
            .font(.subheadline)
        }
        .padding(.leading, Design.margin + 16)
        .padding(.trailing, Design.margin)
    }

    private func select(_ index: Int, _ component: Edits.Mask.Component) {
        tool.component = index
        tool.showsTint = true
        switch MaskKind.of(component) {
        case .brush: tool.hand = .brush
        case .colorRange: tool.hand = .colors
        default: tool.hand = nil
        }
    }

    private func brush(_ brush: Binding<Brush>, _ erases: Binding<Bool>) -> some View {
        VStack(spacing: 4) {
            HStack {
                Picker("Brush", selection: erases) {
                    Text("Paint").tag(false)
                    Text("Erase").tag(true)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("brush-mode")
                Button("Done") { tool.hand = nil }.frame(minHeight: Design.row)
            }
            BrushControls(brush: brush, onDrag: tool.preview.hold)
        }
        .padding(.horizontal, Design.margin)
        .padding(.vertical, 8)
    }
}

/// The settings of the selected component's shape, and of the whole mask's edge.
private struct MaskShapeControls: View {
    let tool: MaskTool
    let mask: Edits.Mask

    var body: some View {
        VStack(spacing: 4) {
            if let index = tool.componentIndex, mask.components.indices.contains(index) {
                let shape = mask.components[index].shape
                switch shape["kind"].string {
                case "radial":
                    slider("Feather", "feather", shape)
                    Toggle("Select the Outside", isOn: Binding { shape["invert"].bool ?? false } set: { on in setInvert(shape, index, on) })
                        .frame(minHeight: Design.row)
                case "luminanceRange":
                    slider("Darkest", "lo", shape, scale: 100, limit: 0...max(0, shape["hi"].double ?? 1))
                    slider("Brightest", "hi", shape, scale: 100, limit: min(1, shape["lo"].double ?? 0)...1)
                    slider("Soft Below", "lo_feather", shape, scale: 100)
                    slider("Soft Above", "hi_feather", shape, scale: 100)
                case "colorRange":
                    slider("Range of Colors", "refine", shape)
                    HStack {
                        Text("Colors: \(shape["samples"].array.count)").foregroundStyle(.secondary)
                        Spacer()
                        Button("Pick Colors", systemImage: "eyedropper") { tool.hand = .colors }
                        Button("Clear") { clearColors(shape, index) }.disabled(shape["samples"].array.isEmpty)
                    }
                    .font(.subheadline)
                    .frame(minHeight: Design.row)
                case "object", "prompt":
                    if tool.canCorrectObject {
                        HStack {
                            correct("Add Area", "plus.circle", adds: true)
                            Spacer()
                            correct("Remove Area", "minus.circle", adds: false)
                        }
                        .font(.subheadline)
                        .frame(minHeight: Design.row)
                    }
                    slider("Edge", "edge", shape, range: -100...100)
                default: EmptyView()
                }
            }
            ValueSlider(
                title: String(localized: "Follow Edges"), value: mask.refine ?? 0, range: 0...100,
                onChange: { tool.refine($0) }, onDrag: { tool.drag($0, tintStays: true) })
        }
        .padding(.vertical, 8)
    }

    private func slider(
        _ title: String.LocalizationValue, _ field: String, _ shape: JSON, scale: Double = 1, range: ClosedRange<Double> = 0...100, limit: ClosedRange<Double>? = nil
    ) -> some View {
        ValueSlider(
            title: String(localized: title), value: (shape[field].double ?? 0) * scale, range: range,
            onChange: { value in
                tool.set(field, limit.map { (value / scale).clamped(to: $0) } ?? value / scale)
            }, onDrag: { tool.drag($0, tintStays: true) })
    }

    private func correct(_ title: LocalizedStringKey, _ symbol: String, adds: Bool) -> some View {
        let isOn = tool.hand == .correctObject(adds: adds)
        return Button(title, systemImage: isOn ? symbol + ".fill" : symbol) { tool.hand = isOn ? nil : .correctObject(adds: adds) }
            .accessibilityAddTraits(isOn ? .isSelected : [])
            .accessibilityIdentifier(adds ? "object-add" : "object-remove")
    }

    private func setInvert(_ shape: JSON, _ index: Int, _ on: Bool) {
        guard case .object(var fields) = shape else { return }
        fields["invert"] = JSON(on)
        tool.live.run(.updateMask(mask.id, component: index, shape: .object(fields)))
    }

    private func clearColors(_ shape: JSON, _ index: Int) {
        guard case .object(var fields) = shape else { return }
        fields["samples"] = .array([])
        tool.live.run(.updateMask(mask.id, component: index, shape: .object(fields)))
    }
}

/// What the mask does to the photo.
private struct MaskAdjustments: View {
    let tool: MaskTool
    let library: LibraryModel
    let mask: Edits.Mask
    @State private var effects: MaskEffects?
    @State private var isSaving = false
    @State private var isManaging = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 4) {
                HStack {
                    effectMenu
                    Spacer()
                    Button("Reset") { reset(LocalControl.all.map(\.key)) }.accessibilityLabel("Reset Mask Adjustments")
                }
                .frame(minHeight: Design.row)
                slider(LocalControl(key: "amount", title: "Amount", range: 0...200, neutral: 100))
            }
            .padding(.horizontal, Design.margin)
            section("Light", "tone")
            section("Color", "color")
            pointColors
            section("Effects", "effects")
            section("Detail", "detail")
            blur
        }
        // (as a section that is off: a hidden mask does nothing)
        .opacity(mask.visible ? 1 : 0.5)
        .sheet(isPresented: $isSaving, onDismiss: { Task { await loadEffects() } }) {
            SaveEffectView(library: library, mask: mask, brush: tool.hand == .brush ? tool.brush : nil)
        }
        .sheet(isPresented: $isManaging, onDismiss: { Task { await loadEffects() } }) { MaskEffectsView(library: library, mask: mask) }
        .task(id: mask.adjust) {
            // (while a slider moves nobody looks at the menu)
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { await loadEffects() }
        }
    }

    private func loadEffects() async { effects = await library.ask(.maskEffects) }

    private var effectMenu: some View {
        Menu {
            ForEach(effects?.groups ?? []) { group in
                Menu(group.name.isEmpty ? String(localized: "Effects") : group.name) {
                    ForEach(group.effects, id: \.self) { name in
                        Button(name, systemImage: name == effects?.current ? "checkmark" : "sparkles") { apply(name) }
                    }
                }
            }
            Divider()
            if let current = effects?.current, tool.masks.count > 1 {
                Button("Use on All Masks", systemImage: "circle.grid.2x1") { library.run(.applyMaskEffectToAll(current)) }
            }
            if let current = effects?.current, library.state.selection.ids.count > 1 {
                Button("Use on “\(translated(mask.name))” of All Selected Photos", systemImage: "square.stack") { apply(current, alike: true) }
            }
            Button("Save as Effect…", systemImage: "square.and.arrow.down") { isSaving = true }.accessibilityIdentifier("effect-save")
            Button("Manage Effects…", systemImage: "slider.horizontal.3") { isManaging = true }.accessibilityIdentifier("effects-manage")
        } label: {
            Label(effects?.current ?? String(localized: "Effect"), systemImage: "sparkles")
        }
        .accessibilityIdentifier("mask-effects")
    }

    private nonisolated struct Applied: Decodable, Sendable { let brush: Brush.Kept? }

    private func apply(_ name: String, alike: Bool = false) {
        Task {
            // (some effects bring their brush)
            guard let brush = await library.ask(.applyMaskEffect(name, mask.id, alike: alike), as: Applied.self)?.brush else { return }
            tool.brush = tool.brush.with(brush)
        }
    }

    private func value(_ key: String) -> Double { mask.adjust[key]?.double ?? 0 }

    private func slider(_ control: LocalControl) -> some View {
        LocalSlider(tool: tool, control: control, mask: mask.id, value: value(control.key)).equatable()
            .disabled(control.shapes.map { value($0) == 0 } ?? false)
    }

    private func isOn(_ section: String) -> Bool { !(mask.disabled_sections ?? []).contains(section) }

    private func reset(_ keys: [String]) {
        library.run(.adjustMask(mask.id, Dictionary(uniqueKeysWithValues: keys.map { ($0, JSON(0.0)) })))
    }

    private func section(_ title: String.LocalizationValue, _ id: String) -> some View {
        PanelSection(String(localized: title), id: "mask.\(id)", isOpen: id == "tone") {
            VStack(spacing: 0) { ForEach(LocalControl.all.filter { $0.section == id }) { slider($0) } }.opacity(isOn(id) ? 1 : 0.5)
        } accessory: {
            eye(id)
        }
    }

    private func eye(_ id: String) -> some View {
        let isOn = isOn(id)
        return Button(isOn ? "Turn Section Off" : "Turn Section On", systemImage: isOn ? "eye" : "eye.slash") {
            library.run(.maskSection(mask.id, id, on: !isOn))
        }
        .labelStyle(.iconOnly).buttonStyle(.plain).frame(width: Design.row, height: Design.row)
    }

    // MARK: Point colours

    private var pointColors: some View {
        PanelSection(String(localized: "Point Color"), id: "mask.pointColor") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array((mask.point_colors ?? []).enumerated()), id: \.offset) { index, color in pointColor(index, color) }
                HStack {
                    Button("Pick a Color in the Photo", systemImage: "eyedropper") { tool.hand = .pointColor }
                        .disabled((mask.point_colors?.count ?? 0) >= 8)
                    Spacer()
                    if mask.point_colors?.isEmpty == false { Button("Clear") { library.run(.clearMaskPointColors(mask.id)) }.accessibilityLabel("Delete All Colors") }
                }
                .frame(minHeight: Design.row)
            }
            .opacity(isOn("pointColor") ? 1 : 0.5)
        } accessory: {
            eye("pointColor")
        }
    }

    private func pointColor(_ index: Int, _ color: Edits.PointColor) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text("Color \(index + 1)").font(.subheadline.bold())
                Spacer()
                Button("Delete Color", systemImage: "trash") { library.run(.deleteMaskPointColor(mask.id, index)) }
                    .labelStyle(.iconOnly).frame(width: Design.row, height: Design.row)
            }
            shift("Hue", "hueShift", color.hue_shift, index)
            shift("Saturation", "satShift", color.sat_shift, index)
            shift("Luminance", "lumShift", color.lum_shift, index)
            shift("Variance", "variance", color.variance, index)
            shift("Range", "range", color.range, index, 0...100)
        }
    }

    private func shift(_ title: String.LocalizationValue, _ field: String, _ value: Double, _ index: Int, _ range: ClosedRange<Double> = -100...100)
        -> some View
    {
        ValueSlider(
            title: String(localized: title), value: value, range: range, neutral: range.lowerBound < 0 ? 0 : 50,
            onChange: { new in tool.live.step { .setMaskPointColor(mask.id, index, field, new) } }, onDrag: { tool.drag($0) })
    }

    // MARK: Lens blur

    private var blur: some View {
        PanelSection(String(localized: "Lens Blur"), id: "mask.blur") {
            VStack(spacing: 0) {
                ForEach(LocalControl.all.filter { $0.section == "blur" }) { slider($0) }
                Toggle("Blur the Outside Instead", isOn: flag("lens_blur_outside", inverted: false)).frame(minHeight: Design.row)
            }
            .opacity(flag("lens_blur_off", inverted: true).wrappedValue ? 1 : 0.5)
        } accessory: {
            let isOn = flag("lens_blur_off", inverted: true)
            Button(isOn.wrappedValue ? "Turn Section Off" : "Turn Section On", systemImage: isOn.wrappedValue ? "eye" : "eye.slash") { isOn.wrappedValue.toggle() }
                .labelStyle(.iconOnly).buttonStyle(.plain).frame(width: Design.row, height: Design.row)
        }
    }

    private func flag(_ key: String, inverted: Bool) -> Binding<Bool> {
        Binding { (mask.adjust[key]?.bool ?? false) != inverted } set: { library.run(.adjustMask(mask.id, [key: JSON($0 != inverted)])) }
    }
}

/// What a new effect keeps of the mask.
private struct SaveEffectView: View {
    let library: LibraryModel
    let mask: Edits.Mask
    /// The brush in use.
    let brush: Brush?
    @State private var name = ""
    @State private var all = false
    @State private var amount = false
    @State private var withBrush = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name).accessibilityIdentifier("effect-name")
                Section {
                    Picker("Sliders", selection: $all) {
                        Text("Changed Only").tag(false)
                        Text("All").tag(true)
                    }
                    Toggle("Amount", isOn: $amount)
                    if brush != nil { Toggle("Brush Settings", isOn: $withBrush) }
                } footer: {
                    Text(all ? "Using the effect sets every slider." : "Using the effect leaves the other sliders as they are.").foregroundStyle(Design.quiet)
                }
            }
            .navigationTitle("Save Effect")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            await library.run(.saveMaskEffect(name, mask.id, all: all, amount: amount, brush: withBrush ? brush : nil)).value
                            dismiss()
                        }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

/// Drawn again only when its own value changes, not with every step of its neighbours.
private struct LocalSlider: View, Equatable {
    let tool: MaskTool
    let control: LocalControl
    let mask: Int
    let value: Double

    nonisolated static func == (a: Self, b: Self) -> Bool { a.tool === b.tool && a.control.key == b.control.key && a.mask == b.mask && a.value == b.value }

    var body: some View {
        ValueSlider(
            title: String(localized: control.title), value: value, range: control.range, neutral: control.neutral, step: control.step,
            decimals: control.decimals, track: control.track, onChange: { tool.adjust(control.key, $0) }, onDrag: { tool.drag($0) })
    }
}

/// A slider of a mask, by the engine's field name.
private struct LocalControl: Identifiable {
    let key: String
    let title: String.LocalizationValue
    var section = ""
    var range: ClosedRange<Double> = -100...100
    var neutral = 0.0
    var step = 1.0
    var decimals = 0
    var colors: [Color]?
    /// The slider without which this one does nothing.
    var shapes: String?
    var id: String { key }

    var track: AnyShapeStyle {
        AnyShapeStyle(colors.map { AnyShapeStyle(LinearGradient(colors: $0, startPoint: .leading, endPoint: .trailing)) } ?? AnyShapeStyle(Color.white.opacity(0.18)))
    }

    static let all: [LocalControl] = [
        LocalControl(key: "exposure", title: "Exposure", section: "tone", range: -4...4, step: 0.01, decimals: 2),
        LocalControl(key: "contrast", title: "Contrast", section: "tone"),
        LocalControl(key: "highlights", title: "Highlights", section: "tone"),
        LocalControl(key: "shadows", title: "Shadows", section: "tone"),
        LocalControl(key: "whites", title: "Whites", section: "tone"),
        LocalControl(key: "blacks", title: "Blacks", section: "tone"),
        LocalControl(key: "temp", title: "Temperature", section: "color", colors: [.blue, .yellow]),
        LocalControl(key: "tint", title: "Tint", section: "color", colors: [.green, .pink]),
        LocalControl(key: "hue", title: "Hue", section: "color", colors: (0...6).map { Color(hue: Double($0) / 6, saturation: 0.8, brightness: 0.9) }),
        LocalControl(key: "saturation", title: "Saturation", section: "color", colors: [.gray, .red]),
        LocalControl(key: "color_sat", title: "Tone Strength", section: "color", range: 0...100),
        LocalControl(
            key: "color_hue", title: "Tone Hue", section: "color", range: 0...360,
            colors: (0...6).map { Color(hue: Double($0) / 6, saturation: 0.8, brightness: 0.9) }, shapes: "color_sat"),
        LocalControl(key: "texture", title: "Texture", section: "effects"),
        LocalControl(key: "clarity", title: "Clarity", section: "effects"),
        LocalControl(key: "dehaze", title: "Dehaze", section: "effects"),
        LocalControl(key: "grain", title: "Grain", section: "effects", range: 0...100),
        LocalControl(key: "sharpness", title: "Sharpness", section: "detail"),
        LocalControl(key: "noise", title: "Noise", section: "detail"),
        LocalControl(key: "moire", title: "Moiré", section: "detail"),
        LocalControl(key: "defringe", title: "Defringe", section: "detail"),
        LocalControl(key: "lens_blur", title: "Blur Amount", section: "blur", range: 0...100),
        LocalControl(key: "lens_blur_boost", title: "Highlight Boost", section: "blur", range: 0...100, shapes: "lens_blur"),
        LocalControl(key: "lens_blur_transition", title: "Transition", section: "blur", range: 0...100, shapes: "lens_blur"),
    ]
}

extension MaskKind {
    /// What a component is to the person; the engine keeps found subjects as objects and prompts.
    static func of(_ component: Edits.Mask.Component) -> MaskKind {
        switch component.shape["kind"].string {
        case "prompt":
            switch component.shape["text"].string {
            case "sky": .sky
            case "person": .people
            default: component.invert ? .background : .subject
            }
        case let kind: kind.flatMap(MaskKind.init) ?? .object
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .brush: "Brush"
        case .linear: "Linear Gradient"
        case .radial: "Radial Gradient"
        case .subject: "Subject"
        case .background: "Background"
        case .people: "People"
        case .sky: "Sky"
        case .object: "Object"
        case .colorRange: "Color Range"
        case .luminanceRange: "Brightness Range"
        }
    }

    var symbol: String {
        switch self {
        case .brush: "paintbrush.pointed"
        case .linear: "square.bottomhalf.filled"
        case .radial: "circle.circle"
        case .subject: "person.crop.rectangle"
        case .background: "person.and.background.dotted"
        case .people: "person.2"
        case .sky: "cloud.sun"
        case .object: "cube"
        case .colorRange: "eyedropper"
        case .luminanceRange: "sun.max"
        }
    }
}

extension MaskOp {
    var title: LocalizedStringKey {
        switch self {
        case .add: "Add"
        case .subtract: "Subtract"
        case .intersect: "Intersect"
        }
    }

    var symbol: String {
        switch self {
        case .add: "plus"
        case .subtract: "minus"
        case .intersect: "circle.lefthalf.filled.inverse"
        }
    }
}
