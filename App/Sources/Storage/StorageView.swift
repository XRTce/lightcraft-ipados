import LightCraftBridge
import SwiftUI

/// Settings: photos whose originals stay on drives, their smart previews, and missing originals.
struct StorageView: View {
    @Environment(StorageModel.self) private var storage
    @Environment(LibraryModel.self) private var library
    @State private var picking = false
    /// What the folder being picked is for.
    @State private var finding = false
    @State private var smartPreviews = true
    @State private var forgetting: StorageModel.Folder?
    @State private var previews: SmartPreviews?

    private nonisolated struct SmartPreviews: Decodable, Sendable { let count: Int; let bytes: Int64 }

    private var withoutPreview: [UInt64] { storage.photos.values.filter { !$0.offline && !$0.smartPreview }.map(\.id) }

    var body: some View {
        Form {
            folders
            previewSection
            FreeUpSection()
            if !storage.offline.isEmpty { missing }
        }
        .navigationTitle("Photos on Drives")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: storage.photos.count + library.tasks.count) { previews = try? await library.engine?.ask(.smartPreviews) }
        .refreshable {
            if await storage.openFolders() { library.redrawAll() }
            await storage.refresh()
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { picked in
            guard case .success(let folder) = picked else { return }
            Task { if finding { await storage.find(in: folder) } else { await storage.add(folder, smartPreviews: smartPreviews) } }
        }
        .confirmationDialog("Forget This Folder?", isPresented: Binding { forgetting != nil } set: { if !$0 { forgetting = nil } }, titleVisibility: .visible, presenting: forgetting) { folder in
            Button("Forget Folder", role: .destructive) {
                storage.forget(folder)
                Task { await storage.refresh() }
            }
        } message: { folder in
            Text("Its ^[\(storage.count(in: folder)) photo](inflect: true) will stay in the library with all edits, but the originals can't be read until you choose the folder again.")
        }
        .alert("Photos on Drives", isPresented: Binding { storage.outcome != nil } set: { if !$0 { storage.outcome = nil } }) {
            Button("OK") {}
        } message: {
            Text(storage.outcome ?? "")
        }
    }

    private var folders: some View {
        Section {
            ForEach(storage.folders) { folder in
                LabeledContent {
                    Text(storage.isConnected(folder) ? "Connected" : "Not Connected")
                } label: {
                    Label {
                        Text(folder.name)
                        Text("^[\(storage.count(in: folder)) photo](inflect: true)")
                    } icon: {
                        Image(systemName: storage.isConnected(folder) ? "externaldrive" : "externaldrive.badge.xmark")
                    }
                }
                .swipeActions { Button("Forget", role: .destructive) { forgetting = folder } }
                .contextMenu { Button("Forget Folder…", systemImage: "trash", role: .destructive) { forgetting = folder } }
            }
            Toggle("Make Smart Previews", isOn: $smartPreviews)
            Button("Add Photos without Copying…") { pick(toFind: false) }
                .disabled(storage.isAdding)
                .accessibilityIdentifier("storage-add")
            if storage.isAdding {
                let task = library.tasks.first { $0.kind == "scan" || $0.kind == "import" }
                ProgressView(value: task.flatMap { $0.total > 0 ? Double(min($0.done, $0.total)) / Double($0.total) : nil }) { Text("Adding photos…") }
            }
        } header: {
            Text("Folders on Drives")
        } footer: {
            Text("The originals stay where they are and take no space on this device. LightCraft does not change them. Photos with a smart preview can be edited while the drive is away.").foregroundStyle(Design.quiet)
        }
    }

    @ViewBuilder private var previewSection: some View {
        // (nothing to say without a library on disk)
        if previews != nil || !storage.photos.isEmpty {
            Section("Smart Previews") {
                if let previews {
                    LabeledContent("On This Device", value: "\(previews.count) (\(previews.bytes.formatted(.byteCount(style: .file))))")
                }
                if !withoutPreview.isEmpty {
                    Button("Make for ^[\(withoutPreview.count) Connected Photo](inflect: true)") { library.run(.makeSmartPreviews(of: withoutPreview)) }
                        .disabled(library.tasks.contains { $0.kind == "smartPreviews" })
                }
                if let task = library.tasks.first(where: { $0.kind == "smartPreviews" }) {
                    ProgressView(value: task.total > 0 ? Double(min(task.done, task.total)) / Double(task.total) : nil) { Text("Making smart previews…") }
                }
                let made = storage.photos.values.filter { $0.smartPreview && !$0.offline }.map(\.id)
                if !made.isEmpty {
                    Button("Delete Those of Connected Photos", role: .destructive) {
                        Task {
                            await library.run(.deleteSmartPreviews(of: made)).value
                            await storage.refresh()
                        }
                    }
                }
            }
        }
    }

    private var missing: some View {
        Section {
            LabeledContent("Out of Reach", value: storage.offline.count.formatted())
            LabeledContent("Of These with a Smart Preview", value: storage.offline.count { $0.smartPreview }.formatted())
            Button("Look for Them in a Folder…") { pick(toFind: true) }
                .accessibilityIdentifier("storage-find")
        } header: {
            Text("Missing Originals")
        } footer: {
            Text("Connect the drive they are on, or choose the folder they are in now. Ratings, keywords and albums work without the originals.").foregroundStyle(Design.quiet)
        }
    }

    private func pick(toFind: Bool) {
        finding = toFind
        picking = true
    }
}

/// Over the editor's photo: what works while the original is away. Empty when it is there.
struct OfflineNotice: View {
    let photo: UInt64
    @Environment(StorageModel.self) private var storage
    @Environment(SyncModel.self) private var sync
    @State private var isFetching = false

    var body: some View {
        if sync.isFreed(photo) {
            HStack {
                Label("The original is in Immich. You are editing the smart preview; exports fetch the original.", systemImage: "icloud")
                if isFetching { ProgressView() } else {
                    Button("Download") {
                        isFetching = true
                        Task {
                            await sync.library.report { try await sync.bringBack([photo]) }
                            isFetching = false
                        }
                    }
                    .frame(minHeight: Design.row)
                    .accessibilityIdentifier("original-download")
                }
            }
            .font(.footnote)
            .padding(.horizontal, 12)
            .glassEffect(in: .rect(cornerRadius: 14))
            .padding(8)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("offline-notice")
        } else if let state = storage.photos[photo], state.offline {
            let place = storage.drive(of: state).map { String(localized: "“\($0)” isn't connected.") } ?? String(localized: "The original is missing.")
            Label {
                Text(place)
                    + Text(verbatim: " ")
                    + Text(state.smartPreview ? "You are editing the smart preview; exports are small until it is back." : "The photo can't be edited until it is back.")
            } icon: {
                Image(systemName: "externaldrive.badge.xmark")
            }
            .font(.footnote)
            .padding(10)
            .glassEffect(in: .rect(cornerRadius: 14))
            .padding(8)
            .accessibilityIdentifier("offline-notice")
        }
    }
}
