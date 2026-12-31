import Foundation
import LightCraftBridge
import Observation

/// A face in a photo, as the face commands list it.
nonisolated struct Face: Decodable, Hashable, Identifiable, Sendable {
    nonisolated struct Box: Decodable, Hashable, Sendable { let x0: Double; let y0: Double; let x1: Double; let y1: Double }
    nonisolated struct Suggestion: Decodable, Hashable, Sendable { let name: String; let score: Double }
    let photo: UInt64
    let index: Int
    let view: Box
    let suggestion: Suggestion?
    var id: String { "\(photo).\(index)" }
    var part: Part { Part(x: view.x0, y: view.y0, width: view.x1 - view.x0, height: view.y1 - view.y0) }
}

/// `faces.models.list`.
nonisolated struct FaceModels: Decodable, Sendable {
    nonisolated struct Licence: Decodable, Sendable { let name: String; let url: String?; let notice: String? }
    nonisolated struct Model: Decodable, Identifiable, Sendable {
        let id: String
        let name: String
        let role: String
        let licence: Licence
        let provenance: String?
        let sizeBytes: Int64
        let installed: Bool
        let selected: Bool
        /// Where it can be downloaded from; `nil`: nowhere.
        let downloadHost: String?
        /// Which to choose and why; of a model LightCraft has not tried, what its maker says about it.
        var about: String? {
            switch id {
            case "sface-2021dec":
                String(localized: "Recommended for most libraries: small, and about seven times faster, so it needs less time and battery. In LightCraft’s own test with 755 faces it suggested a name for 88 of 100, and 97 to 98 of 100 suggestions were right. What it was trained on is not documented, and whether commercial use is allowed is unclear.")
            case "auraface-v1":
                String(localized: "Choose this if you use your photos commercially: its license allows that. It is large and about seven times slower. In the same test it was more hesitant: it suggested a name for 56 of 100 faces, and 96 to 97 of 100 suggestions were right. According to its maker, it recognizes people of some ethnicities less well.")
            default: provenance.flatMap { $0.isEmpty ? nil : $0 }
            }
        }
        var isDetector: Bool { role.lowercased().hasPrefix("detect") }
    }
    let enabled: Bool
    let models: [Model]

    /// Finding faces and telling them apart are two models; both must be there.
    var canStart: Bool { models.contains { $0.isDetector && $0.installed } && models.contains { !$0.isDetector && $0.installed } }
    var isReady: Bool { enabled && models.contains { $0.isDetector && $0.installed } && models.contains { !$0.isDetector && $0.installed && $0.selected } }
}

/// The people view: who is in the library, faces without a name, and the models that find them.
@Observable
final class PeopleModel {
    nonisolated struct Unnamed: Decodable, Sendable { let total: Int; let faces: [Face] }
    nonisolated struct Progress: Decodable, Sendable { let photosDone: Int?; let pendingPhotos: Int; let saveError: String? }
    nonisolated struct Downloads: Decodable, Sendable {
        nonisolated struct One: Decodable, Identifiable, Sendable { let id: String; let state: String; let bytes: Int64?; let total: Int64?; let error: String? }
        let running: Bool
        let downloads: [One]
    }

    private let library: LibraryModel
    private(set) var models: FaceModels?
    private(set) var people: [Person] = []
    private(set) var unnamed: Unnamed?
    private(set) var progress: Progress?
    private(set) var downloads: [Downloads.One] = []
    /// People the view leaves out. The engine has no such mark, so it stays on this iPad.
    private(set) var hidden: Set<String>
    private static let key = "hiddenPeople"

    init(library: LibraryModel) {
        self.library = library
        hidden = Set(UserDefaults.standard.stringArray(forKey: Self.key) ?? [])
    }

    var shown: [Person] { people.filter { !hidden.contains($0.name) } }

    func loadPeople() async {
        await library.report { people = try await library.engine?.people().sorted { $0.photos > $1.photos } ?? [] }
    }

    func refresh() async {
        models = await library.ask(.faceModels)
        await loadPeople()
        unnamed = await library.ask(.unnamedFaces)
        if models?.isReady == true { progress = await library.ask(.faceProgress) }
    }

