import AuthenticationServices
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
                        Button("Sign In Again…", systemImage: "person.badge.key") { newKey = server }
                        Button("Address Away from Home…", systemImage: "globe") { (moving, away) = (server, server.away ?? "") }
                        Button("Remove", systemImage: "trash", role: .destructive) { removing = server }
                    }
                    .swipeActions { Button("Remove", role: .destructive) { removing = server } }
                }
                Button("Sign In to Immich…", systemImage: "person.badge.key") { adding = true }.accessibilityIdentifier("server-add")
            } footer: {
                Text("Import photos from an Immich server of your own. Keys are kept in this device's Keychain, not in the library.").foregroundStyle(Design.quiet)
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

/// Signing in to a server, or giving it a key by hand.
struct ServerForm: View {
    let server: SavedServer?
    @Environment(ServerModel.self) private var model
    @Environment(SyncModel.self) private var sync
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var browser
    @State private var address: String
    @State private var name: String
    @State private var email = ""
    @State private var password = ""
    @State private var key = ""
    @State private var mayReplace: Bool
    @State private var asksPassword = false
    @State private var entersKey = false
    @State private var problem: String?
    /// The problem is with the key that was typed, and is told there.
    @State private var byKey = false
    @State private var work: Task<Void, Never>?
    @State private var leftOpen = false

    init(server: SavedServer?) {
        self.server = server
        _address = State(initialValue: server?.address ?? "")
        _name = State(initialValue: server?.name ?? "")
        _mayReplace = State(initialValue: server?.mayReplace ?? true)
    }

    private var isUnprotected: Bool { address.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("http://") }
    private var isReady: Bool { !address.isEmpty && work == nil && (!asksPassword || !email.isEmpty && !password.isEmpty) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Address", text: $address, prompt: Text(verbatim: "https://photos.example.com"))
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(server != nil)
                        .accessibilityIdentifier("server-address")
                    TextField("Name", text: $name)
                } footer: {
                    if isUnprotected {
                        Text("This address is not encrypted: what you sign in with and the photos can be read by others on the network.").foregroundStyle(Design.quiet).accessibilityIdentifier("server-unprotected")
                    }
                }
                Section {
                    if asksPassword {
                        TextField("Email", text: $email).textContentType(.username).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityIdentifier("server-email")
                        SecureField("Password", text: $password).textContentType(.password).accessibilityIdentifier("server-password")
                    }
                    Button { signIn() } label: {
                        HStack {
                            Label("Sign In to Immich", systemImage: "person.badge.key")
                            Spacer()
                            if work != nil { ProgressView() }
                        }
                        .contentShape(.rect)
                    }
                    .disabled(!isReady)
                    .accessibilityIdentifier("server-sign-in")
                    if let problem, !byKey { Text(problem).foregroundStyle(.red).accessibilityIdentifier("server-problem") }
                } footer: {
                    Text("LightCraft makes a key of its own on the server, which can do only what it needs, and signs out again. It never keeps your password.").foregroundStyle(Design.quiet)
                }
                Section {
                    Toggle("Photos May Go to the Trash There", isOn: $mayReplace).accessibilityIdentifier("server-may-replace")
                } footer: {
                    Text("For photos you delete here, and for exports that take the place of earlier ones. Without it, both stay on the server.").foregroundStyle(Design.quiet)
                }
                Section {
                    DisclosureGroup("Enter a Key Yourself", isExpanded: $entersKey) {
                        SecureField("API Key", text: $key).submitLabel(.go).onSubmit { if !address.isEmpty, !key.isEmpty, work == nil { connect() } }.accessibilityIdentifier("server-key")
                        if let problem, byKey { Text(problem).foregroundStyle(.red).accessibilityIdentifier("server-problem") }
                        Button("Connect") { connect() }.disabled(address.isEmpty || key.isEmpty || work != nil)
                        DisclosureGroup("Rights the Key Needs") {
                            Text(verbatim: (Immich.rights + (mayReplace ? [Immich.rightToReplace] : [])).joined(separator: "\n")).font(.footnote.monospaced()).textSelection(.enabled)
                        }
                        Text("Create the key in Immich under Account Settings, API Keys.").font(.footnote).foregroundStyle(Design.quiet)
                    }
                }
            }
            .navigationTitle(server == nil ? "Add Server" : "Sign In Again")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { work?.cancel(); dismiss() } }
            }
            .alert("Signed In", isPresented: $leftOpen) { Button("OK") { dismiss() } } message: {
                Text("The key is ready, but the server did not answer when LightCraft wanted to sign out. In Immich, you can end that sign-in under Account Settings, Authorized Devices.")
            }
        }
        .interactiveDismissDisabled(work != nil)
        .onAppear { if server != nil, sync.settings.deletes == true { mayReplace = true } }
    }

    private func signIn() {
        byKey = false
        run {
            // (a known server keeps its address, also when it answers at its other one now)
            let found: String
            if let server {
                if let away = server.away, await Immich(address: server.address, key: "")?.answers(within: 5) != true { found = away } else { found = server.address }
            } else {
                let typed = address
                found = try await ImmichSignIn.find(typed)
                address = found
                // (it was not said that nothing is encrypted there: the person sees it first)
                if found.hasPrefix("http://"), !typed.contains("://") { return }
            }
            guard let to = Immich(address: found, key: "") else { throw ImmichError.notFound }
            let signIn = ImmichSignIn(server: to), ways = try await signIn.ways()
            let session: ImmichSignIn.Session
            if asksPassword {
                session = try await signIn.logIn(email: email, password: password)
            } else if ways.browser {
                do { session = try await signIn.throughBrowser(browser) } catch is CancellationError {
                    // (who closed the page may want the other way)
                    if ways.password { asksPassword = true }
                    return
                }
            } else if ways.password {
                asksPassword = true
                return
            } else { throw ImmichSignIn.Problem.noWay }
            let made = try await model.makeKey(signIn, session, for: server?.address ?? found, name: name, mayReplace: mayReplace)
            password = ""
            if made.isLeftOpen { leftOpen = true } else { dismiss() }
        }
    }

    private func connect() {
        byKey = true
        run {
            try await model.add(address: address, name: name, key: key)
            dismiss()
        }
    }

    private func run(_ job: @escaping () async throws -> Void) {
        problem = nil
        work = Task {
            do { try await job() } catch is CancellationError {} catch { problem = serverText(error) }
            work = nil
        }
    }
}

func serverText(_ error: any Error) -> String {
    switch error as? ServerError {
    case .KeyRejected: String(localized: "The server did not accept the key. It may have expired or been deleted: sign in again.")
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
