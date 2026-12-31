import SwiftUI

/// Where in Immich an export goes: which server, a new album or one that is there, and what happens to earlier exports.
struct ImmichDestination: View {
    let photos: [UInt64]
    /// `nil` while several presets run, which say themselves what they leave out.
    let settings: Binding<ExportSettings>?
    @Environment(ExportModel.self) private var exporter
    @Environment(ServerModel.self) private var servers
    @Environment(SyncModel.self) private var sync
    @Environment(LibraryModel.self) private var library
    @State private var albums: [Immich.Album] = []
    @State private var problem: String?
    @State private var isLoading = false
    @State private var adding = false
    @State private var attempt = 0
    /// Photos that were exported there before.
    @State private var again = 0

    private var target: Binding<ImmichTarget> {
        Binding { exporter.immich ?? ImmichTarget(server: servers.servers.first?.address ?? "") } set: { exporter.immich = $0 }
    }

    var body: some View {
        Group {
            if servers.servers.isEmpty {
                Button("Sign In to Immich…", systemImage: "person.badge.key") { adding = true }.accessibilityIdentifier("export-add-server")
            } else {
                if servers.servers.count > 1 {
                    Picker("Server", selection: target.server) { ForEach(servers.servers) { Text($0.name).tag($0.address) } }
                }
                Menu {
                    Button("New Album", systemImage: "plus") { target.wrappedValue.albumID = nil; target.wrappedValue.album = name; isNaming = true }
                    Button("No Album", systemImage: "rectangle.slash") { (target.wrappedValue.albumID, target.wrappedValue.album) = (nil, ""); isNaming = false }
                    Divider()
                    ForEach(albums, id: \.id) { album in Button(album.name) { (target.wrappedValue.albumID, target.wrappedValue.album) = (album.id, album.name) } }
                } label: {
                    LabeledContent("Album") {
                        if isLoading { ProgressView() } else {
                            Text(target.wrappedValue.albumID != nil ? target.wrappedValue.album : target.wrappedValue.album.isEmpty ? String(localized: "No Album") : String(localized: "New Album"))
                        }
                    }
                    .contentShape(.rect)
                }
                .accessibilityIdentifier("export-immich-album")
                if target.wrappedValue.albumID == nil, isNaming {
                    TextField("Name of the New Album", text: target.album).accessibilityIdentifier("export-immich-name")
                }
                if again > 0 {
                    Picker("Exported There Before", selection: target.replaces) {
                        Text("Replace").tag(true)
                        Text("Add").tag(false)
                    }
                    .accessibilityIdentifier("export-immich-again")
                }
                if let settings, settings.wrappedValue.format.isRendered {
                    Toggle("Leave Out Location and Camera", isOn: Binding {
                        settings.wrappedValue[flag: "removeLocation", default: false] && ["allExceptCamera", "copyright", "none"].contains(settings.wrappedValue.metadata)
                    } set: {
                        settings.wrappedValue[flag: "removeLocation", default: false] = $0
                        settings.wrappedValue.metadata = $0 ? "allExceptCamera" : "all"
                    })
                    .accessibilityIdentifier("export-immich-private")
                }
                if let problem {
                    // (the export waits in the outbox until the server answers)
                    LabeledContent {
                        Button("Try Again") { attempt += 1 }
                    } label: { Text(problem).font(.footnote).foregroundStyle(Design.quiet) }
                }
            }
        }
        .sheet(isPresented: $adding) { ServerForm(server: nil) }
        .task(id: "\(servers.servers.count) \(target.wrappedValue.server) \(attempt)") { await load() }
    }

    /// Where they were exported to before, else after the album the photos are in, else the day.
    private var name: String {
        if let earlier { return earlier }
        if library.state.source["kind"].string == "album", !library.state.title.isEmpty { return library.state.title }
        if let shared { return shared }
        let first = library.photos.first { photos.contains($0.id) }?.captured.flatMap(EngineLibrary.date) ?? .now
        return first.formatted(date: .long, time: .omitted)
    }
    /// The first album that has all the photos.
    @State private var shared: String?
    /// The album they were exported to last, all of them.
    private var earlier: String? {
        let albums = photos.map { sync.outbox.exports(of: $0, on: exporter.immich?.server ?? "").last?.album }
        return Set(albums).count == 1 ? albums[0] : nil
    }
    /// Suggested once. After that the person's choice stays, also when this scrolls away and comes back.
    @State private var isSuggested = false
    /// (the field stays while its text is cleared)
    @State private var isNaming = true

    private func load() async {
        guard let server = servers.server(exporter.immich?.server ?? sync.settings.server) ?? servers.servers.first else { return }
        let first = !isSuggested || exporter.immich == nil
        if first {
            exporter.immich = ImmichTarget(server: server.address, album: name, replaces: true)
            isSuggested = true
        }
        let before = exporter.immich
        if first, let engine = library.engine, let all = try? await engine.syncPhotos() {
            let chosen = Set(photos), sets = all.filter { chosen.contains($0.id) }.map { Set($0.albums) }
            shared = sets.dropFirst().reduce(sets.first ?? []) { $0.intersection($1) }.min()
        }
        // (typed meanwhile?)
        if first, exporter.immich == before {
            let name = name
            exporter.immich?.album = name
        }
        again = photos.count { !sync.outbox.exports(of: $0, on: server.address).isEmpty }
        isLoading = true
        defer { isLoading = false }
        do {
            let all = try await servers.immich(server).albums()
            guard !Task.isCancelled else { return }
            (albums, problem) = (all, nil)
            // (exporting a second time fills the same album)
            if exporter.immich?.albumID == nil, let there = all.first(where: { $0.name == exporter.immich?.album }) { exporter.immich?.albumID = there.id }
        } catch is CancellationError {} catch { (albums, problem) = ([], text(of: error)) }
    }
}
