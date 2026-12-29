import SwiftUI

/// New file names for photos, from a template with tags, shown before anything changes.
struct RenameSheet: View {
    let photos: [UInt64]
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @AppStorage("rename.template") private var template = "{date}_{name}"
    @State private var start = 1
    @State private var tokens: [Token] = []
    @State private var plans: [Plan] = []
    @State private var failure: String?
    @State private var isRenaming = false

    nonisolated struct Token: Decodable, Identifiable, Sendable {
        let tag: String
        let meaning: String
        let example: String?
        var id: String { tag }
    }
    private nonisolated struct Tokens: Decodable, Sendable { let tokens: [Token] }
    nonisolated struct Plan: Decodable, Identifiable, Sendable { let id: UInt64; let from: String; let to: String }

    private struct Wanted: Equatable { var template: String; var start: Int }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField("Template", text: $template)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("rename-template")
                        Menu("Insert", systemImage: "curlybraces") {
                            ForEach(tokens) { token in
                                Button { template += token.tag } label: {
                                    Text(verbatim: token.tag)
                                    Text(verbatim: token.meaning)
                                }
                            }
                        }
                        .labelStyle(.iconOnly)
                        .frame(minWidth: Design.row, minHeight: Design.row)
                    }
                    if template.contains("{seq") { Stepper("First Number: \(start)", value: $start, in: 0...999_999) }
                } footer: {
                    Text("Text in braces is filled in for each photo. The file ending stays.").foregroundStyle(Design.quiet)
                }
                if let failure { Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                Section("Preview") {
                    ForEach(plans.prefix(50)) { plan in
                        ViewThatFits(in: .horizontal) {
                            HStack {
                                Text(verbatim: plan.from).foregroundStyle(.secondary)
                                Spacer()
                                Image(systemName: "arrow.right").foregroundStyle(.tertiary)
                                Text(verbatim: plan.to)
                            }
                            VStack(alignment: .leading) {
                                Text(verbatim: plan.from).foregroundStyle(.secondary)
                                Text(verbatim: plan.to)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if plans.count > 50 { Text("and \(plans.count - 50) more").foregroundStyle(.secondary) }
                    if plans.isEmpty, failure == nil { Text("The files already have these names.").foregroundStyle(.secondary) }
                }
            }
            .navigationTitle(Text("Rename ^[\(photos.count) Photo](inflect: true)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Rename") { Task { await rename() } }
                        .disabled(plans.isEmpty || failure != nil || isRenaming)
                        .accessibilityIdentifier("rename-done")
                }
            }
        }
        .presentationSizing(.form)
        .task { tokens = (await library.ask(.renameTokens, as: Tokens.self))?.tokens ?? [] }
        .task(id: Wanted(template: template, start: start)) { await preview() }
    }

    private func preview() async {
        guard (try? await Task.sleep(for: .milliseconds(200))) != nil, let engine = library.engine else { return }
        do {
            let all: [Plan] = try await engine.ask(.renamePreview(photos, template: template, start: start))
            (plans, failure) = (all.filter { $0.from != $0.to }, nil)
        } catch {
            (plans, failure) = ([], text(of: error))
        }
    }

    private func rename() async {
        guard let engine = library.engine else { return }
        isRenaming = true
        do {
            try await engine.run(.rename(photos, template: template, start: start))
            dismiss()
        } catch {
            failure = text(of: error)
        }
        isRenaming = false
    }
}
