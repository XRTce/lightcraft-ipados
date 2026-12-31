import SwiftUI
import UniformTypeIdentifiers

/// The denoise models: download, install from Files, remove, and which one new photos use.
struct DenoiseModelsView: View {
    /// Inside a page that has a navigation bar already.
    var isPushed = false
    @State private var models: [ModelTerms] = []
    @State private var downloads: [ModelDownload] = []
    @State private var accepting: ModelTerms?
    @State private var removing: ModelTerms?
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss

    private nonisolated struct Listing: Decodable, Sendable { let models: [JSON]; let dir: String?; let auto: Bool?; let cacheGb: Int? }
    private nonisolated struct Status: Decodable, Sendable {
        nonisolated struct Cache: Decodable, Sendable { let files: Int; let bytes: Int64 }
        let cache: Cache
    }
    @State private var makesByItself = true
    @State private var limit = 20
    @State private var kept: Status.Cache?
    @State private var isEmptying = false
    @State private var hasLibraryFolder = true

    var body: some View {
        Group { if isPushed { page } else { NavigationStack { page } } }
            .task { await watch() }
    }

    private var page: some View {
            List {
                Section {
                    ForEach(models) { row($0) }
                    if models.isEmpty {
                        Text(hasLibraryFolder ? "No models are offered." : "Models need a library on this device. The demo library has none.").foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("Without a model, photos are denoised with the built-in method.").foregroundStyle(Design.quiet)
                }
                if hasLibraryFolder {
                    InstallModelButton(inspect: Call.inspectDenoiseModel, install: Call.installDenoiseModel) { await load() }
                    pictures
                }
            }
            .navigationTitle("Denoise Models")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { if !isPushed { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } } }
            .sheet(item: $accepting) { model in
                TermsView(model: model, action: "Accept and Download") { change(.downloadDenoiseModel(model.id)) }
            }
            .confirmationDialog("Remove “\(removing?.name ?? "")”?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, titleVisibility: .visible) {
                Button("Remove", role: .destructive) { if let removing { change(.removeDenoiseModel(removing.id)) } }
            } message: {
                Text("Photos already denoised with it stay as they are until the cache is emptied.")
            }
    }

    private var pictures: some View {
        Section {
            Toggle("Denoise Open Photos by Itself", isOn: Binding { makesByItself } set: { makesByItself = $0; change(.denoiseSettings(["auto": JSON($0)])) })
                .accessibilityIdentifier("denoise-auto")
            Picker("Keep at Most", selection: Binding { limit } set: { limit = $0; change(.denoiseSettings(["cacheGb": JSON($0)])) }) {
                ForEach(Set([2, 5, 10, 20, 50, limit]).sorted(), id: \.self) { Text(Int64($0 << 30).formatted(.byteCount(style: .memory))).tag($0) }
            }
            if let kept {
                LabeledContent("Stored Now", value: kept.bytes.formatted(.byteCount(style: .memory)))
                Button("Delete Denoised Pictures…", role: .destructive) { isEmptying = true }
                    .disabled(kept.files == 0)
                    .confirmationDialog("Delete Denoised Pictures?", isPresented: $isEmptying, titleVisibility: .visible) {
                        Button("Delete", role: .destructive) { change(.clearDenoised) }
                    } message: {
                        Text("Your photos and edits stay. The pictures are made again when they are needed, which takes time and battery.")
                    }
            }
        } header: {
            Text("Denoised Pictures")
        } footer: {
            Text("A model's result is stored, so a photo is denoised only once. Turned off, photos are denoised when you ask for it or export them.").foregroundStyle(Design.quiet)
        }
    }