    /// Follow the scan while the view is open.
    func watch() async {
        await refresh()
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let before = progress?.pendingPhotos, before > 0 else { continue }
            await refresh()
        }
    }

    /// Download the models that are missing, one after the other. The person has accepted their terms.
    func download(_ wanted: [FaceModels.Model]) async {
        for model in wanted {
            await library.run(.downloadFaceModel(model.id)).value
            while !Task.isCancelled {
                guard let now = await library.ask(.faceDownloads, as: Downloads.self) else { break }
                downloads = now.downloads
                guard let mine = now.downloads.first(where: { $0.id == model.id }), mine.state == "running" || mine.state == "done" else { break }
                try? await Task.sleep(for: .milliseconds(400))
            }
            if let error = downloads.first(where: { $0.id == model.id })?.error { library.failure = error }
        }
        downloads = []
        await refresh()
        if models?.isReady == false, wanted.allSatisfy({ model in models?.models.contains { $0.id == model.id && $0.installed } == true }) {
            await library.run(.recognizeFaces(true)).value
            await refresh()
        }
    }

    func recognize(_ on: Bool) async {
        await library.run(.recognizeFaces(on)).value
        await refresh()
    }

    /// Another recognition model that is on this iPad. Faces are compared again with it.
    func use(_ model: FaceModels.Model) async {
        await library.run(.useFaceModel(model.id)).value
        await refresh()
    }

    /// `faces.models.inspect`.
    nonisolated struct Inspected: Decodable, Sendable {
        let fileName: String
        let model: FaceModels.Model?
        let assumptions: [String]
        let reason: String?
        let alreadyInstalled: Bool
    }

    /// A model file from Files, copied to where the engine can read it at any time.
    func inspect(_ file: URL) async -> (URL, Inspected)? {
        var found: (URL, Inspected)?
        await library.report {
            let copy = try await Task.detached {
                let access = file.startAccessingSecurityScopedResource()
                defer { if access { file.stopAccessingSecurityScopedResource() } }
                let folder = FileManager.default.temporaryDirectory.appending(path: "face-model-\(UUID().uuidString)", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let copy = folder.appending(path: file.lastPathComponent)
                try FileManager.default.copyItem(at: file, to: copy)
                return copy
            }.value
            do {
                guard let answer = try await library.engine?.ask(.inspectFaceModel(copy.path(percentEncoded: false)), as: Inspected.self) else { return }
                found = (copy, answer)
            } catch {
                Self.discard(copy)
                throw error
            }
        }
        return found
    }

    func install(_ file: URL) async {
        await library.run(.installFaceModel(file.path(percentEncoded: false))).value
        Self.discard(file)
        await refresh()
    }

    nonisolated static func discard(_ copy: URL) { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }

    func remove(_ model: FaceModels.Model) async {
        await library.run(.removeFaceModel(model.id)).value
        await refresh()
    }

    func cancelDownload() { for one in downloads where one.state == "running" { library.run(.cancelFaceDownload(one.id)) } }

    func name(_ faces: [Face], _ name: String?) async {
        await library.run(.name(faces, name)).value
        await refresh()
    }

    func hide(_ name: String, _ hide: Bool) {
        if hide { hidden.insert(name) } else { hidden.remove(name) }
        UserDefaults.standard.set(Array(hidden), forKey: Self.key)
    }

    /// The name another person has already, in any capitals.
    func existing(_ name: String, except: String) -> Person? {
        people.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame && $0.name.localizedCaseInsensitiveCompare(except) != .orderedSame }
    }

    func rename(_ person: String, to name: String, merge: Bool) async {
        await library.run(.renamePerson(person, to: name, merge: merge)).value
        if hidden.contains(person) { hide(person, false) }
        await refresh()
    }

    nonisolated deinit {}
}

/// How hard background work may go on this iPad now.
nonisolated enum DeviceLimit {
    /// `battery` 0 to 1; `nil` when it is not known.
    static func pace(_ wanted: Pace, hot: Bool, saving: Bool, battery: Double?, charging: Bool) -> Pace {
        if wanted == .pause || hot { return .pause }
        if !charging, let battery, battery < 0.2 { return .pause }
        return saving ? .light : wanted
    }

    /// How pictures are drawn while a finger moves a slider: at which part of the screen's resolution, and how often at most.
    /// The picture that follows when it rests is always whole.
    static func drafts(heat: ProcessInfo.ThermalState, isSaving: Bool) -> (scale: Double, perSecond: Double) {
        switch heat {
        case .nominal where !isSaving: (1, 60)
        case .nominal, .fair: (0.7, 40)
        default: (0.5, 25)
        }
    }
}
