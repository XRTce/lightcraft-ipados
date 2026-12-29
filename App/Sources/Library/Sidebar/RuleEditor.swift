import SwiftUI

/// The rules of a smart album or of the filter, with groups in groups.
struct RuleEditor: View {
    @Binding var rules: RuleSet
    let fields: [RuleField]
    let albums: [Album]
    var depth = 0

    var body: some View {
        Section {
            Picker("Match", selection: $rules.match) {
                Text("All of these rules").tag("all")
                Text("Any of these rules").tag("any")
                Text("None of these rules").tag("none")
            }
            .accessibilityIdentifier("rules-match")
            ForEach($rules.rules) { $rule in
                if rule.group == nil {
                    RuleRow(rule: $rule, fields: fields, albums: albums)
                } else {
                    HStack {
                        Label("Group \(place(rule.id))", systemImage: "curlybraces")
                        Spacer()
                        Button("Remove Group", systemImage: "minus.circle", role: .destructive) { remove(rule.id) }.labelStyle(.iconOnly)
                    }
                }
            }
            .onDelete { rules.rules.remove(atOffsets: $0) }
            HStack {
                FieldMenu(fields: fields) { rules.rules.append(RuleSet.first($0)) } label: { Label("Add Rule", systemImage: "plus") }
                    .accessibilityIdentifier("rules-add")
                Spacer()
                // (deeper than this nobody can follow, on screen or in the head)
                if depth < 3, let first = fields.first {
                    Button("Add Group", systemImage: "curlybraces") {
                        rules.rules.append(RuleSet.Rule(group: RuleSet(match: "any", rules: [RuleSet.first(first)])))
                    }
                }
            }
            .buttonStyle(.borderless)
        }
        ForEach($rules.rules) { $rule in
            if rule.group != nil {
                RuleEditor(
                    rules: Binding { rule.group ?? RuleSet() } set: { rule.group = $0 }, fields: fields, albums: albums, depth: depth + 1)
            }
        }
    }

    private func place(_ id: UUID) -> Int { (rules.rules.filter { $0.group != nil }.firstIndex { $0.id == id } ?? 0) + 1 }
    private func remove(_ id: UUID) { rules.rules.removeAll { $0.id == id } }
}

/// The fields in the engine's submenus.
private struct FieldMenu<Title: View>: View {
    let fields: [RuleField]
    let onChoose: (RuleField) -> Void
    @ViewBuilder let label: () -> Title

    private var groups: [String] { fields.compactMap(\.group).reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }

    var body: some View {
        Menu {
            items(fields.filter { $0.group == nil })
            ForEach(groups, id: \.self) { group in
                Menu(translated(group)) { items(fields.filter { $0.group == group }) }
            }
        } label: {
            label()
        }
    }

    private func items(_ fields: [RuleField]) -> some View {
        ForEach(fields) { field in Button(translated(field.label)) { onChoose(field) } }
    }
}

private struct RuleRow: View {
    @Binding var rule: RuleSet.Rule
    let fields: [RuleField]
    let albums: [Album]

    private var field: RuleField? { fields.first { $0.field == rule.field } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                FieldMenu(fields: fields) { rule.field = $0.field; choose($0.ops.first?.op ?? "is", of: $0) } label: {
                    Text(field.map { translated($0.label) } ?? rule.field).fontWeight(.medium)
                }
                .accessibilityLabel("Field")
                .accessibilityValue(field.map { translated($0.label) } ?? rule.field)
                if let field, field.ops.count > 1 {
                    Picker("Comparison", selection: Binding { rule.op } set: { choose($0, of: field) }) {
                        ForEach(field.ops) { Text(translated($0.label)).tag($0.op) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                Spacer(minLength: 0)
            }
            if let field { RuleValue(value: $rule.value, field: field, op: rule.op, albums: albums).id("\(rule.field) \(rule.op)") }
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 2)
    }

    /// The value stays when the new comparison takes the same kind of one.
    private func choose(_ op: String, of field: RuleField) {
        let shape = { (op: String) -> Int in
            switch op {
            case "between": 1
            case "inLast", "notInLast": 2
            case "isEmpty", "isNotEmpty": 3
            default: 0
            }
        }
        if field.field != self.field?.field || shape(op) != shape(rule.op) || rule.value == .null { rule.value = field.startValue(for: op) }
        rule.op = op
    }
}

private struct RuleValue: View {
    @Binding var value: JSON
    let field: RuleField
    let op: String
    let albums: [Album]

