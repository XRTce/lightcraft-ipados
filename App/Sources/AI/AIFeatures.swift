import Foundation
import OSLog

/// The features that work with trained models: what is there, and getting what is missing. One tap gets a feature's models,
/// installs them and switches it on. Lives as long as the library, so a download goes on when its page is closed.
@Observable
final class AIFeatures {
    nonisolated deinit {}
    /// Those that need a download. Everything else comes with the app or with iPadOS.
    enum Feature: String, CaseIterable, Identifiable { case denoise, people; var id: Self { self } }

    enum State: Equatable {
        case unknown, missing, ready
        /// 0 to 1.
        case getting(Double)
        case failed(String)
    }

    private(set) var states: [Feature: State] = [:]
    /// What LightCraft offers for a feature and is not here yet.
    private(set) var denoiser: ModelTerms?
    private(set) var faces: [FaceModels.Model] = []
    /// Counts up when a feature became ready: views ask again.
    private(set) var finished = 0
    @ObservationIgnored private unowned let library: LibraryModel
    @ObservationIgnored private var tasks: [Feature: Task<Void, Never>] = [:]
    private static let log = Logger(subsystem: "io.github.xrtce.LightCraftPad", category: "ai")

    init(library: LibraryModel) { self.library = library }

    func state(_ feature: Feature) -> State { states[feature] ?? .unknown }
    var missing: [Feature] { Feature.allCases.filter { state($0) == .missing } }

    func bytes(_ feature: Feature) -> Int64 {
        switch feature {
        case .denoise: denoiser?.downloadBytes ?? 0
        case .people: faces.reduce(0) { $0 + $1.sizeBytes }
        }
    }
    static func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }

    private nonisolated struct Listing: Decodable, Sendable { let models: [JSON]; let dir: String? }

    func refresh() async {
        if let listing = await library.ask(.denoiseModels, as: Listing.self) {
            let models = listing.models.map(ModelTerms.init)
            denoiser = models.first { !$0.isInstalled && $0.downloadHost != nil }
            // (one of the person's own is as good)
            set(.denoise, models.contains(where: \.isInstalled) ? .ready : denoiser == nil || listing.dir == nil ? .unknown : .missing)
        }
        if let models = await library.ask(.faceModels, as: FaceModels.self) {
            faces = Self.wanted(models)
            set(.people, models.isReady ? .ready : faces.isEmpty && !models.canStart ? .unknown : .missing)
        }
    }

    /// What finding people still needs: the one that finds faces, and unless there is one already, the first that tells them apart.
    static func wanted(_ models: FaceModels) -> [FaceModels.Model] {
        func first(_ isDetector: Bool) -> FaceModels.Model? {
            let some = models.models.filter { $0.isDetector == isDetector }
            return some.contains(where: \.installed) ? nil : some.first { $0.downloadHost != nil }
        }
        return [first(true), first(false)].compactMap { $0 }
    }

    private func set(_ feature: Feature, _ state: State) {
        // (a look at the list does not end a download, nor hide why one failed)
        switch self.state(feature) {
        case .getting: return
        case .failed where state != .ready: return
        default: if self.state(feature) != state { states[feature] = state }
        }
    }

    // MARK: Get

    /// Only after the person accepted the terms. `photo`: denoise this one with the new model right away.
    func get(_ features: [Feature], for photo: UInt64? = nil) {
        for feature in features where tasks[feature] == nil {
            states[feature] = .getting(0)
            tasks[feature] = Task {
                do {
                    switch feature {
                    case .denoise: try await getDenoiser(for: photo)
                    case .people: try await getFaces()
                    }
                    states[feature] = .ready
                    finished += 1
                } catch is CancellationError { states[feature] = .missing } catch { states[feature] = .failed(error.localizedDescription) }
                tasks[feature] = nil
                await refresh()
            }
        }
    }

    func cancel(_ feature: Feature) {
        tasks[feature]?.cancel()
        switch feature {
        case .denoise: if let denoiser { library.run(.cancelDenoiseDownload(denoiser.id)) }
        case .people: for model in faces { library.run(.cancelFaceDownload(model.id)) }
        }
    }

    private func getDenoiser(for photo: UInt64?) async throws {
        guard let engine = library.engine, let model = denoiser else { return }
        try await engine.run(.downloadDenoiseModel(model.id))
        try await follow(.denoise, [(model.id, model.downloadBytes ?? 1)], 0, .denoiseDownloads)
        try await engine.run(.denoiseByDefault(with: model.id))
        if let photo { try await engine.run(.denoise(photo, with: model.id)) }
    }

    private func getFaces() async throws {
        guard let engine = library.engine else { return }
        let all = faces.map { ($0.id, $0.sizeBytes) }
        for (at, model) in faces.enumerated() {
            try await engine.run(.downloadFaceModel(model.id))
            try await follow(.people, all, at, .faceDownloads)
        }
        try await engine.run(.recognizeFaces(true))
    }

    /// Until `all[at]` is installed. (Asking is what installs a download that has arrived.)
    private func follow(_ feature: Feature, _ all: [(id: String, bytes: Int64)], _ at: Int, _ ask: Call) async throws {
        let before = all[..<at].reduce(0) { $0 + $1.bytes }, whole = max(1, all.reduce(0) { $0 + $1.bytes })
        while true {
            try Task.checkCancellation()
            let now = try await library.engine?.ask(ask, as: ModelDownloads.self).downloads.first { $0.id == all[at].id }
            // (one that is installed may be gone from the list)
            guard let now else { return }
            if let error = now.error { throw Problem(error) }
            if now.state == "cancelled" { throw CancellationError() }
            states[feature] = .getting(min(1, (Double(before) + (now.bytes ?? 0)) / Double(whole)))
            if !now.isBusy { return }
            try await Task.sleep(for: .milliseconds(300))
        }
    }

    // MARK: AI Defringe

    /// The model for AI Defringe is our own and small, so it comes with the app (`tools/defringe`). One the person installed stays.
    func installDefringe() async {
        guard let engine = library.engine, let file = Bundle.main.url(forResource: "defringe", withExtension: "onnx") else { return }
        do {
            let path = file.path(percentEncoded: false), ours = try await engine.ask(.inspectDefringeModel(path), as: JSON.self)
            let there = try await engine.ask(Call("aiDefringe.status"), as: JSON.self)["model"]
            if there != .null, there["id"] != ours["id"] || there["version"] == ours["version"] { return }
            try await engine.run(.installDefringeModel(path, ModelTerms(json: ours)))
        } catch { Self.log.error("defringe: \(error.localizedDescription, privacy: .public)") }
    }
    static let ownDefringe = "lightcraft-ipados-defringe"
}
