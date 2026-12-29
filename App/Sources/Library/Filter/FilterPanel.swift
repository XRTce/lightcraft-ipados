import SwiftUI

/// Everything the grid can be filtered by.
struct FilterPanel: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var fields: [RuleField] = []
    @State private var rules = RuleSet()
    @State private var keywords: [Keyword] = []
    @State private var presets: [Preset] = []
    @State private var naming = false
    @State private var name = ""
    @State private var failure: String?

    nonisolated struct Keyword: Decodable, Identifiable, Sendable {
        let name: String
        let path: String
        let count: Int
        let children: [Keyword]
        var id: String { path }
        var all: [Keyword] { [self] + children.flatMap(\.all) }
    }

    private nonisolated struct Preset: Decodable, Identifiable, Sendable {
        let name: String
        var id: String { name }
    }

    private var filter: JSON { library.state.filter }

    var body: some View {
        NavigationStack {
            Form {
                presetSection
                marks
                kinds
                metadata
                dates
                if !fields.isEmpty { RuleEditor(rules: $rules, fields: fields, albums: library.albums) }
                if let failure { Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
            }
            .accessibilityIdentifier("filter-form")
            .navigationTitle("Filter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Clear All") { library.run(.clearFilter); rules = RuleSet() }
                        .disabled(FilterText.chips(filter).isEmpty)
                        .accessibilityIdentifier("filter-clear")
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("filter-done") }
            }
        }
        .frame(minWidth: 380, idealWidth: 420, minHeight: 480, idealHeight: 720)
        // (over photos the glass of a popover is too clear to read small text on)
        .presentationBackground(.regularMaterial)
        .task {
            rules = RuleSet(filter["ruleSet"])
            fields = await library.ask(.ruleFields) ?? []
            keywords = (await library.ask(.keywords, as: [Keyword].self) ?? []).flatMap(\.all)
            presets = await library.ask(.filterPresets) ?? []
        }
        .onChange(of: rules) { before, after in apply(after, before) }
    }

    private func set(_ part: [String: JSON]) { library.run(.filter(part)) }

    /// A rule that is not filled in yet is no error to report, only not applied.
    private func apply(_ rules: RuleSet, _ before: RuleSet) {
        guard rules != RuleSet(filter["ruleSet"]), let engine = library.engine else { return }
        library.forgetFilterAside()
        Task {
            do {
                try await engine.run(.filter(["ruleSet": rules.rules.isEmpty ? .null : rules.json]))
                failure = nil
            } catch {
                failure = text(of: error)
            }
        }
    }

    // MARK: Sections

    private var presetSection: some View {
        Section {
            ForEach(presets) { preset in
                Button(preset.name) {
                    Task {
                        await library.run(.applyFilterPreset(preset.name)).value
                        dismiss()
                    }
                }
                .swipeActions { Button("Delete", role: .destructive) { change(.deleteFilterPreset(preset.name)) } }
                .contextMenu { Button("Delete", systemImage: "trash", role: .destructive) { change(.deleteFilterPreset(preset.name)) } }
            }
            Button("Save This Filter…", systemImage: "plus") { name = ""; naming = true }.disabled(FilterText.chips(filter).isEmpty)
        } header: {
            Text("Saved Filters")
        }
        .alert("Save This Filter", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { change(.saveFilterPreset(name)) }
        }
    }

    /// (both answer with the list as it is then)
    private func change(_ call: Call) { Task { presets = await library.ask(call) ?? presets } }

    private var marks: some View {
        Section("Rating, Flag and Label") {
            HStack {
                Picker("Comparison", selection: Binding { filter["ratingOp"].string ?? "atLeast" } set: { set(["ratingOp": JSON($0)]) }) {
                    Text("At least").tag("atLeast")
                    Text("Exactly").tag("exactly")
                    Text("At most").tag("atMost")
                }
                .labelsHidden()
                .fixedSize()
                Spacer()
                stars
            }
            // (the words are longer in some languages, and in large type)
            ViewThatFits(in: .horizontal) {
                flags.labelStyle(.titleAndIcon)
                flags.labelStyle(.titleOnly)
                flags.labelStyle(.iconOnly)
            }
            HStack(spacing: 0) {
                ForEach(PhotoActions.labels, id: \.self) { label in
                    let isOn = chosen("labels", "label").contains(label)
                    Button { set(["labels": JSON(toggled(label, in: chosen("labels", "label"))), "label": .null]) } label: {
                        Image(systemName: isOn ? "checkmark.circle.fill" : "circle.fill")
                            .font(.title2)
                            .foregroundStyle(Color(uiColor: .label(label)))
                            .frame(width: Design.row, height: Design.row)
                            .contentShape(.rect)
                    }
                    .accessibilityLabel(PhotoActions.title(ofLabel: label))
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
                Spacer()
                chip(String(localized: "No Label"), "circle", filter["unlabeled"].bool == true) { set(["unlabeled": JSON(filter["unlabeled"].bool != true)]) }
                    .labelStyle(.titleOnly)
            }
        }
        .buttonStyle(.borderless)
    }

    private var flags: some View {
        HStack {
            ForEach(["pick", "none", "reject"], id: \.self) { flag in
                chip(FilterText.flag(flag), flag == "pick" ? "flag.fill" : flag == "none" ? "flag" : "flag.slash.fill", chosen("flags", "flag").contains(flag)) {
                    set(["flags": JSON(toggled(flag, in: chosen("flags", "flag"))), "flag": .null])
                }
                .fixedSize()
                .accessibilityIdentifier("filter-flag-\(flag)")
            }
        }
    }

    private var rating: Int { Int(filter["rating"].double ?? 0) }

    private var stars: some View {
        HStack(spacing: 0) {
            ForEach(1...5, id: \.self) { star in
                Button { set(["rating": JSON(rating == star ? 0 : star)]) } label: {
                    Image(systemName: star <= rating ? "star.fill" : "star").frame(width: 38, height: Design.row).contentShape(.rect)
                }
                .accessibilityLabel("\(star) Stars")
                .accessibilityAddTraits(rating == star ? .isSelected : [])
                .accessibilityIdentifier("filter-star-\(star)")
            }
        }
    }

    private func chosen(_ many: String, _ one: String) -> [String] { filter[many].array.compactMap(\.string) + [filter[one].string].compactMap { $0 } }
    private func toggled(_ item: String, in list: [String]) -> [String] { list.contains(item) ? list.filter { $0 != item } : list + [item] }

    private func chip(_ title: String, _ symbol: String, _ isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.subheadline)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(minHeight: 36)
                .foregroundStyle(isOn ? Design.onAccent : .primary)
                .background(isOn ? Color.accentColor : Color(uiColor: .tertiarySystemFill), in: .capsule)
                .frame(minHeight: Design.row)
                .contentShape(.rect)
        }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var kinds: some View {
        Section("Kind") {
            Picker("Files", selection: Binding { filter["jpegOnly"].bool == true ? "jpeg" : filter["kind"].string ?? "" } set: { setKind($0) }) {
                Text("All").tag("")
                Text("Raw").tag("raw")
                Text("Images").tag("image")
                Text("JPEG").tag("jpeg")
                Text("Videos").tag("video")
            }
            yesNo("Edited", "edited", "Edited", "Not Edited")
            yesNo("Virtual Copies", "virtualCopy", "Only Copies", "Only Originals")
            choice("Merged", "merged", FilterText.merged)
            choice("Without", "missing", FilterText.missing)
        }
    }

    private func setKind(_ kind: String) {
        switch kind {
        case "jpeg": set(["jpegOnly": true])
        case "": set(["jpegOnly": false, "kind": .null])
        default: set(["jpegOnly": false, "kind": JSON(kind)])
        }
    }

    private func yesNo(_ title: LocalizedStringKey, _ key: String, _ yes: LocalizedStringKey, _ no: LocalizedStringKey) -> some View {
        Picker(title, selection: Binding { filter[key].bool } set: { set([key: $0.map { JSON($0) } ?? .null]) }) {
            Text("All").tag(Bool?.none)
            Text(yes).tag(Bool?.some(true))
            Text(no).tag(Bool?.some(false))
        }
    }

    private func choice(_ title: LocalizedStringKey, _ key: String, _ options: [(id: String, title: String)]) -> some View {
        Picker(title, selection: Binding { filter[key].string ?? "" } set: { set([key: $0.isEmpty ? .null : JSON($0)]) }) {
            Text("Any").tag("")
            ForEach(options, id: \.id) { Text($0.title).tag($0.id) }
        }
    }

    private var metadata: some View {
        Section("Camera, People and Keywords") {
            Picker("Keyword", selection: Binding { filter["keyword"].string ?? "" } set: { set(["keyword": $0.isEmpty ? .null : JSON($0)]) }) {
                Text("Any").tag("")
                ForEach(keywords) { Text("\($0.path.replacing("|", with: " › ")) (\($0.count))").tag($0.path) }
            }
            .pickerStyle(.navigationLink)
            ForEach(FilterText.texts, id: \.id) { FacetRow(field: $0.id, title: $0.title) }
        }
    }

    private var dates: some View {
        Section("Taken") {
            DateTimeline()
            day("From", "dateFrom")
            day("Until", "dateTo")
        }
    }

    private func day(_ title: LocalizedStringKey, _ key: String) -> some View {
        HStack {
            Toggle(title, isOn: Binding { filter[key].string != nil } set: { set([key: $0 ? JSON(DayField.text(.now)) : .null]) })
            if filter[key].string != nil { DayField(title: title, value: Binding { filter[key] } set: { set([key: $0]) }).labelsHidden() }
        }
    }
}