    var body: some View {
        if op == "isEmpty" || op == "isNotEmpty" {
            EmptyView()
        } else {
            switch field.kind {
            case "bool":
                Picker(translated(field.label), selection: Binding { value.bool ?? true } set: { value = JSON($0) }) {
                    Text("Yes").tag(true)
                    Text("No").tag(false)
                }
                .pickerStyle(.segmented)
            case "choice":
                Picker(translated(field.label), selection: Binding { value.string ?? "" } set: { value = JSON($0) }) {
                    ForEach(field.choices ?? [], id: \.self) { Text(translated(field.choiceLabels?[$0] ?? $0)).tag($0) }
                }
                .labelsHidden()
            case "album":
                Picker("Album", selection: Binding { value.double.map { UInt64($0) } } set: { value = $0.map { JSON($0) } ?? .null }) {
                    Text("Choose…").tag(UInt64?.none)
                    ForEach(albums.flattened.filter { !$0.folder }) { Text($0.name).tag(UInt64?.some($0.id)) }
                }
                .labelsHidden()
            case "number":
                if op == "between" {
                    HStack { number(at: 0); Text("and"); number(at: 1) }
                } else {
                    RuleNumberField(title: translated(field.label), value: $value)
                }
            case "date": date
            case "area": parts([("south", "South"), ("north", "North"), ("west", "West"), ("east", "East")])
            case "circle": parts([("lat", "Latitude"), ("lon", "Longitude"), ("radius", "Radius in m")])
            default:
                TextField(translated(field.label), text: Binding { value.string ?? "" } set: { value = JSON($0) })
                    .textInputAutocapitalization(.never)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("rule-text")
            }
        }
    }

    private func at(_ index: Int) -> Binding<JSON> {
        Binding { value.array.indices.contains(index) ? value.array[index] : .null } set: { new in
            var both = value.array
            while both.count < 2 { both.append(.null) }
            both[index] = new
            value = .array(both)
        }
    }

    private func part(_ key: String) -> Binding<JSON> {
        Binding { value[key] } set: { new in
            if case .object(var object) = value {
                object[key] = new
                value = .object(object)
            }
        }
    }

    private func number(at index: Int) -> some View { RuleNumberField(title: translated(field.label), value: at(index)) }

    @ViewBuilder
    private var date: some View {
        switch op {
        case "between":
            HStack { DayField(title: "From", value: at(0)); DayField(title: "To", value: at(1)) }
        case "inLast", "notInLast":
            HStack {
                RuleNumberField(title: "Number", value: part("n"))
                Picker("Unit", selection: Binding { value["unit"].string ?? "days" } set: { part("unit").wrappedValue = JSON($0) }) {
                    Text("Hours").tag("hours")
                    Text("Days").tag("days")
                    Text("Weeks").tag("weeks")
                    Text("Months").tag("months")
                    Text("Years").tag("years")
                }
                .labelsHidden()
            }
        default: DayField(title: "Date", value: $value)
        }
    }

    private func parts(_ keys: [(key: String, title: LocalizedStringKey)]) -> some View {
        Grid(alignment: .leading) {
            ForEach(keys, id: \.key) { key, title in
                GridRow {
                    Text(title).foregroundStyle(.secondary)
                    RuleNumberField(title: key, value: part(key))
                }
            }
        }
    }
}

/// A number, or text such as 1/250 that the engine reads as one.
private struct RuleNumberField: View {
    let title: String
    @Binding var value: JSON
    @State private var text = ""

