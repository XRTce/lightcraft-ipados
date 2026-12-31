import LightCraftBridge
import SwiftUI

/// Photos other devices put into Immich, to get here.
struct InImmichView: View {
    @Environment(SyncModel.self) private var sync
    @Environment(Router.self) private var router
    @State private var assets: [String]?
    @State private var chosen: Set<String> = []
    @State private var problem: String?
    @State private var done = 0
    @State private var work: Task<Void, Never>?
    @State private var total = 0
    /// Also what other apps put there.
    @AppStorage("immichEverything") private var showsAll = false

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 4)], spacing: 4) {
                ForEach(assets ?? [], id: \.self) { asset in
                    let isChosen = chosen.contains(asset)
                    Button { if isChosen { chosen.remove(asset) } else { chosen.insert(asset) } } label: {
                        RemotePicture(asset: asset)
                            .overlay(alignment: .bottomTrailing) {
                                if isChosen { Image(systemName: "checkmark.circle.fill").font(.title2).symbolRenderingMode(.palette).foregroundStyle(Design.onAccent, .tint).padding(6) }
                            }
                            .overlay { if isChosen { Rectangle().strokeBorder(.tint, lineWidth: 3) } }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isChosen ? .isSelected : [])
                    .accessibilityIdentifier("remote-photo")
                }
            }
            .padding(4)
        }
        .overlay {
            if let problem, assets == nil {
                ContentUnavailableView { Label("Not Reached", systemImage: "wifi.exclamationmark") } description: { Text(problem) } actions: { Button("Try Again") { Task { await load() } } }
            } else if assets == nil {
                ProgressView()
            } else if assets?.isEmpty == true {
                ContentUnavailableView("Everything Is Here", systemImage: "checkmark.icloud", description: Text(showsAll ? "This library has all photos that are in Immich." : "Photos that your other devices put into Immich show up here. “Everything” also shows those of other apps, like Immich's own on a phone."))
            }
        }
        .safeAreaInset(edge: .bottom) {
            if work != nil { JobBar(text: String(localized: "Downloading \(min(done + 1, total)) of \(total)"), part: Double(done) / Double(max(total, 1)), isStopping: false) { work?.cancel() }.padding(.bottom, 8) }
        }
        .navigationTitle("In Immich")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Show", selection: $showsAll) { Text("From My Devices").tag(false); Text("Everything").tag(true) }
                    .pickerStyle(.segmented).fixedSize().accessibilityIdentifier("remote-scope")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(chosen.count == assets?.count ? "Select None" : "Select All") { chosen = chosen.count == assets?.count ? [] : Set(assets ?? []) }.disabled(assets?.isEmpty != false)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Download", systemImage: "arrow.down.circle") {
                    Button("With Originals", systemImage: "photo") { get(small: false) }.accessibilityIdentifier("remote-originals")
                    Button("Small, to Edit", systemImage: "photo.badge.arrow.down") { get(small: true) }.accessibilityIdentifier("remote-small")
                }
                .disabled(chosen.isEmpty || work != nil)
                .accessibilityIdentifier("remote-download")
            }
        }
        .alert("Not Downloaded", isPresented: Binding { problem != nil && assets != nil } set: { if !$0 { problem = nil } }) { Button("OK") {} } message: { Text(problem ?? "") }
        .task(id: showsAll) { assets = nil; await load() }
        .refreshable { await load() }
    }

    private func load() async {
        problem = nil
        do {
            // (the first round after the start connects)
            for _ in 0..<50 where sync.edits == nil && sync.problem == nil { try await Task.sleep(for: .milliseconds(100)) }
            if sync.edits == nil, let why = sync.problem { return problem = why }
            // (what was deleted or added there in the last moment too)
            try await sync.look()
            assets = try await sync.elsewhere(showsAll)
            chosen.formIntersection(assets ?? [])
        } catch is CancellationError {} catch { problem = text(of: error) }
    }

    private func get(small: Bool) {
        let all = (assets ?? []).filter(chosen.contains)
        (done, total) = (0, all.count)
        work = Task {
            defer { work = nil }
            var failed: [String] = []
            for asset in all {
                do {
                    try await sync.fetch(asset, small: small)
                    assets?.removeAll { $0 == asset }
                    chosen.remove(asset)
                    done += 1
                } catch is CancellationError { return } catch {
                    // (one that can't be read must not hold up the others)
                    if error is SyncModel.NoRoom || (error as? ImmichError)?.stopsAll == true { return problem = text(of: error) }
                    failed.append(text(of: error))
                    total -= 1
                }
            }
            if !failed.isEmpty { problem = (["\(failed.count) / \(all.count)"] + Array(Set(failed)).sorted().prefix(3)).joined(separator: "\n") }
        }
    }
}

