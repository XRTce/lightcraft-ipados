import SwiftUI

/// Settings ▸ Sync: originals and edits in the person's own Immich.
struct SyncView: View {
    @Environment(SyncModel.self) private var sync
    @Environment(ServerModel.self) private var servers
    @Environment(LibraryModel.self) private var library
    @State private var adding = false
    @State private var again: SavedServer?
    @State private var asking: Question?
    @State private var isWorking = false
    @State private var problem: String?
    @State private var turningOff = false
    @State private var sendingLeft = false
    @State private var name = SyncModel.deviceName

    private struct Question: Identifiable { let server: SavedServer; let photos: Int; let bytes: UInt64; var id: String { server.id } }

    var body: some View {
        @Bindable var sync = sync
        Form {
            if let server = sync.server {
                Section { status(server) }
                Section {
                    Toggle("Pause", isOn: $sync.settings.isPaused).accessibilityIdentifier("sync-pause")
                    Toggle("Only on Wi-Fi", isOn: $sync.settings.onlyWiFi)
                    Picker("Send Originals", selection: $sync.settings.originals) {
                        Text("All Photos").tag(SyncSettings.Originals.all)
                        Text("Chosen Albums").tag(SyncSettings.Originals.albums)
                        Text("None").tag(SyncSettings.Originals.none)
                    }
                    if sync.settings.originals == .albums { albums }
                    Toggle("Keep Originals in the Archive", isOn: $sync.settings.archives)
                } header: {
                    Text("Originals").foregroundStyle(Design.quiet)
                } footer: {
                    Text("In the archive they don't show in Immich's timeline, so that it has your finished pictures only.").foregroundStyle(Design.quiet)
                }
                Section {
                    Toggle("Keep My Albums There the Same", isOn: Binding { sync.settings.keepsAlbums != false } set: { sync.settings.keepsAlbums = $0 }).accessibilityIdentifier("sync-albums")
                } header: {
                    Text("What Immich Follows").foregroundStyle(Design.quiet)
                } footer: {
                    Text("When you delete photos, LightCraft asks whether to delete them in Immich too. What is deleted in Immich always stays here.").foregroundStyle(Design.quiet)
                }
                Section {
                    Toggle("Load Originals of Opened Photos", isOn: Binding { sync.settings.loadsOpened != false } set: { sync.settings.loadsOpened = $0 }).accessibilityIdentifier("sync-loads-opened")
                    Picker("Get Photos", selection: $sync.settings.gets) {
                        Text("Only Those I Choose").tag(SyncSettings.Gets?.none)
                        Text("From My Other Devices").tag(SyncSettings.Gets?.some(.devices))
                        Text("Everything in Immich").tag(SyncSettings.Gets?.some(.everything))
                    }
                    .accessibilityIdentifier("sync-gets")
                    if sync.settings.gets != nil {
                        Toggle("Keep Their Originals Here Too", isOn: Binding { sync.settings.getsOriginals == true } set: { sync.settings.getsOriginals = $0 }).accessibilityIdentifier("sync-gets-originals")
                        if sync.toGet > 0 { LabeledContent("Still to Get") { Text(sync.toGet, format: .number).monospacedDigit().foregroundStyle(Design.quiet) }.accessibilityIdentifier("sync-to-get") }
                        if let why = sync.getProblem { Label(why, systemImage: "exclamationmark.triangle").font(.footnote) }
                        if !sync.refused.isEmpty {
                            VStack(alignment: .leading) {
                                Text(counted("^[\(sync.refused.count) photo](inflect: true) could not be got"))
                                ForEach(Array(Set(sync.refused.values)).sorted().prefix(3), id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.footnote) }
                                Button("Try Again") { sync.getRefused() }.buttonStyle(.borderless).frame(minHeight: Design.row)
                            }
                        }
                    }
                } header: {
                    Text("Photos from Immich").foregroundStyle(Design.quiet)
                } footer: {
                    Text("They come while the app is open, with their edits, and the newest first. Without originals, a small copy to edit stays here and exports fetch the original. What you delete here does not come back by itself.").foregroundStyle(Design.quiet)
                }
                Section {
                    Toggle("Live Preview Nearby", isOn: $sync.settings.isLinked)
                    if sync.settings.isLinked {
                        Toggle("Remote Control", isOn: Binding { sync.settings.isControllable ?? true } set: { sync.settings.isControllable = $0 }).accessibilityIdentifier("sync-controllable")
                    }
                    LabeledContent("Name") { TextField("Name", text: $name).multilineTextAlignment(.trailing).onSubmit { SyncModel.deviceName = name }.accessibilityIdentifier("sync-name") }
                    ForEach(sync.devices) { device in
                        LabeledContent {
                            if sync.isConnected(device.id) {
                                Label("Connected", systemImage: "checkmark.circle.fill").labelStyle(.titleAndIcon)
                            } else {
                                Text("Last seen \(device.time.formatted(.relative(presentation: .named)))").foregroundStyle(Design.quiet)
                            }
                        } label: {
                            Label(device.name, systemImage: device.symbol)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("sync-device")
                    }
                    if sync.settings.isLinked, sync.devicesNear.isEmpty {
                        Label("No device is connected directly. Open LightCraft there, on the same Wi-Fi and with the same Immich account.", systemImage: "wifi.slash")
                            .font(.footnote).accessibilityIdentifier("sync-none-near")
                    }
                } header: {
                    Text("This Device and Other Devices").foregroundStyle(Design.quiet)
                } footer: {
                    Text("The name tells you on other devices where an edit was made. Nearby, on the same Wi-Fi, they show the photo you edit as you edit it; that connection is encrypted and does not go through the server. Immich is still needed: the devices find each other there.").foregroundStyle(Design.quiet)
                }
                Section {
                    Button("Turn Off Sync…") { turningOff = true }.accessibilityIdentifier("sync-off")
                        .confirmationDialog("Turn Off Sync?", isPresented: $turningOff, titleVisibility: .visible) {
                            Button("Turn Off") { sync.turnOff() }
                        } message: {
                            Text("All photos and edits stay here and on the server. Changes from now on stay on this device.")
                        }
                } footer: {
                    Text("Immich alone is no backup: edits lie in its database, originals in its folders, and both need to be backed up. Keep the library's own backup too.").foregroundStyle(Design.quiet)
                }
            } else {
                Section {
                    ForEach(servers.servers) { server in
                        Button { Task { await ask(server) } } label: { HStack { Text("Sync with \(server.name)"); Spacer(); if isWorking { ProgressView() } }.contentShape(.rect) }
                            .disabled(isWorking).accessibilityIdentifier("sync-on")
                            .confirmationDialog(
                                "Send the Photos That Are Here Too?", isPresented: Binding { asking?.server.id == server.id } set: { if !$0 { asking = nil } }, titleVisibility: .visible, presenting: asking
                            ) { question in
                                Button("Send All") { turnOn(question.server, present: true) }
                                Button("Only New Ones") { turnOn(question.server, present: false) }
                            } message: { question in
                                Text("\(question.photos) photos, \(size(question.bytes)). Those the server has already are not sent again.")
                            }
                    }
                    Button("Sign In to Immich…", systemImage: "person.badge.key") { adding = true }.accessibilityIdentifier("sync-sign-in")
                } footer: {
                    Text("Photos are always imported to this device first. Then their originals go to your Immich server in the background, and every edit after them, so that other devices with this app show the same.").foregroundStyle(Design.quiet)
                }
            }
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").accessibilityIdentifier("sync-problem") }
        }
        .navigationTitle("Sync")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { SyncModel.deviceName = name }
        .sheet(isPresented: $adding) { ServerForm(server: nil) }
        .sheet(item: $again) { ServerForm(server: $0) }
    }