    var body: some View {
        TextField(title, text: $text)
            .keyboardType(.numbersAndPunctuation)
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: 160)
            .onAppear { text = value.string ?? value.double.map { $0.formatted(.number.grouping(.never)) } ?? "" }
            .onChange(of: text) {
                let number = (try? Double(text, format: .number.grouping(.never))) ?? Double(text)
                value = number.map { JSON($0) } ?? JSON(text)
            }
    }
}

/// A day as `YYYY-MM-DD`.
struct DayField: View {
    let title: LocalizedStringKey
    @Binding var value: JSON

    var body: some View {
        DatePicker(title, selection: Binding { Self.date(value.string) ?? .now } set: { value = JSON(Self.text($0)) }, displayedComponents: .date)
            .fixedSize()
    }

    nonisolated static func text(_ date: Date) -> String { date.formatted(style) }
    nonisolated static func date(_ text: String?) -> Date? { text.flatMap { try? Date(String($0.prefix(10)), strategy: style) } }
    /// Of the calendar on the wall here, which is what cameras write.
    private nonisolated static var style: Date.ISO8601FormatStyle { Date.ISO8601FormatStyle(timeZone: .current).year().month().day() }
}

/// Makes a smart album or changes one. It stays open until the engine takes the rules.
struct SmartAlbumEditor: View {
    /// What to start with; `id` `nil`: a new album.
    struct Draft: Identifiable {
        var album: UInt64?
        var parent: UInt64?
        var name = ""
        var rules = JSON.object([:])
        let id = UUID()
    }

    let draft: Draft
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var rules = RuleSet()
    /// Parts of the filter beside the rules, as an album saved from the grid's filter has them.
    @State private var others: [FilterChip] = []
    @State private var cleared: [String: JSON] = [:]
    @State private var fields: [RuleField] = []
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name).accessibilityIdentifier("smart-name")
                if let failure { Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                if !others.isEmpty {
                    Section("Also Only") {
                        ForEach(others) { chip in
                            HStack {
                                Text(chip.text)
                                Spacer()
                                Button("Remove \(chip.text)", systemImage: "minus.circle") {
                                    cleared.merge(chip.clearing) { $1 }
                                    others.removeAll { $0.id == chip.id }
                                }
                                .labelStyle(.iconOnly)
                            }
                        }
                    }
                }
                if !fields.isEmpty { RuleEditor(rules: $rules, fields: fields, albums: library.albums) }
            }
            .navigationTitle(draft.album == nil ? "New Smart Album" : "Edit Smart Album")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("smart-save")
                }
            }
        }
        .presentationSizing(.form)
        .task {
            name = draft.name
            rules = RuleSet(draft.rules["ruleSet"])
            others = FilterText.chips(draft.rules).filter { $0.id != "ruleSet" }
            fields = await library.ask(.ruleFields) ?? []
            if rules.rules.isEmpty, others.isEmpty, let first = fields.first { rules.rules = [RuleSet.first(first)] }
        }
    }

    private func save() async {
        guard let engine = library.engine else { return }
        var parts: [String: JSON] = draft.album == nil ? (draft.rules.fields ?? [:]) : [:]
        parts.merge(cleared) { $1 }
        parts["ruleSet"] = rules.rules.isEmpty ? .null : rules.json
        do {
            if let album = draft.album {
                try await engine.run(.setRules(.object(parts), name: name, ofAlbum: album))
            } else {
                try await engine.run(.createSmartAlbum(name, rules: .object(parts), in: draft.parent))
            }
            dismiss()
        } catch {
            failure = text(of: error)
        }
    }
}

private extension JSON {
    var fields: [String: JSON]? { if case .object(let o) = self { o } else { nil } }
}
