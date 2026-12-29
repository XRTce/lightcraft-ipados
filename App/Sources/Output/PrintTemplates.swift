import SwiftUI

/// The saved print templates in their folders.
struct PrintTemplates: View {
    let model: PrintModel
    @Environment(\.dismiss) private var dismiss
    @State private var renamed: PrintModel.Folder?
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.folders) { folder in
                    Section {
                        ForEach(model.templates(in: folder)) { template in row(template, in: folder) }
                    } header: {
                        header(folder)
                    }
                }
            }
            .overlay {
                if model.templates.isEmpty, model.folders.count < 2 {
                    ContentUnavailableView("No Templates", systemImage: "doc.on.doc", description: Text("Save how a page is set up as a template, and it is listed here."))
                }
            }
            .navigationTitle("Print Templates")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("print-templates-done") }
                ToolbarItem(placement: .primaryAction) {
                    Button("New Folder", systemImage: "folder.badge.plus") { ask(nil) }.accessibilityIdentifier("print-folder-add")
                }
            }
        }
        .alert(renamed == nil ? "New Folder" : "Rename Folder", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let name = name.trimmingCharacters(in: .whitespaces)
                model.organize(renamed.map { .renamePrintFolder($0.name, to: name) } ?? .addPrintFolder(name))
            }
            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private func row(_ template: PrintModel.Template, in folder: PrintModel.Folder) -> some View {
        HStack {
            Text(template.name)
            Spacer()
            Menu("Move to Folder", systemImage: "folder") {
                ForEach(model.folders.filter { $0.id != folder.id }) { other in
                    Button(other.title) { model.organize(.movePrintTemplate(template.name, to: other.name)) }
                }
            }
            .labelStyle(.iconOnly).frame(minWidth: Design.row, minHeight: Design.row)
            .disabled(model.folders.count < 2)
            .accessibilityIdentifier("print-template-move-\(template.name)")
        }
        .swipeActions { Button("Delete", role: .destructive) { model.delete(template) } }
    }

    private func header(_ folder: PrintModel.Folder) -> some View {
        HStack {
            Text(folder.title)
            Spacer()
            if !folder.default {
                Menu("Folder Actions", systemImage: "ellipsis") {
                    Button("Rename…", systemImage: "pencil") { ask(folder) }
                    Button("Delete Folder, Keep Its Templates", systemImage: "trash", role: .destructive) { model.organize(.deletePrintFolder(folder.name)) }
                }
                .labelStyle(.iconOnly).frame(minWidth: Design.row, minHeight: Design.row)
            }
        }
    }

    private func ask(_ folder: PrintModel.Folder?) {
        (renamed, name, naming) = (folder, folder?.name ?? "", true)
    }
}