/// Immich's own small picture of a photo.
struct RemotePicture: View {
    let asset: String
    var large = false
    @Environment(SyncModel.self) private var sync
    @State private var image: UIImage?
    @State private var name = ""

    var body: some View {
        Rectangle().fill(Design.raised)
            .aspectRatio(large ? nil : 1, contentMode: .fit)
            .overlay { if let image { Image(uiImage: image).resizable().aspectRatio(contentMode: large ? .fit : .fill) } }
            .clipped()
            .contentShape(.rect)
            .accessibilityLabel(name.isEmpty ? String(localized: "Photo") : name)
            .task(id: asset) {
                // (never the picture of the photo before)
                (image, name) = (nil, "")
                guard let immich = try? await sync.immich() else { return }
                if let data = try? await immich.preview(asset, large: large) { image = await UIImage(data: data)?.byPreparingForDisplay() }
                if !Task.isCancelled { name = (try? await immich.details(asset).name) ?? "" }
            }
    }
}

/// In the sidebar: which devices are connected, and what is open on them to go on with.
struct ContinueSection: View {
    @Environment(SyncModel.self) private var sync
    @Environment(Router.self) private var router

    var body: some View {
        let open = sync.openElsewhere, idle = sync.devicesNear.filter { device in !open.contains { $0.device.id == device.id } }
        if !open.isEmpty || !idle.isEmpty {
            Section {
                ForEach(open, id: \.device.id) { device, place in
                    Button { router.follows = device.id } label: { row(device, place.name.isEmpty ? String(localized: "A photo") : place.name) }
                        .accessibilityHint(sync.isConnected(device.id) ? "Shows the photo as it is edited there" : "Shows the photo that was open there")
                        .accessibilityIdentifier("continue")
                }
                ForEach(idle) { row($0, nil).accessibilityElement(children: .combine).accessibilityIdentifier("connected-device") }
            } header: {
                Text("Other Devices").foregroundStyle(Design.quiet)
            }
        }
    }

    private func row(_ device: SyncDevice, _ photo: String?) -> some View {
        Label {
            Text(device.name)
            if sync.isConnected(device.id) { Text("Connected").font(.caption).foregroundStyle(Design.quiet) }
            if let photo { Text(photo).font(.caption).foregroundStyle(Design.quiet) }
        } icon: {
            Image(systemName: device.symbol)
        }
    }
}

/// The photo another device has open, as it is edited there, in full on this screen. One button goes on with it here.
struct LivePreviewView: View {
    let device: String
    @Environment(SyncModel.self) private var sync
    @Environment(LibraryModel.self) private var library
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var scale
    @State private var picture: CGImage?
    @State private var photo: UInt64?
    @State private var isOpening = false
    @State private var problem: String?

    private var place: SyncPlace? { sync.openElsewhere.first { $0.device.id == device }?.place }
    private var name: String { sync.devices.first { $0.id == device }?.name ?? "" }
    private var isNear: Bool { sync.live.near.contains(device) }

    private struct Step: Equatable { let asset: String?; let develop: String?; let isMoving: Bool; let photo: UInt64?; let version: Int; let size: CGSize; let zoom: Double }

