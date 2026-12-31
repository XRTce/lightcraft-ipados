import AuthenticationServices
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
        MenuBarExtra { LinkMenu(model: model) } label: { Image(nsImage: symbol.image).accessibilityLabel(title) }
        Settings { LinkSettings(model: model) }
    }

    /// The lynx is filled while another device is connected.
    private var symbol: LinkSymbol { model.problem != nil ? .trouble : model.connected.isEmpty ? .alone : .connected }
    private var title: String {
        model.connected.isEmpty ? "LightCraft Link" : String(localized: "LightCraft Link, connected to \(model.connected.map(\.name).formatted(.list(type: .and)))")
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
        if model.isAppClosed {
            Button(model.app.isRunning ? "Restart LightCraft for Syncing" : "Open LightCraft for Syncing") { model.openApp() }.disabled(model.isOpening)
        }
        if let note = model.note { Text(note) }
        if !model.settings.address.isEmpty {
            Divider()
            // (a button, as the menu shows plain text pale; the settings list the devices)
            ForEach(model.connected) { device in
                Button("Connected to \(device.name)", systemImage: device.symbol) { showSettings() }.labelStyle(.titleAndIcon)
            }
            if model.connected.isEmpty { Label("No device connected", systemImage: "wifi.slash").labelStyle(.titleAndIcon) }
        }
        let open = model.openElsewhere
        if !open.isEmpty {
            Divider()
            ForEach(open, id: \.device.id) { device, place in
                Button("Continue “\(place.name.isEmpty ? String(localized: "Photo") : place.name)” from \(device.name)") { model.goOn(place) }
            }
        }
        ForEach(model.connected) { device in
            Button("Continue on \(device.name)") { model.handOver(to: device.id) }.disabled(!model.canHandOver)
        }
        Divider()
        Toggle("Show Live What Other Devices Edit", isOn: $model.settings.follows)
        Toggle("Remote Control by the iPhone", isOn: Binding { model.settings.isControllable ?? true } set: { model.settings.isControllable = $0 })
        Toggle("Get All Photos from Immich", isOn: $model.settings.getsAll)
        if model.settings.getsAll { Toggle("Also Photos from Other Apps", isOn: Binding { model.settings.getsForeign == true } set: { model.settings.getsForeign = $0 }) }
        if !model.missing.isEmpty { Text("\(model.missing.count) photos are only in Immich") }
        Toggle("Send All Photos to Immich", isOn: Binding { model.settings.sendsAll == true } set: { model.settings.sendsAll = $0 })
        if model.unsent > 0 { Text("\(model.unsent) photos are only on this Mac") }
        let failed = model.stuck.count + model.troubles.count
        if failed > 0 {
            Menu("\(failed) photos could not be synced") {
                ForEach(Array(Set(model.stuck.values).union(model.troubles.values)).sorted().prefix(5), id: \.self) { Text($0) }
                Button("Try Again") { model.retry() }
            }
        }
        Divider()
        Button("Settings…") { showSettings() }.keyboardShortcut(",")
        Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    private func showSettings() {
        NSApp.activate()
        openSettings()
    }
}

