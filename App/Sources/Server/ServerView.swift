import LightCraftBridge
import SwiftUI

/// The photo servers, to add, open and remove.
struct ServersView: View {
    @Environment(ServerModel.self) private var model
    @Environment(LibraryModel.self) private var library
    @State private var adding = false
    @State private var removing: SavedServer?
    @State private var newKey: SavedServer?
    @State private var moving: SavedServer?
    @State private var away = ""

    var body: some View {
        List {
            Section {
                ForEach(model.servers) { server in
                    NavigationLink { ServerAlbumsView(server: server).environment(model) } label: {
                        VStack(alignment: .leading) {
                            Text(server.name)
                            Text(server.address).font(.caption).foregroundStyle(Design.quiet)
                        }
                    }
                    .accessibilityIdentifier("server")
                    .contextMenu {
                        Button("New Key…", systemImage: "key") { newKey = server }
                        Button("Address Away from Home…", systemImage: "globe") { (moving, away) = (server, server.away ?? "") }
                        Button("Remove", systemImage: "trash", role: .destructive) { removing = server }
                    }
                    .swipeActions { Button("Remove", role: .destructive) { removing = server } }
                }
                Button("Add Server…", systemImage: "plus") { adding = true }.accessibilityIdentifier("server-add")
            } footer: {
                Text("Import photos from an Immich server of your own. Keys are kept in this iPad's Keychain, not in the library.").foregroundStyle(Design.quiet)
            }
        }
        .navigationTitle("Photo Servers")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $adding) { ServerForm(server: nil).environment(model) }
        .sheet(item: $newKey) { ServerForm(server: $0).environment(model) }
        .alert("Address Away from Home", isPresented: Binding { moving != nil } set: { if !$0 { moving = nil } }, presenting: moving) { server in
            TextField(text: $away, prompt: Text(verbatim: "https://photos.example.com")) { Text("Address") }.keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Save") { do { try model.setAway(away, for: server) } catch { library.failure = text(of: error) } }
            Button("Cancel", role: .cancel) {}
        } message: { server in
            Text("Used when \(server.address) doesn't answer.")
        }
        .confirmationDialog("Remove This Server?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, titleVisibility: .visible, presenting: removing) { server in
            Button("Remove", role: .destructive) { model.remove(server) }
        } message: { _ in
            Text("Photos you imported stay in your library, and nothing changes on the server.")
        }
    }
}

struct ServerForm: View {
    let server: SavedServer?
    @Environment(ServerModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var address: String
    @State private var name: String
    @State private var key = ""
    @State private var problem: String?
    @State private var checking = false

    init(server: SavedServer?) {
        self.server = server
        _address = State(initialValue: server?.address ?? "")
        _name = State(initialValue: server?.name ?? "")
    }

    private var isUnprotected: Bool { SavedServer.address(from: address)?.hasPrefix("http://") == true }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Address", text: $address, prompt: Text(verbatim: "https://photos.example.com"))
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(server != nil)
                        .accessibilityIdentifier("server-address")
                    TextField("Name", text: $name)
                    SecureField("API Key", text: $key).accessibilityIdentifier("server-key")
                } footer: {
                    if !address.isEmpty, isUnprotected { Text("This address is not encrypted: the key and the photos can be read by others on the network.").foregroundStyle(Design.quiet) }
                }
                if let problem { Text(problem).foregroundStyle(.red).accessibilityIdentifier("server-problem") }
                Section {
                    DisclosureGroup("Rights the Key Needs") {
                        Text(verbatim: Immich.rights.joined(separator: "\n")).font(.footnote.monospaced()).textSelection(.enabled)
                    }
                } footer: {
                    Text("Create the key in Immich under Account Settings, API Keys. “All” is enough; for sending and sync alone these will do.").foregroundStyle(Design.quiet)
                }
            }
            .navigationTitle(server == nil ? "Add Server" : "New Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if checking { ProgressView() } else { Button("Connect") { connect() }.disabled(address.isEmpty || key.isEmpty) }
                }
            }
        }
        .interactiveDismissDisabled(checking)
    }

    private func connect() {
        checking = true
        Task {
            do {
                try await model.add(address: address, name: name, key: key)
                dismiss()
            } catch {
                problem = serverText(error)
            }
            checking = false
        }
    }
}

func serverText(_ error: any Error) -> String {
    switch error as? ServerError {
    case .KeyRejected: String(localized: "The server did not accept the key. It may have expired: create a new one on the server and enter it here.")
    case .Failed(let message): message
    case nil: text(of: error)
    }
}

/// The albums of a server.
private struct ServerAlbumsView: View {
    let server: SavedServer
    @Environment(ServerModel.self) private var model
    @State private var connection: PhotoServer?
    @State private var albums: [ServerAlbum] = []
    @State private var problem: String?
    @State private var attempt = 0

    var body: some View {
        List {
            if let connection {
                NavigationLink("All Photos") { ServerPhotosView(connection: connection, album: nil).environment(model) }
                Section("Albums") {
                    ForEach(albums, id: \.id) { album in
                        NavigationLink { ServerPhotosView(connection: connection, album: album).environment(model) } label: {
                            LabeledContent(album.name, value: Int(album.photos), format: .number)
                        }
                    }
                }
            }
        }
        .overlay {
            if let problem {
                ServerProblem(problem: problem) { attempt += 1 }
            } else if connection == nil {
                ProgressView()
            }
        }
        .navigationTitle(server.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: attempt) {
            problem = nil
            do {
                let connection = try await model.connect(server)
                albums = try await ServerModel.reach { try connection.albums() }
                self.connection = connection
            } catch {
                problem = serverText(error)
            }
        }
    }
}

