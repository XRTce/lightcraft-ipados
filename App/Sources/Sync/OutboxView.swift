import SwiftUI

/// Exports on their way to a server, and the last ones that arrived.
struct OutboxView: View {
    @Environment(SyncModel.self) private var sync
    @State private var linking: Outbox.Parcel?
    @State private var discarding: Outbox.Parcel?

    private var outbox: Outbox { sync.outbox }

    var body: some View {
        List {
            if let pause = outbox.pause {
                Section { Label(pause, systemImage: "wifi.exclamationmark").font(.footnote).accessibilityIdentifier("outbox-pause") } footer: {
                    Text("It is tried again by itself. The exports are kept on this device until then.").foregroundStyle(Design.quiet)
                }
            }
            ForEach(outbox.parcels) { row($0) }
        }
        .overlay {
            if outbox.parcels.isEmpty {
                ContentUnavailableView("Nothing to Send", systemImage: "tray", description: Text("Exports to Immich wait here until the server has them."))
            }
        }
        .navigationTitle("Outbox")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $linking) { LinkForm(parcel: $0) }
    }

    private func row(_ parcel: Outbox.Parcel) -> some View {
        let items = outbox.items(of: parcel), failed = items.filter { $0.step == .failed }, done = parcel.total - items.count
        return VStack(alignment: .leading, spacing: 8) {
            LabeledContent {
                Text(parcel.made, format: .dateTime.day().month().hour().minute()).font(.footnote).foregroundStyle(Design.quiet)
            } label: {
                Text(parcel.target.album.isEmpty ? String(localized: "No Album") : parcel.target.album).font(.headline)
            }
            if items.isEmpty {
                Label(counted("^[\(parcel.total) photo](inflect: true) in Immich"), systemImage: "checkmark.circle").font(.subheadline)
            } else {
                ProgressView(value: Double(done), total: Double(max(parcel.total, 1))) { Text("\(done) of \(parcel.total) sent").font(.subheadline).monospacedDigit() }
            }
            ForEach(Array(Set(failed.compactMap(\.reason))).sorted(), id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.footnote) }
            ForEach(parcel.notes, id: \.self) { Text($0).font(.footnote).foregroundStyle(Design.quiet) }
            HStack(spacing: 20) {
                if !failed.isEmpty { Button("Try Again") { outbox.retry(parcel) }.accessibilityIdentifier("outbox-retry") }
                if parcel.target.albumID != nil { Button("Copy Link…") { linking = parcel }.accessibilityIdentifier("outbox-link") }
                if !items.isEmpty {
                    Button("Give Up…") { discarding = parcel }
                        .confirmationDialog("Give Up This Export?", isPresented: Binding { discarding?.id == parcel.id } set: { if !$0 { discarding = nil } }, titleVisibility: .visible) {
                            Button("Give Up", role: .destructive) { outbox.discard(parcel) }
                        } message: {
                            Text("What has not arrived is not sent. Your photos and their edits stay as they are.")
                        }
                }
            }
            .buttonStyle(.borderless)
            .frame(minHeight: Design.row)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("outbox-parcel")
    }
}

/// A link to an album on the server, for people without an account there.
struct LinkForm: View {
    let parcel: Outbox.Parcel
    @Environment(ServerModel.self) private var servers
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var options = Immich.LinkOptions(until: Calendar.current.date(byAdding: .month, value: 1, to: .now))
    @State private var isWorking = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Ends", isOn: Binding { options.until != nil } set: { options.until = $0 ? Calendar.current.date(byAdding: .month, value: 1, to: .now) : nil })
                    if let until = options.until { DatePicker("On", selection: Binding { until } set: { options.until = $0 }, in: Date.now..., displayedComponents: .date) }
                    // (a new one for others to type, not one of the person's own)
                    TextField("Password (optional)", text: $options.password).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Toggle("Allow Downloads", isOn: $options.download)
                    Toggle("Show Camera and Location", isOn: $options.details)
                } footer: {
                    Text("Whoever has the link sees the whole album “\(parcel.target.album)”, also what is added to it later. It can be taken back on the server.").foregroundStyle(Design.quiet)
                }
                if let problem { Label(problem, systemImage: "exclamationmark.triangle") }
            }
            .navigationTitle("Link to the Album")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if isWorking { ProgressView() } else { Button("Copy Link") { Task { await make() } }.accessibilityIdentifier("link-copy") }
                }
            }
        }
        .presentationSizing(.form)
    }

    private func make() async {
        guard let album = parcel.target.albumID, let server = servers.server(parcel.target.server) else { return problem = String(localized: "This server was removed from the app.") }
        isWorking = true
        defer { isWorking = false }
        do {
            var link = try await servers.immich(server).link(toAlbum: album, options)
            // (others are not at home)
            if let away = server.away, let url = URL(string: away) { link = url.appending(path: "share/\(link.lastPathComponent)") }
            UIPasteboard.general.url = link
            library.notice = String(localized: "Link Copied")
            dismiss()
        } catch { problem = text(of: error) }
    }
}