    private func row(_ model: ModelTerms) -> some View {
        let download = downloads.first { $0.id == model.id }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading) {
                    Text(verbatim: "\(model.name) \(model.version)").font(.headline)
                    Text(verbatim: model.licence).font(.footnote).foregroundStyle(Design.quiet)
                }
                Spacer()
                if download?.isBusy == true {
                    Button("Cancel") { change(.cancelDenoiseDownload(model.id)) }
                } else if model.isInstalled {
                    Menu {
                        Toggle("Use for New Photos", isOn: Binding { model.isDefault } set: { change(.denoiseByDefault(with: $0 ? model.id : nil)) })
                        Button("Remove…", systemImage: "trash", role: .destructive) { removing = model }
                    } label: {
                        Label("Installed", systemImage: "checkmark.circle")
                    }
                } else if model.downloadHost != nil {
                    Button("Download…") { accepting = model }
                }
            }
            .buttonStyle(.bordered)
            if let download, download.isBusy {
                ProgressView(value: min(download.bytes ?? 0, download.total ?? 1), total: max(download.total ?? 1, 1))
                    .accessibilityLabel("Download")
            }
            if let error = download?.error { Text(error).font(.footnote).foregroundStyle(.red) }
        }
        .frame(minHeight: Design.row)
    }

    private func change(_ call: Call) {
        Task {
            await library.run(call).value
            await load()
        }
    }

    private func load() async {
        // (asking installs a download that has arrived, so ask first)
        downloads = await library.ask(.denoiseDownloads, as: ModelDownloads.self)?.downloads ?? []
        guard let listing = await library.ask(.denoiseModels, as: Listing.self) else { return }
        models = listing.models.map(ModelTerms.init)
        hasLibraryFolder = listing.dir != nil
        (makesByItself, limit) = (listing.auto ?? makesByItself, listing.cacheGb ?? limit)
        if hasLibraryFolder { kept = await library.ask(.denoiseUse, as: Status.self)?.cache }
    }

    private func watch() async {
        while !Task.isCancelled {
            await load()
            try? await Task.sleep(for: downloads.contains(where: \.isBusy) ? .milliseconds(500) : .seconds(3))
        }
    }
}

/// Who made a model and what may be done with it, to accept before anything is downloaded or installed.
struct TermsView: View {
    let model: ModelTerms
    let action: LocalizedStringKey
    let onAccept: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Model", value: "\(model.name) \(model.version)")
                    LabeledContent("License", value: model.licence.isEmpty ? String(localized: "Not Stated") : model.licence)
                    if let commercial = model.allowsCommercialUse {
                        LabeledContent("Commercial Use", value: commercial ? String(localized: "Allowed") : String(localized: "Not Allowed"))
                    }
                    if let host = model.downloadHost { LabeledContent("From", value: host) }
                    if let bytes = model.downloadBytes { LabeledContent("Size", value: bytes.formatted(.byteCount(style: .file))) }
                    if let url = model.url { Link("Read the License", destination: url) }
                }
                if let notice = model.notice, !notice.isEmpty { Section("Notice") { Text(verbatim: notice).font(.footnote) } }
            }
            .navigationTitle("Before You Install")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action) {
                        onAccept()
                        dismiss()
                    }
                    .accessibilityIdentifier("accept-terms")
                }
            }
        }
    }
}

/// Reads a model file's terms, shows them, and installs it once they are accepted.
struct InstallModelButton: View {
    let inspect: (String) -> Call
    let install: (String, ModelTerms) -> Call
    let onInstalled: () async -> Void
    @State private var isChoosing = false
    @State private var file: URL?
    @State private var accepting: ModelTerms?
    @State private var isWorking = false
    @Environment(LibraryModel.self) private var library

    var body: some View {
        Button("Install from Files…", systemImage: "folder") { isChoosing = true }
            .disabled(isWorking)
            .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.data]) { result in
                Task { await library.report { try await read(result.get()) } }
            }
            .sheet(item: $accepting) { model in
                TermsView(model: model, action: "Accept and Install") { Task { await accept(model) } }
            }
    }

    private func read(_ url: URL) async throws {
        file = url
        accepting = await withAccess(to: [url]) { paths in await library.ask(inspect(paths[0]), as: JSON.self) }.map(ModelTerms.init)
    }

    private func accept(_ model: ModelTerms) async {
        guard let file else { return }
        isWorking = true
        await withAccess(to: [file]) { paths in await library.run(install(paths[0], model)).value }
        isWorking = false
        await onInstalled()
    }
}