private struct LinkSettings: View {
    @Bindable var model: LinkModel
    @State private var address = ""
    @State private var away = ""
    @State private var key = ""
    @State private var problem: String?
    @State private var email = ""
    @State private var password = ""
    @State private var asksPassword = false
    @State private var work: Task<Void, Never>?
    @Environment(\.webAuthenticationSession) private var browser
    @State private var isPicking = false
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section {
                TextField("Immich Address", text: $address, prompt: Text(verbatim: "https://photos.example.com"))
                TextField("Address Away from Home", text: $away, prompt: Text("Optional"))
                if asksPassword {
                    TextField("Email", text: $email).textContentType(.username)
                    SecureField("Password", text: $password).textContentType(.password)
                }
                HStack {
                    if let problem { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                    Spacer()
                    if work != nil { ProgressView().controlSize(.small); Button("Cancel") { work?.cancel() } }
                    if !model.settings.address.isEmpty { Button("Disconnect") { model.disconnect(); address = ""; away = "" }.disabled(work != nil) }
                    Button(model.settings.address.isEmpty || model.settings.address != address ? "Sign In to Immich" : "Sign In Again") { signIn() }
                        .disabled(address.isEmpty || work != nil || asksPassword && (email.isEmpty || password.isEmpty)).keyboardShortcut(.defaultAction)
                }
            } footer: {
                VStack(alignment: .leading) {
                    if address.lowercased().hasPrefix("http://") { Text("This address is not encrypted: what you sign in with and the photos can be read by others on the network.") }
                    Text("The same server and account as in LightCraft on your iPad or iPhone. LightCraft Link makes a key of its own there, which can do only what it needs, keeps it in this Mac's Keychain, and signs out again. It never keeps your password.")
                }
                .foregroundStyle(.secondary)
            }
            Section {
                DisclosureGroup("Enter a Key Yourself") {
                    SecureField("API Key", text: $key)
                    Text("It needs: \(Immich.linkRights.joined(separator: ", "))").font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                    HStack { Spacer(); Button("Connect") { connect() }.disabled(address.isEmpty || key.isEmpty || work != nil) }
                }
            }
            if !model.settings.address.isEmpty {
                Section("Other Devices") {
                    ForEach(model.devices) { device in
                        LabeledContent {
                            if model.near.contains(device.id) { Label("Connected", systemImage: "checkmark.circle.fill").labelStyle(.titleAndIcon) } else { Text("Last seen \(device.time.formatted(.relative(presentation: .named)))") }
                        } label: { Label(device.name, systemImage: device.symbol) }
                    }
                    if model.connected.isEmpty {
                        Text("No device is connected directly. Open LightCraft there, on the same Wi-Fi and with the same Immich account.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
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
                Text("Open LightCraft from LightCraft Link's menu: only then the two can talk to each other. Until you quit it, other programs on this Mac could talk to LightCraft too, but nothing from the network. Everything stays on this Mac and your server; no AI is involved.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { (address, away) = (model.settings.address, model.settings.away ?? "") }
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.folder]) { if case .success(let folder) = $0 { model.settings.folder = folder.path(percentEncoded: false) } }
    }

    private func signIn() {
        run {
            let typed = address, found = typed == model.settings.address ? typed : try await ImmichSignIn.find(typed)
            address = found
            // (it was not said that nothing is encrypted there: the person sees it first)
            if found.hasPrefix("http://"), !typed.contains("://") { return }
            var to = found
            if let other = Self.whole(away), await Immich(address: found, key: "")?.answers(within: 5) != true { to = other }
            guard let server = Immich(address: to, key: "") else { throw ImmichError.notFound }
            let signIn = ImmichSignIn(server: server), ways = try await signIn.ways()
            let session: ImmichSignIn.Session
            if asksPassword {
                session = try await signIn.logIn(email: email, password: password)
            } else if ways.browser {
                do { session = try await signIn.throughBrowser(browser) } catch is CancellationError {
                    if ways.password { asksPassword = true }
                    return
                }
            } else if ways.password {
                asksPassword = true
                return
            } else { throw ImmichSignIn.Problem.noWay }
            let made = try await model.makeKey(signIn, session, address: found, away: Self.whole(away) ?? "")
            (password, asksPassword) = ("", false)
            if made.isLeftOpen { problem = String(localized: "Connected, but the server did not answer when LightCraft Link wanted to sign out. In Immich, you can end that sign-in under Account Settings, Authorized Devices.") }
        }
    }

    private func connect() {
        run {
            try await model.connect(address: Self.whole(address) ?? "", away: Self.whole(away) ?? "", key: key)
            key = ""
        }
    }

    private static func whole(_ text: String) -> String? {
        var text = text.trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("/") { text.removeLast() }
        return text.isEmpty ? nil : text.contains("://") ? text : "https://\(text)"
    }

    private func run(_ job: @escaping () async throws -> Void) {
        problem = nil
        work = Task {
            do { try await job() } catch is CancellationError {} catch { problem = error.localizedDescription }
            work = nil
        }
    }
}
