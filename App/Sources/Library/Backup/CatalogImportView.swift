import LightCraftBridge
import SwiftUI
import UniformTypeIdentifiers

/// Brings over a catalog that another app made on a computer.
struct CatalogImportView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(StorageModel.self) private var storage
    @State private var picking = false
    @State private var replaces = false
    @State private var running = false
    @State private var done: CatalogSummary?

    private var task: LightCraftBridge.BackgroundTask? { library.tasks.first { $0.kind == "import" } }

    var body: some View {
        Form {
            Section {
                if running {
                    HStack(spacing: 16) {
                        ProgressView(value: task.flatMap { $0.total > 0 ? Double(min($0.done, $0.total)) / Double($0.total) : nil }) { Text("Reading the catalog…") }
                        if let task { Button("Stop", role: .cancel) { stop(task) }.disabled(!task.cancellable || task.cancelling) }
                    }
                    .frame(minHeight: Design.row)
                } else {
                    Toggle("Replace Edits Made Here", isOn: $replaces)
                    Button("Choose Catalog…") { picking = true }.accessibilityIdentifier("catalog-choose")
                }
            } footer: {
                Text("Choose the .lrcat file. Close the other app first. The catalog is only read. If the originals are on a drive, add their folder in Photos on Drives, or look for them there afterwards.").foregroundStyle(Design.quiet)
            }
            if let done { result(done) }
        }
        .navigationTitle("Import Catalog")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $picking, allowedContentTypes: [UTType(filenameExtension: "lrcat") ?? .data, .database]) { picked in
            guard case .success(let file) = picked else { return }
            Task { await read(file) }
        }
    }

    @ViewBuilder private func result(_ done: CatalogSummary) -> some View {
        Section(done.cancelled ? "Stopped" : "Imported") {
            LabeledContent("Photos", value: Int(done.photos).formatted())
            LabeledContent("New in This Library", value: Int(done.added).formatted())
            LabeledContent("Albums", value: Int(done.albums).formatted())
            if done.keptEdits > 0 { LabeledContent("Kept the Edits Made Here", value: Int(done.keptEdits).formatted()) }
            if done.partlyEdited > 0 { LabeledContent("With Settings LightCraft Lacks", value: Int(done.partlyEdited).formatted()) }
        }
        if !done.missing.isEmpty {
            Section {
                NavigationLink("Photos on Drives") { StorageView() }
            } header: {
                Text("^[\(done.missing.count) Original](inflect: true) Not Found")
            } footer: {
                Text("Their photos are in the library with ratings and edits. Look for the originals in the folder or drive they are on now.").foregroundStyle(Design.quiet)
            }
        }
        if !done.failed.isEmpty {
            Section("^[\(done.failed.count) Photo](inflect: true) Left Out") {
                ForEach(Array(done.failed.prefix(20).enumerated()), id: \.offset) { Text("\(URL(filePath: $0.element.path).lastPathComponent): \($0.element.reason)").font(.footnote) }
            }
        }
        if !done.warnings.isEmpty {
            Section("Notes") { ForEach(Array(done.warnings.prefix(20).enumerated()), id: \.offset) { Text($0.element).font(.footnote) } }
        }
    }

    private func read(_ file: URL) async {
        guard !running else { return }
        running = true
        done = nil
        let access = file.startAccessingSecurityScopedResource()
        await library.report { done = try await library.engine?.importCatalog(file, replacingEdits: replaces) }
        if access { file.stopAccessingSecurityScopedResource() }
        running = false
        await storage.refresh()
    }

    private func stop(_ task: LightCraftBridge.BackgroundTask) {
        Task { await library.report { try await library.engine?.cancelTask(task.id) } }
    }
}