private struct ServerProblem: View {
    let problem: String
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("The Server Can't Be Used", systemImage: "network.slash")
        } description: {
            Text(problem)
        } actions: {
            Button("Try Again", action: retry)
        }
    }
}

/// Photos on the server, to choose and import.
private struct ServerPhotosView: View {
    let connection: PhotoServer
    let album: ServerAlbum?
    @Environment(ServerModel.self) private var model
    @Environment(LibraryModel.self) private var library
    @State private var photos: [ServerPhoto] = []
    @State private var chosen: Set<String> = []
    @State private var page: UInt32 = 0
    @State private var more = true
    @State private var loading = false
    @State private var problem: String?

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 4)], spacing: 4) {
                ForEach(photos, id: \.id) { photo in
                    ServerCell(photo: photo, connection: connection, isChosen: chosen.contains(photo.id)) {
                        if chosen.remove(photo.id) == nil { chosen.insert(photo.id) }
                    }
                    .onAppear { if photo.id == photos.last?.id { load() } }
                }
            }
            if loading { ProgressView().padding() }
            if let problem, !photos.isEmpty {
                VStack { Text(problem); Button("Try Again", action: load) }.padding()
            }
        }
        .overlay {
            if photos.isEmpty, let problem { ServerProblem(problem: problem, retry: load) }
            if photos.isEmpty, !more { ContentUnavailableView("No Photos", systemImage: "photo.on.rectangle") }
        }
        .navigationTitle(album?.name ?? String(localized: "All Photos"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem { Button(chosen.isEmpty ? "Select All Shown" : "Select None") { chosen = chosen.isEmpty ? Set(photos.map(\.id)) : [] }.disabled(photos.isEmpty) }
            ToolbarItem(placement: .confirmationAction) {
                if model.importing {
                    ProgressView()
                } else {
                    Button("Import \(chosen.count)") {
                        let picked = photos.filter { chosen.contains($0.id) }
                        chosen = []
                        Task { await model.importPhotos(picked, from: connection, album: album?.name) }
                    }
                    .disabled(chosen.isEmpty)
                    .accessibilityIdentifier("server-import")
                }
            }
        }
        .safeAreaInset(edge: .bottom) { if model.importing { progress } }
        .alert("Import Finished", isPresented: Binding { model.result != nil } set: { if !$0 { model.result = nil } }, presenting: model.result) { _ in
            Button("OK") {}
        } message: { result in
            Text(Self.summary(result))
        }
        .task { load() }
    }

    @ViewBuilder private var progress: some View {
        if let task = library.tasks.first(where: { ["download", "import"].contains($0.kind) }) {
            HStack {
                ProgressView(value: task.total > 0 ? min(1, Double(task.done) / Double(task.total)) : nil) { Text(translated(task.label)) }
                Button("Stop") { Task { await library.report { try await library.engine?.cancelTask(task.id) } } }
            }
            .padding()
            .background(.bar)
        }
    }

    static func summary(_ result: ImportSummary) -> String {
        var lines = [counted("Imported: ^[\(result.imported.count) photo](inflect: true).")]
        if result.duplicates > 0 { lines.append(String(localized: "In the library already: \(Int(result.duplicates)).")) }
        if !result.failed.isEmpty { lines.append(String(localized: "\(result.failed.count) failed: \(result.failed.prefix(3).map { "\($0.path): \($0.reason)" }.joined(separator: "; "))")) }
        if result.cancelled { lines.append(String(localized: "You stopped it before the last photo.")) }
        if let stopped = result.stopped { lines.append(String(localized: "It ended early: \(stopped)")) }
        return lines.joined(separator: "\n")
    }

    private func load() {
        guard more, !loading else { return }
        loading = true
        problem = nil
        let next = page + 1, album = album?.id
        Task { [connection] in
            do {
                let found = try await ServerModel.reach { try connection.photos(album: album, page: next) }
                // (photos added on the server meanwhile move others to the next page)
                let known = Set(photos.map(\.id))
                photos += found.photos.filter { !known.contains($0.id) }
                more = found.more
                page = next
            } catch {
                problem = serverText(error)
            }
            loading = false
        }
    }
}

private struct ServerCell: View {
    let photo: ServerPhoto
    let connection: PhotoServer
    let isChosen: Bool
    let choose: () -> Void
    @State private var image: UIImage?

    var body: some View {
        Button(action: choose) {
            Color(.secondarySystemBackground)
                .aspectRatio(1, contentMode: .fit)
                .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
                .clipped()
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: isChosen ? "checkmark.circle.fill" : "circle").symbolRenderingMode(.palette)
                        .foregroundStyle(.white, isChosen ? Color.accentColor : .white).font(.title3).shadow(radius: 2).padding(6)
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect()
        .accessibilityLabel(photo.name)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .task(id: photo.id) {
            let id = photo.id
            image = try? await ServerModel.reach { [connection] in UIImage(data: try connection.thumbnail(id: id)) }
        }
    }
}
