import SwiftUI

/// What every newly imported photo gets, and the size of the preview cache. Saved with the library.
struct LibraryPreferencesView: View {
    @Environment(LibraryModel.self) private var library
    @State private var shown: LibraryPreferences?
    @State private var presets: [Preset] = []
    @State private var creator = ""
    @State private var copyright = ""
    @FocusState private var field: Field?

    private enum Field { case creator, copyright }
    private nonisolated struct Preset: Decodable, Identifiable, Sendable { let id: String; let name: String; let group: String }

    private static let sizes = [256, 512, 1024, 2048, 5120, 10240, 20480]

    var body: some View {
        Form {
            if let shown {
                Section {
                    presetPicker("Raw Photos", shown.import.rawPreset) { ["rawPreset": JSON($0 ?? "default")] }
                    presetPicker("Other Photos", shown.import.otherPreset) { ["otherPreset": JSON($0 ?? "default")] }
                    Toggle(
                        "Sharpness and Noise as the Camera Set Them",
                        isOn: Binding { shown.import.cameraDetail ?? false } set: { change(["import": ["cameraDetail": JSON($0)]]) })
                } header: {
                    Text("New Photos Start With")
                } footer: {
                    Text("Only photos imported from now on. The camera's settings are taken from raw files that contain them.").foregroundStyle(Design.quiet)
                }
                Section {
                    TextField("Creator", text: $creator).focused($field, equals: .creator).accessibilityIdentifier("preferences-creator")
                    TextField("Copyright", text: $copyright).focused($field, equals: .copyright)
                } header: {
                    Text("Written into New Photos")
                } footer: {
                    Text("Photos that already name a creator or a copyright keep theirs.").foregroundStyle(Design.quiet)
                }
                Section {
                    Picker("Space for Previews", selection: Binding { shown.cacheMb } set: { change(["cacheMb": JSON($0)]) }) {
                        ForEach(Array(Set(Self.sizes + [shown.cacheMb])).sorted(), id: \.self) { size in
                            Text(Int64(size) * 1_048_576, format: .byteCount(style: .memory)).tag(size)
                        }
                    }
                } header: {
                    Text("Previews")
                } footer: {
                    Text("Previews make the grid fast. They are made again when needed, so a smaller cache loses nothing.").foregroundStyle(Design.quiet)
                }
                Section {
                    aheadPicker("While Going Through Photos", library.ahead.culling) { await library.ahead.set(culling: $0, library) }
                    aheadPicker("While Editing", library.ahead.editing) { await library.ahead.set(editing: $0, library) }
                } header: {
                    Text("Next Photos Kept Ready")
                } footer: {
                    Text("They open at once, but use memory and battery.").foregroundStyle(Design.quiet)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .navigationTitle("New Photos and Previews")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            presets = await library.ask(.developPresets) ?? []
            show(await library.ask(.preferences()))
        }
        // (written when the person leaves the field or the page, not at every letter)
        .onChange(of: field) { saveTexts() }
        .onDisappear { saveTexts() }
    }

    private func presetPicker(_ title: LocalizedStringKey, _ now: String?, _ change: @escaping (String?) -> [String: JSON]) -> some View {
        Picker(title, selection: Binding { now } set: { self.change(["import": .object(change($0))]) }) {
            Text("Default Settings").tag(String?.none)
            ForEach(presets) { Text("\($0.group): \($0.name)").tag(String?.some($0.id)) }
        }
    }

    private func aheadPicker(_ title: LocalizedStringKey, _ now: Int, _ change: @escaping (Int) async -> Void) -> some View {
        Picker(title, selection: Binding { now } set: { count in Task { await change(count) } }) {
            ForEach(Set([0, 1, 2, 3, 5, now]).sorted(), id: \.self) { Text($0 == 0 ? "None" : "\($0)").tag($0) }
        }
    }

    private func change(_ parameters: [String: JSON]) { Task { show(await library.ask(.preferences(parameters))) } }

    private func show(_ now: LibraryPreferences?) {
        guard let now else { return }
        if shown == nil || field == nil { (creator, copyright) = (now.import.creator ?? "", now.import.copyright ?? "") }
        shown = now
    }

    private func saveTexts() {
        guard let shown, creator != shown.import.creator ?? "" || copyright != shown.import.copyright ?? "" else { return }
        change(["import": ["creator": JSON(creator), "copyright": JSON(copyright)]])
    }
}