    var body: some View {
        GeometryReader { space in
            let part = place.flatMap { place in place.width.map { CGRect(x: place.x ?? 0, y: place.y ?? 0, width: max($0, 0.02), height: max(place.height ?? 1, 0.02)) } }
            // (as large as the part there, whatever the shape of this screen)
            let zoom = part.map { 1 / max($0.width, $0.height) } ?? 1
            ZStack {
                Color.black
                Group {
                    if let picture { Image(decorative: picture, scale: scale).resizable().scaledToFit() } else if let place { RemotePicture(asset: place.asset, large: true) }
                }
                .scaleEffect(zoom, anchor: part.map { UnitPoint(x: anchor($0.minX, $0.width), y: anchor($0.minY, $0.height)) } ?? .center)
                .animation(.snappy, value: place?.x)
            }
            .clipped()
            .task(id: Step(
                asset: place?.asset, develop: sync.live.shown[device]?.develop, isMoving: sync.live.shown[device]?.isMoving ?? false, photo: photo,
                version: photo.map(library.version) ?? 0, size: space.size, zoom: min(zoom, 3).rounded(.up))) { await render(space.size, zoom: min(zoom, 3).rounded(.up)) }
        }
        .ignoresSafeArea()
        .overlay(alignment: .top) {
            HStack(spacing: 12) {
                Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly).buttonStyle(.glass).accessibilityIdentifier("live-close")
                Spacer()
                Label { Text(isNear ? "Live from \(name)" : "Last on \(name)") } icon: { Image(systemName: isNear ? "dot.radiowaves.left.and.right" : "clock") }
                    .padding(.horizontal, 16).frame(minHeight: Design.row).glassEffect(in: .capsule).accessibilityIdentifier("live-state")
                Spacer()
                if isOpening { ProgressView().frame(width: Design.row, height: Design.row) } else {
                    Button("Continue Here", systemImage: "pencil.and.outline") { goOn() }.buttonStyle(.glassProminent).disabled(place == nil).accessibilityIdentifier("live-continue")
                }
            }
            .padding()
        }
        .background(.black)
        .environment(\.colorScheme, .dark)
        .persistentSystemOverlays(.hidden)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .alert("Not Opened", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) { Button("OK") {} } message: { Text(problem ?? "") }
        .task(id: place?.asset) {
            (picture, photo) = (nil, nil)
            guard let asset = place?.asset else { return }
            // (its original comes in the background; Immich's picture is there until then)
            do { photo = try await sync.fetch(asset, small: true) } catch is CancellationError {} catch { problem = text(of: error) }
        }
    }

    /// The point that stays in place when all of the picture grows until `start`…`start + length` fills the view.
    private func anchor(_ start: Double, _ length: Double) -> Double { length >= 0.999 ? 0.5 : (start / (1 - length)).clamped(to: 0...1) }

    private func render(_ size: CGSize, zoom: Double) async {
        guard let photo, let engine = library.engine, size.width > 0 else { return }
        let shown = sync.live.shown[device]
        let settings = shown?.develop.flatMap { try? JSONDecoder().decode(JSON.self, from: Data($0.utf8)) }?["settings"]
        let large = shown?.isMoving == true ? 1 : zoom
        let (width, height) = (Int(size.width * scale * large), Int(size.height * scale * large))
        let new: CGImage?
        if let settings, let json = try? JSONEncoder().encode(settings) {
            new = try? await engine.tryLook(.settings(json: String(decoding: json, as: UTF8.self)), on: photo, width: width, height: height, small: false)
        } else {
            new = try? await engine.view(ViewRequest(photo: photo, maxWidth: UInt32(width), maxHeight: UInt32(height), draft: false, cropped: true, before: false, overlay: .none, part: nil)).image
        }
        // (one that was overtaken still shows the way there, but not that of another photo)
        if let new, photo == self.photo { picture = new }
    }

    private func goOn() {
        guard let place else { return }
        isOpening = true
        Task {
            do { try await router.goOn(at: place, sync) } catch { problem = text(of: error) }
            isOpening = false
        }
    }
}

extension Router {
    /// Open here what is open on another device: photo, tool and the part that is seen.
    func goOn(at place: SyncPlace, _ sync: SyncModel) async throws {
        let id = try await sync.photo(at: place)
        wantedTool = place.tool.flatMap(EditTool.init)
        wantedPart = place.width.map { Part(x: place.x ?? 0, y: place.y ?? 0, width: $0, height: place.height ?? 1) }
        follows = nil
        edit(id)
    }
}

/// Tells the other devices what is open in this window: in the editor, or while going through photos.
struct LiveFollower: View {
    let photo: UInt64?
    var part: Part?
    var tool = EditTool.adjust
    @Environment(SyncModel.self) private var sync
    @Environment(LibraryModel.self) private var library
    @Environment(Router.self) private var router

    // (`asset`: a photo that was not in Immich yet is told once it is)
    private struct Step: Equatable { let photo: UInt64?; let asset: String?; let version: Int; let part: Part?; let tool: EditTool; let isDragging: Bool; let near: Int }

    var body: some View {
        if sync.isOn, router.isKey {
            Color.clear.task(id: Step(
                photo: photo, asset: photo.flatMap { sync.photos[$0]?.asset }, version: (photo.map(library.version) ?? 0) + library.steps, part: part, tool: tool, isDragging: library.isDragging,
                near: sync.live.near.count)
            ) { if let photo { sync.opened(photo, part: part, tool: tool) } }
        }
    }
}
