import Foundation
import LightCraftBridge
import Observation

/// What the views show of the engine, kept current by its change events. The one place errors are reported.
@Observable
final class LibraryModel {
    private(set) var engine: Engine?
    private(set) var photos: [GridPhoto] = []
    /// The active photo's develop panel.
    private(set) var develop: Develop?
    /// The active photo's settings that are no sliders: crop, masks, spots, curves.
    private(set) var edits: Edits?
    private(set) var state = LibraryState()
    private(set) var albums: [Album] = []
    private(set) var folders: [LibraryFolder] = []
    /// Date headers of the grid.
    private(set) var groups: [PhotoGroup] = []
    private(set) var history = EditHistory(undo: nil, redo: nil)
    @ObservationIgnored let emptiedFiles = EmptiedFiles()
    private(set) var tasks: [BackgroundTask] = []
    /// The album that the key B and “Add to…” fill. `nil`: the Quick Collection, which the engine makes with its first photo.
    private(set) var targetAlbum: UInt64?
    /// Where those photos go now; `nil` while there is no Quick Collection yet.
    private(set) var quickTarget: UInt64?
    /// The filter was put aside to see all photos, and can be brought back.
    private(set) var filterIsAside = false
    /// Edits to the active photo also change the other chosen ones.
    private(set) var isAutoSyncing = false
    /// The presets that are in each photo since the app was opened, the last one on top.
    var presets: [UInt64: [AppliedPreset]] = [:]
    /// AI features and their models.
    @ObservationIgnored private(set) lazy var features = AIFeatures(library: self)
    /// Counts up when presets, albums or HDR brackets came from another device.
    var shelfTaken = 0
    /// Counts the photo drags that are over, wherever they were let go.
    var endedDrags = 0
    /// How many photos are chosen while a finger still chooses; the engine hears of them when it rests.
    private(set) var sweptCount: Int?
    func countWhileSweeping(_ count: Int?) { if sweptCount != count { sweptCount = count } }
    /// Said for a moment, without asking for an answer.
    var notice: String?
    /// Counts the reasons to redraw each photo; views use it in `task(id:)`.
    private(set) var versions: [UInt64: Int] = [:]
    private(set) var version = 0
    var failure: String?
    /// `.pause` while the person draws or scrolls.
    var pace = Pace.normal
    /// Editors on screen, in all windows.
    @ObservationIgnored private var editors = 0
    func editorAppeared() { editors += 1 }
    func editorDisappeared() {
        editors -= 1
        if editors == 0 { Task { await report { try await engine?.freeStages() } } }
    }
    /// Slows background work down when the battery is low or the iPad is hot.
    var limitPace: (Pace) -> Pace = { $0 }

    /// Makes the next photos ready.
    let ahead = Ahead()
    /// The editor's pictures of the last photos.
    let rendered = RenderedPictures()

    let folder: URL?

    init(folder: URL? = Engine.libraryFolder) { self.folder = folder }

    /// Of the settled photo: during a drag in the editor it stays, and the drag's steps count in ``steps``.
    func version(of photo: UInt64) -> Int { version + versions[photo, default: 0] }
    /// Changes during a drag in the editor. Only what shows the edited photo itself follows them: the grid, the filmstrip and
    /// the metadata would be drawn anew, and thumbnails made, for every step of a slider.
    private(set) var steps = 0
    /// Pictures can have changed without the engine: a drive came back.
    func redrawAll() { version += 1 }

    /// Why the library did not open.
    private(set) var openFailure: Error?
    /// Of the app, not of a window: any window may close first.
    @ObservationIgnored private var following: Task<Void, Never>?

    /// Open the library and follow its changes for as long as the app runs. Does nothing when that is already so.
    func start() {
        guard following == nil else { return }
        openFailure = nil
        following = Task {
            do {
                engine = try await Engine.open(folder)
                Task { await features.installDefringe() }
                await follow()
            } catch {
                openFailure = error
                following = nil
            }
        }
    }

    private func follow() async {
        guard let engine else { return }
        await report {
            try await multiply(engine)
            try await refreshLibrary(engine)
            // (selecting the photo that is active already is no change, so no event would bring this)
            try await refreshDevelop(engine)
            history = EditHistory(named: try await engine.history())
            LabelNames.set(try await engine.ask(.labelNames))
            let notices = try await engine.notices()
            if !notices.isEmpty { failure = notices.joined(separator: "\n\n") }
        }
        async let beat: Void = heartbeat(engine)
        for await event in engine.events {
            await report {
                switch event {
                case .changed(let changes): try await apply(changes, engine)
                case .activity: tasks = try await engine.tasks()
                }
            }
        }
        await beat
    }