    @ViewBuilder private func status(_ server: SavedServer) -> some View {
        LabeledContent(server.name) { if sync.isMoving { ProgressView() } else if sync.problem == nil, sync.lastSync != nil { Image(systemName: "checkmark").accessibilityLabel("Up to date") } }
        if let problem = sync.problem { Label(problem, systemImage: "wifi.exclamationmark").font(.footnote).accessibilityIdentifier("sync-trouble") }
        if sync.needsKey || !sync.missingRights.isEmpty { Button("Sign In Again…", systemImage: "person.badge.key") { again = server }.accessibilityIdentifier("sync-again") }
        LabeledContent("In Immich") { Text(sync.count(.there), format: .number).foregroundStyle(Design.quiet) }.accessibilityIdentifier("sync-there")
        if sync.toCompare > 0 { LabeledContent("To Compare with Immich") { Text(sync.toCompare, format: .number).monospacedDigit().foregroundStyle(Design.quiet) } }
        let atRisk = sync.atRisk
        if !atRisk.isEmpty {
            VStack(alignment: .leading) {
                Label(counted("^[\(atRisk.count) original](inflect: true) not on this device, and in Immich's trash or deleted there"), systemImage: "exclamationmark.triangle.fill")
                Text("Immich empties its trash after a while. Download them now, or put them back in Immich.").font(.footnote)
                Button("Download the Originals") { Task { await library.report { try await sync.bringBack(atRisk) } } }.buttonStyle(.borderless).frame(minHeight: Design.row)
            }
            .accessibilityIdentifier("sync-at-risk")
        }
        if !sync.troubles.isEmpty {
            VStack(alignment: .leading) {
                Text(counted("The edits of ^[\(sync.troubles.count) photo](inflect: true) could not be synced"))
                ForEach(Array(Set(sync.troubles.values)).sorted().prefix(3), id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.footnote) }
                Button("Try Again") { sync.retryAll() }.buttonStyle(.borderless).frame(minHeight: Design.row)
            }
        }
        let left = sync.left
        if !left.isEmpty {
            LabeledContent("Not in Immich") { Text("\(left.count), \(size(left.reduce(0) { $0 + (sync.photos[$1]?.bytes ?? 0) }))").monospacedDigit().foregroundStyle(Design.quiet) }
            Button("Send All to Immich…", systemImage: "icloud.and.arrow.up") { sendingLeft = true }.accessibilityIdentifier("sync-send-left")
                .confirmationDialog("Send the Photos That Are Here Too?", isPresented: $sendingLeft, titleVisibility: .visible) {
                    Button("Send All") { sync.sendNow(sync.left) }
                } message: {
                    Text("\(left.count) photos, \(size(left.reduce(0) { $0 + (sync.photos[$1]?.bytes ?? 0) })). Those the server has already are not sent again.")
                }
        }
        if sync.toSend > 0 { LabeledContent("To Send") { Text("\(sync.toSend), \(size(sync.remaining))").monospacedDigit().foregroundStyle(Design.quiet) } }
        let failed = sync.photos.values.filter { $0.state == .failed }
        if !failed.isEmpty {
            VStack(alignment: .leading) {
                Text(counted("^[\(failed.count) photo](inflect: true) could not be sent"))
                ForEach(Array(Set(failed.compactMap(\.reason))).sorted().prefix(3), id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.footnote) }
                Button("Try Again") { sync.retryAll() }.buttonStyle(.borderless).frame(minHeight: Design.row).accessibilityIdentifier("sync-retry")
            }
        }
        if let version = sync.needsUpdate {
            Label("Some photos were edited with LightCraft \(version) and have settings this version does not know. Changes to them stay on this device until you update the app.", systemImage: "arrow.down.app").font(.footnote)
        }
        if !sync.missingRights.isEmpty { Label("The API key lacks: \(sync.missingRights.joined(separator: ", "))", systemImage: "key").font(.footnote) }
    }

    private var albums: some View {
        ForEach(library.albums.ordinary) { album in
            Toggle(album.name, isOn: Binding { sync.settings.albums.contains(album.name) } set: {
                if $0 { sync.settings.albums.insert(album.name) } else { sync.settings.albums.remove(album.name) }
            })
            .padding(.leading)
        }
    }

    private func ask(_ server: SavedServer) async {
        isWorking = true
        defer { isWorking = false }
        let (photos, bytes) = await sync.countOfPresent()
        if photos == 0 { turnOn(server, present: true) } else { asking = Question(server: server, photos: photos, bytes: bytes) }
    }

    private func turnOn(_ server: SavedServer, present: Bool) {
        isWorking = true
        Task {
            do { try await sync.turnOn(server, present: present); problem = nil } catch { problem = text(of: error) }
            isWorking = false
        }
    }
}

