import ServiceManagement
import SwiftUI

@main
struct LinkApp: App {
    // (a plain value: what `@State` holds is not there yet in `init`)
    private let model = LinkApp.model()

    init() { if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil { model.start() } }

    #if DEBUG
        private static var asked: (any DispatchSourceSignal)?
    #endif

    private static func model() -> LinkModel {
        #if DEBUG
            // A library and a server of a test: a folder with `settings.json`, `key` and `port` (see docs/sync.md).
            if let test = ProcessInfo.processInfo.environment["LINK_TEST"].map({ URL(filePath: $0) }), let settings = try? JSONDecoder().decode(LinkModel.Settings.self, from: Data(contentsOf: test.appending(path: "settings.json"))) {
                func text(_ name: String) -> String { ((try? String(contentsOf: test.appending(path: name), encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
                let model = LinkModel(app: AppDriver(port: Int(text("port"))), home: test, settings: settings, key: text("key"), id: "test-mac")
                // (`kill -USR1`: the menu's “Continue on …”)
                signal(SIGUSR1, SIG_IGN)
                asked = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
                asked?.setEventHandler { MainActor.assumeIsolated { if let near = model.near.first { model.handOver(to: near) } } }
                asked?.resume()
                return model
            }
        #endif
        return LinkModel()
    }

    var body: some Scene {
        MenuBarExtra("LightCraft Link", systemImage: model.problem == nil ? "arrow.triangle.2.circlepath" : "exclamationmark.arrow.triangle.2.circlepath") { LinkMenu(model: model) }
        Settings { LinkSettings(model: model) }
    }
}

private struct LinkMenu: View {
    @Bindable var model: LinkModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        if model.settings.address.isEmpty {
            Text("Not connected to Immich")
        } else if let problem = model.problem {
            Text(problem)
        } else if model.isFetching {
            Text("Getting a photo…")
        } else {
            Text("\(model.linked) photos in sync")
        }
        if let note = model.note { Text(note) }
        let open = model.openElsewhere
        if !open.isEmpty {
            Divider()
            ForEach(open, id: \.device.id) { device, place in
                Button("Continue “\(place.name.isEmpty ? String(localized: "Photo") : place.name)” from \(device.name)") { model.goOn(place) }
            }
        }
        ForEach(model.devices.filter { model.near.contains($0.id) }) { device in
            Button("Continue on \(device.name)") { model.handOver(to: device.id) }.disabled(!model.canHandOver)
        }
        Divider()
        Toggle("Show Live What the iPad Edits", isOn: $model.settings.follows)
        Toggle("Get All Photos from Immich", isOn: $model.settings.getsAll)
        if !model.missing.isEmpty { Text("\(model.missing.count) photos are only in Immich") }
        Divider()
        Button("Settings…") {
            NSApp.activate()
            openSettings()
        }
        .keyboardShortcut(",")
        Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

private struct LinkSettings: View {
    @Bindable var model: LinkModel
    @State private var address = ""
    @State private var away = ""
    @State private var key = ""
    @State private var problem: String?
    @State private var isWorking = false
    @State private var isPicking = false
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section {
                TextField("Immich Address", text: $address, prompt: Text(verbatim: "https://photos.example.com"))
                TextField("Address Away from Home", text: $away, prompt: Text("Optional"))
                SecureField("API Key", text: $key)
                HStack {
                    if let problem { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                    Spacer()
                    if isWorking { ProgressView().controlSize(.small) }
                    if !model.settings.address.isEmpty { Button("Disconnect") { model.disconnect(); address = ""; away = "" } }
                    Button("Connect") { connect() }.disabled(address.isEmpty || key.isEmpty || isWorking).keyboardShortcut(.defaultAction)
                }
            } footer: {
                Text("The same server and account as on the iPad. The key is kept in this Mac's Keychain.").foregroundStyle(.secondary)
            }
            Section {
                TextField("Name of This Mac", text: $model.settings.name)
                LabeledContent("Photos from Immich") {
                    Text(model.settings.folder).lineLimit(1).truncationMode(.middle)
                    Button("Choose…") { isPicking = true }
                }
                Toggle("Open at Login", isOn: $opensAtLogin).onChange(of: opensAtLogin) {
                    do { if opensAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { problem = error.localizedDescription }
                }
            } footer: {
                Text("LightCraft must be open and accept other programs: in LightCraft, Settings, AI Agents. Everything stays on this Mac and your server; no AI is involved.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { (address, away) = (model.settings.address, model.settings.away ?? "") }
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.folder]) { if case .success(let folder) = $0 { model.settings.folder = folder.path(percentEncoded: false) } }
    }

    private func connect() {
        func whole(_ text: String) -> String {
            let text = text.trimmingCharacters(in: .whitespaces)
            let full = text.isEmpty || text.contains("://") ? text : "https://\(text)"
            return full.hasSuffix("/") ? String(full.dropLast()) : full
        }
        isWorking = true
        Task {
            do { try await model.connect(address: whole(address), away: whole(away), key: key); (key, problem) = ("", nil) } catch { problem = error.localizedDescription }
            isWorking = false
        }
    }
}