    /// `-demo -photos 20000`: the demo library many times over, for measuring the grid.
    private func multiply(_ engine: Engine) async throws {
        let wanted = UserDefaults.standard.integer(forKey: "photos")
        guard folder == nil, wanted > 0 else { return }
        while true {
            let ids = try await engine.grid().map(\.id)
            guard let first = ids.first, ids.count < wanted else { return }
            try await engine.run(.virtualCopy(Array(ids.prefix(wanted - ids.count))))
            // (new copies are selected, all of them)
            try await engine.run(.select([first]))
        }
    }

    /// Put the library that does not open aside, under another name in Files, and start an empty one.
    func startNewLibrary() async {
        guard let path = folder?.path(percentEncoded: false) else { return }
        do {
            _ = try await Task.detached { try setLibraryAside(dir: path) }.value
            start()
        } catch {
            openFailure = error
        }
    }

    /// Run `work`; what it throws is shown to the person.
    func report(_ work: () async throws -> Void) async {
        do { try await work() } catch is CancellationError {} catch { failure = text(of: error) }
    }

    /// Run a command from a button or gesture; a failure is shown. Commands run in the order they are given.
    @discardableResult
    func run(_ call: Call) -> Task<Void, Never> {
        if ["library.filter", "library.clearFilter", "filter.applyPreset"].contains(call.id) { forgetFilterAside() }
        if call.id != "library.select", call.id != "library.selectNone" { sendChoice?() }
        let engine = engine, previous = last
        let task = Task {
            await previous?.value
            await report {
                guard let engine else { return }
                if ["edit.undo", "edit.redo"].contains(call.id) { try await step(call, engine) } else { try await engine.run(call) }
            }
        }
        last = task
        return task
    }
    /// Set while the grid shows a choice of photos the engine has not heard of yet; sends it, so that no command works on the
    /// choice before.
    @ObservationIgnored var sendChoice: (() -> Void)?
    /// (bookkeeping is not observed: a view that ran a command would be drawn again because of it)
    @ObservationIgnored private var last: Task<Void, Never>?

    /// Undo or redo. The files of emptied photos go with the step.
    private func step(_ call: Call, _ engine: Engine) async throws {
        let steps = try await engine.history(), back = call.id == "edit.undo"
        let isEmptying = (back ? steps.undo : steps.redo) == EmptiedFiles.step
        // (back before the engine looks for them)
        let left = back && isEmptying ? await emptiedFiles.putBack() : 0
        try await engine.run(call)
        let failed = !back && isEmptying ? await emptiedFiles.takeAgain() : left
        if failed > 0 { failure = back ? String(localized: "\(failed) files could not be brought back.") : String(localized: "\(failed) files could not be deleted. They are still in Files.") }
    }

    // MARK: Switches the engine keeps but does not report

    /// See all photos for a moment, or bring the filter back as it was.
    func toggleFilter() {
        Task {
            guard let answer = await ask(.toggleFilters, as: JSON.self) else { return }
            filterIsAside = answer["enabled"].bool == false
        }
    }

    /// A filter was set or cleared: the engine forgets the one put aside.
    func forgetFilterAside() { if filterIsAside { filterIsAside = false } }

    func setAutoSync(_ on: Bool) {
        guard on != isAutoSyncing else { return }
        isAutoSyncing = on
        run(.autoSync(on))
    }

    /// `nil`: the Quick Collection.
    func setTarget(_ album: UInt64?) {
        targetAlbum = album
        Task {
            await run(.setTarget(album)).value
            if let engine { await report { try await refreshAlbums(engine) } }
        }
    }

    private nonisolated struct Toggled: Decodable, Sendable { let name: String?; let added: Bool?; let toggled: Int }

    /// Into the target album, or out of it when all are in it. `ids` `nil`: the selection.
    func toggleTarget(_ ids: [UInt64]?) {
        Task {
            guard let done: Toggled = await ask(.toggleTarget(ids)), let name = done.name, let added = done.added else { return }
            // (apart from the name: what is counted is read as markdown)
            let photos = counted("^[\(done.toggled) photo](inflect: true)")
            notice = added ? String(localized: "Added to “\(name)”: \(photos)") : String(localized: "Removed from “\(name)”: \(photos)")
        }
    }