private extension [Album] {
    /// Those that hold photos the person put in, whatever folder they are in.
    var ordinary: [Album] { flatMap { $0.folder ? $0.children.ordinary : $0.smart == true ? [] : [$0] } }
}

/// In the information panel: where else the photo is.
struct SyncSection: View {
    let photo: UInt64
    @Environment(SyncModel.self) private var sync

    var body: some View {
        if sync.isOn {
            PanelSection(String(localized: "Immich"), id: "info.sync", isOpen: true) {
                VStack(alignment: .leading, spacing: 4) {
                    let synced = sync.photos[photo]
                    Label(SyncText.state(synced), systemImage: SyncText.symbol(synced?.state)).font(.subheadline).accessibilityIdentifier("info-sync")
                    if let reason = synced?.reason { Label(reason, systemImage: "exclamationmark.triangle").font(.footnote) }
                    switch synced?.state {
                    case .failed: Button("Try Again") { sync.sendNow([photo]) }.frame(minHeight: Design.row)
                    case .left, .gone, nil: Button("Send to Immich") { sync.sendNow([photo]) }.frame(minHeight: Design.row).accessibilityIdentifier("info-send")
                    case .there where synced?.isFreed == true:
                        Button("Download the Original") { Task { await sync.library.report { try await sync.bringBack([photo]) } } }.frame(minHeight: Design.row)
                    case .trashed: Button("Put Back in Immich") { sync.restoreInImmich(photo) }.frame(minHeight: Design.row)
                    default: EmptyView()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// Settings ▸ Photos on Drives: originals that are in Immich too need not stay here.
struct FreeUpSection: View {
    @Environment(SyncModel.self) private var sync
    @State private var isAsking = false
    @State private var isWorking = false
    @State private var outcome: String?

    var body: some View {
        if sync.isOn {
            let (photos, bytes) = sync.freeable, freed = sync.photos.values.count { $0.isFreed == true }
            Section {
                if freed > 0 { LabeledContent("Originals Only in Immich") { Text(freed, format: .number).foregroundStyle(Design.quiet) }.accessibilityIdentifier("freed") }
                Button { isAsking = true } label: { LabeledContent("Free Up Space…") { if isWorking { ProgressView() } else { Text(size(bytes)) } } }
                    .disabled(photos.isEmpty || isWorking)
                    .accessibilityIdentifier("free-up")
                    .confirmationDialog("Free Up Space?", isPresented: $isAsking, titleVisibility: .visible) {
                        Button(counted("Delete ^[\(photos.count) Original](inflect: true) Here"), role: .destructive) { free(photos) }
                    } message: {
                        Text("They stay in Immich. Make sure your Immich is backed up: it then has the only copy.")
                    }
            } footer: {
                Text("Deletes originals here that Immich has, after comparing them again. A smart preview stays to edit; exports fetch the original.").foregroundStyle(Design.quiet)
            }
            .alert("Free Up Space", isPresented: Binding { outcome != nil } set: { if !$0 { outcome = nil } }) { Button("OK") {} } message: { Text(outcome ?? "") }
        }
    }

    private func free(_ photos: [UInt64]) {
        isWorking = true
        Task {
            await sync.library.report {
                let kept = try await sync.free(photos)
                outcome = kept.isEmpty ? nil : kept.sorted { $0.key < $1.key }.map { "\($0.key) (\($0.value))" }.joined(separator: "\n")
            }
            isWorking = false
        }
    }
}

nonisolated enum SyncText {
    static func state(_ photo: SyncedPhoto?) -> String {
        if photo?.isFreed == true { return String(localized: "The original is only in Immich") }
        return switch photo?.state {
        case .waiting: String(localized: "Waiting to be sent")
        case .sending: String(localized: "Being sent")
        case .there: String(localized: "In Immich")
        case .failed: String(localized: "Could not be sent")
        case .trashed: String(localized: "In Immich's trash")
        case .gone: String(localized: "No longer in Immich")
        case .left, nil: String(localized: "Only on this device")
        }
    }

    /// What a mark in the grid means.
    static func place(_ symbol: String) -> String {
        switch symbol {
        case "icloud.fill": String(localized: "Only in Immich")
        case "checkmark.icloud": String(localized: "Here and in Immich")
        case "exclamationmark.icloud": String(localized: "Could not be sent")
        case "arrow.up.circle": String(localized: "Waiting to be sent")
        default: String(localized: "Only on this device")
        }
    }

    @MainActor static func symbol(_ state: SyncedPhoto.State?) -> String {
        switch state {
        case .waiting, .sending: "arrow.up.circle"
        case .there: "checkmark.icloud"
        case .failed: "exclamationmark.icloud"
        case .trashed, .gone: "xmark.icloud"
        case .left, nil: Device.isPhone ? "iphone" : "ipad"
        }
    }
}
