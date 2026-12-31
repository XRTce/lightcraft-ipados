import AppIntents
import SwiftUI

@main
struct LightCraftPadApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model: LibraryModel
    @State private var importer: ImportModel
    @State private var backup: BackupModel
    @State private var storage: StorageModel
    @State private var exporter: ExportModel
    @State private var merger: MergeModel
    @State private var servers: ServerModel
    @State private var sync: SyncModel
    @Environment(\.scenePhase) private var phase

    init() {
        let model = LibraryModel()
        model.limitPace = DeviceLimit.now
        _model = State(initialValue: model)
        _importer = State(initialValue: ImportModel(library: model))
        _backup = State(initialValue: BackupModel(library: model))
        let storage = StorageModel(library: model)
        _storage = State(initialValue: storage)
        let servers = ServerModel(library: model)
        let sync = SyncModel(library: model, servers: servers)
        _servers = State(initialValue: servers)
        _sync = State(initialValue: sync)
        let exporter = ExportModel(library: model, outbox: sync.outbox)
        exporter.fetch = { try await sync.bringBack($0) }
        storage.isElsewhere = { sync.isFreed($0) }
        sync.filesChanged = {
            model.redrawAll()
            await storage.refresh()
        }
        _exporter = State(initialValue: exporter)
        _merger = State(initialValue: MergeModel(library: model))
        AppDelegate.library = model
        Staging.removeAll()
        EmptiedFiles.clear()
        AppDependencyManager.shared.add(dependency: model)
        AppDependencyManager.shared.add(dependency: exporter)
    }

    var body: some Scene {
        WindowGroup { shared(Group { if Device.isPhone { PhoneShell() } else { ShellView() } }) }
            .commands { AppMenus(library: model) }
        WindowGroup("Photo", id: "photo", for: UInt64.self) { photo in shared(PhotoWindow(photo: photo.wrappedValue)) }
    }

    /// UI tests of the light and dark look. Everywhere else the system decides.
    private static let demoLook: ColorScheme? = {
        #if DEBUG
        switch UserDefaults.standard.string(forKey: "demoLook") {
        case "dark": return .dark
        case "light": return .light
        default: return nil
        }
        #else
        return nil
        #endif
    }()

    /// Any window may be the first after a launch: iPadOS brings back those that were open.
    private func shared(_ window: some View) -> some View {
        Group {
            if let error = model.openFailure { LibraryUnavailableView(error: error) } else { window }
        }
            .debugOverlay()
            .environment(model)
            .environment(importer)
            .environment(backup)
            .environment(storage)
            .task {
                // (the engine reads originals by path, so their folders are opened first)
                await storage.openFolders()
                model.start()
            }
            .task(id: model.engine == nil) { if model.engine != nil { await model.ahead.load(model) } }
            .task(id: phase) { if phase == .active { await storage.watch() } }
            .task(id: phase) { if phase == .active { await sync.watch() } }
            .onChange(of: phase) { if phase == .background { Task { await sync.enterBackground() } } }
            .preferredColorScheme(Self.demoLook)
            .environment(exporter)
            .environment(merger)
            .environment(servers)
            .environment(sync)
            .followsLifecycle(of: model, phase: phase)
    }
}