    /// Ask the engine; `nil` after a failure, which is shown.
    func ask<T: Decodable & Sendable>(_ call: Call, as type: T.Type = T.self) async -> T? {
        var answer: T?
        if let sendChoice {
            sendChoice()
            await last?.value
        }
        await report { answer = try await engine?.ask(call, as: type) }
        return answer
    }

    // MARK: Drags

    /// A slider or handle is being dragged: renders are drafts, and all changes make one undo step.
    private(set) var isDragging = false
    /// Between ``beginDrag()`` and ``endDrag()``; ``isDragging`` lasts until the engine has taken in the end.
    private var isHeld = false
    /// Not yet sent. A slider that moves faster than the engine answers skips values instead of queueing them.
    /// Each drag has its own, so a value never slips into the drag before it.
    private final class Values {
        var waiting: [String: Double] = [:]
        var sending: Task<Void, Never>?

        nonisolated deinit {}
    }
    @ObservationIgnored private var values = Values()

    /// What of the grid and the sidebar was not brought up to date during the drag.
    private struct Stale { var library = false; var photos: Set<UInt64> = []; var versions: Set<UInt64> = [] }
    @ObservationIgnored private var stale = Stale()

    @discardableResult
    func beginDrag() -> Task<Void, Never> {
        guard !isHeld else { return Task {} }
        (isHeld, isDragging) = (true, true)
        return run(.beginInteraction)
    }

    @discardableResult
    func endDrag() -> Task<Void, Never> {
        guard isHeld else { return Task {} }
        isHeld = false
        // (in line like any command, so a drag that follows at once begins after this one's end)
        let previous = last, values = values, engine = engine
        self.values = Values()
        let end = Task {
            await previous?.value
            await values.sending?.value
            await report { try await engine?.run(.endInteraction) }
        }
        last = end
        return Task {
            await end.value
            guard !isHeld else { return }
            for id in stale.versions { versions[id, default: 0] += 1 }
            stale.versions = []
            isDragging = false
            guard let engine else { return }
            let stale = stale
            self.stale = Stale()
            await report {
                if stale.library { try await refreshLibrary(engine) } else if !stale.photos.isEmpty { try await refreshEdited(Array(stale.photos), engine) }
            }
        }
    }

    /// Move a develop slider.
    func set(_ control: String, to value: Double) {
        let values = values
        values.waiting[control] = value
        guard values.sending == nil else { return }
        let begun = last
        values.sending = Task {
            // (not before the drag it belongs to has begun, or the first value is an undo step of its own)
            await begun?.value
            while let (id, value) = values.waiting.popFirst() {
                await report { try await engine?.setControl(id, to: value) }
            }
            values.sending = nil
        }
    }

    func reset(_ control: String) { Task { await report { try await engine?.resetControl(control) } } }

    // MARK: Following the engine

    /// Told of every change, for the sync.
    @ObservationIgnored var follower: ((Changes) -> Void)?
    /// A backup is about to be put back into it.
    @ObservationIgnored var restoring: (() async -> Void)?
    /// A backup was put back into it, or could not be.
    @ObservationIgnored var restored: (() -> Void)?
    /// Photos are about to be deleted (none: the selection). `nil`: they are not. Else it is done after it.
    @ObservationIgnored var asksWhere: (([UInt64]) async -> (() async -> Void)?)?

    private func apply(_ changes: Changes, _ engine: Engine) async throws {
        follower?(changes)
        if changes.allPhotos || changes.renders { version += 1 }
        if isDragging, editors > 0 {
            if !changes.photos.isEmpty { steps += 1 }
            stale.versions.formUnion(changes.photos)
        } else {
            for id in changes.photos { versions[id, default: 0] += 1 }
        }
        if isDragging {
            // (every step of a slider: only what can have changed)
            if changes.grid || changes.allPhotos || changes.history && !changes.develop && changes.photos.isEmpty { stale.library = true }
            stale.photos.formUnion(changes.photos)
            if changes.selection { state = try await engine.ask(.libraryState) }
        } else if changes.isEdit {
            try await refreshEdited(changes.photos, engine)
        } else if changes.grid || changes.allPhotos || !changes.photos.isEmpty {
            try await refreshLibrary(engine)
        } else if changes.selection || changes.history {
            // (every library change is an undo step, also one that shows only in the sidebar)
            state = try await engine.ask(.libraryState)
            if changes.history { try await refreshAlbums(engine) }
        }
        if changes.mask {
            let state: LibraryState = try await engine.ask(.libraryState)
            if state != self.state { self.state = state }
        }
        if changes.develop || changes.selection { try await refreshDevelop(engine) }
        if changes.history {
            LabelNames.set(try await engine.ask(.labelNames))
            history = EditHistory(named: try await engine.history())
        }
    }