/// The active filters above the grid: always in sight, gone with one tap.
struct FilterBar: View {
    @Environment(LibraryModel.self) private var library
    let onEdit: () -> Void

    var body: some View {
        let chips = FilterText.chips(library.state.filter)
        if chips.isEmpty, library.filterIsAside {
            HStack {
                Text("Filter is off").font(.subheadline).foregroundStyle(Design.quiet)
                Button("Turn On") { library.toggleFilter() }.buttonStyle(.glass).accessibilityIdentifier("filter-on")
                Spacer()
            }
            .padding(.horizontal, Design.margin)
            .padding(.vertical, 6)
        } else if !chips.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(chips) { chip in
                        HStack(spacing: 0) {
                            Button(chip.text, action: onEdit).padding(.leading, 12)
                            Button("Remove \(chip.text)", systemImage: "xmark") { library.run(.filter(chip.clearing)) }
                                .labelStyle(.iconOnly)
                                .font(.caption.bold())
                                .frame(width: 36, height: Design.row)
                                .contentShape(.rect)
                                .accessibilityIdentifier("remove-filter-\(chip.id)")
                        }
                        .buttonStyle(.plain)
                        .font(.subheadline)
                        .glassEffect(.regular.tint(.accentColor.opacity(0.25)).interactive(), in: .capsule)
                    }
                    Button("Turn Off") { library.toggleFilter() }.buttonStyle(.glass).accessibilityIdentifier("filter-off")
                    Button("Clear All") { library.run(.clearFilter) }.buttonStyle(.glass).accessibilityIdentifier("clear-filters")
                }
                .padding(.horizontal, Design.margin)
                .padding(.vertical, 6)
            }
            .scrollIndicators(.hidden)
        }
    }
}