    private nonisolated struct Target: Decodable, Sendable { let album: UInt64? }

    private func refreshAlbums(_ engine: Engine) async throws {
        albums = try await engine.ask(Call("albums.list"))
        // (without photos this only answers which album it is)
        quickTarget = try await engine.ask(.toggleTarget([]), as: Target.self).album
        if let targetAlbum, albums.find(targetAlbum) == nil { self.targetAlbum = nil }
    }

    private func refreshLibrary(_ engine: Engine) async throws {
        let photos = try await engine.grid()
        let groups: [PhotoGroup] = try await engine.ask(Call("library.groups"))
        let state: LibraryState = try await engine.ask(.libraryState)
        // (together, so the grid never sees headers that are not its photos')
        (self.photos, self.groups, self.state) = (photos, groups, state)
        try await refreshAlbums(engine)
        folders = try await engine.ask(Call("library.folders"))
    }

    /// Photos were edited, and the grid is the same: only their rows are read. In a library of thousands of photos all of them
    /// would cost more than the picture on screen, after every slider.
    private func refreshEdited(_ ids: [UInt64], _ engine: Engine) async throws {
        let state: LibraryState = try await engine.ask(.libraryState)
        if state != self.state { self.state = state }
        let rows = Dictionary(try await engine.gridPhotos(ids).map { ($0.id, $0) }) { $1 }
        for i in photos.indices {
            if let row = rows[photos[i].id], row != photos[i] { photos[i] = row }
        }
        // (an edit can put photos into a smart album or take them out; nobody waits for its number)
        guard albums.hasSmart else { return }
        counting?.cancel()
        counting = Task {
            try? await Task.sleep(for: .seconds(2))
            while isDragging, !Task.isCancelled { try? await Task.sleep(for: .seconds(1)) }
            if !Task.isCancelled { await report { try await refreshAlbums(engine) } }
        }
    }
    @ObservationIgnored private var counting: Task<Void, Never>?

    private func refreshDevelop(_ engine: Engine) async throws {
        let develop = try await engine.develop()
        let edits: Edits? = develop == nil ? nil : try await engine.ask(.develop)
        // (a slider leaves the edits as they are, and what shows only those is not drawn again)
        if edits != self.edits { self.edits = edits }
        if develop != self.develop { self.develop = develop }
    }

    private func heartbeat(_ engine: Engine) async {
        while !Task.isCancelled {
            var busy = false
            await report {
                // (while a photo is edited, looking for faces and focus in the others can take its time)
                let pace = isDragging ? .pause : editors > 0 && pace == .normal ? .light : pace
                busy = try await engine.tick(limitPace(pace))
                if busy || !tasks.isEmpty { tasks = try await engine.tasks() }
            }
            try? await Task.sleep(for: busy ? .milliseconds(250) : .seconds(1))
        }
    }

    nonisolated deinit {}
}

extension EditHistory {
    /// With the names of the steps in the person's language.
    nonisolated init(named history: EditHistory) { self.init(undo: history.undo.map(translated), redo: history.redo.map(translated)) }
}

extension Changes {
    /// The settings of photos and nothing else: not which photos are shown, nor their order.
    nonisolated var isEdit: Bool { develop && !photos.isEmpty && !grid && !allPhotos && !selection }
}

/// An error in words for the person.
nonisolated func text(of error: any Error) -> String {
    switch error as? CoreError {
    case .Library(let message), .LibraryInUse(let message), .Command(let message), .Render(let message), .NoPhoto(let message): readable(message)
    case nil: error.localizedDescription
    }
}

/// The engine's reason without the command it names first: `invalid parameters for `keyword.create`: invalid: …`.
nonisolated func readable(_ message: String) -> String {
    let reason = message.replacing(/^(invalid parameters for `[^`]*`: |command `[^`]*` is not available right now: )?(invalid: )?/, with: "", maxReplacements: 1)
    return reason.isEmpty ? message : translated(reason.prefix(1).uppercased() + reason.dropFirst())
}
