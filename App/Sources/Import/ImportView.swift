import LightCraftBridge
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

extension View {
    /// The import button, its sheet, a running import's progress, what is plugged in, and photos dropped or opened from other apps.
    func importsPhotos() -> some View { modifier(ImportModifier()) }
}

private struct ImportModifier: ViewModifier {
    @Environment(ImportModel.self) private var importer
    @Environment(LibraryModel.self) private var library
    @Environment(Router.self) private var router
    @State private var picking = false
    @State private var pickingPhotos = false
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var next: ImportSource?
    @Environment(\.scenePhase) private var phase
    @State private var isDropTarget = false

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Import", systemImage: "square.and.arrow.down") { importer.showsSources = true }
                        .disabled(importer.isBusy || library.engine == nil)
                        .accessibilityIdentifier("import")
                        .popover(isPresented: Bindable(importer).showsSources) {
                            ImportSourcesView { next = $0 }
                                // (another sheet can open only when this one is gone)
                                .onDisappear(perform: go)
                        }
                }
            }
            .onChange(of: router.request, initial: true) {
                if router.take(.importPhotos) { importer.showsSources = true }
                if router.take(.importFromPhotos) { pickingPhotos = true }
                if router.take(.importFromFiles) { picking = true }
            }
            .onChange(of: phase, initial: true) { if phase == .active { importer.cameras.look() } }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder, .image, .rawImage, .movie], allowsMultipleSelection: true) { picked in
                switch picked {
                case .success(let urls): Task { await importer.open(urls) }
                case .failure(let error): library.failure = text(of: error)
                }
            }
            .photosPicker(
                isPresented: $pickingPhotos, selection: $pickedPhotos, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current,
                photoLibrary: .shared()
            )
            .onChange(of: pickedPhotos) { _, items in
                guard !items.isEmpty else { return }
                pickedPhotos = []
                importer.gather(from: "Photos", total: items.count) { try await PhotosOriginals.copy(items, into: $0, copied: $1) }
            }
            .onDrop(of: DroppedFiles.types, isTargeted: $isDropTarget) { providers in
                importer.gather(from: "Drop", total: providers.count) { try await DroppedFiles.copy(providers, into: $0, copied: $1) }
                return true
            }
            .overlay {
                if isDropTarget {
                    RoundedRectangle(cornerRadius: 12).strokeBorder(.tint, lineWidth: 4).padding(4).allowsHitTesting(false)
                }
            }
            .onOpenURL { url in if url.isFileURL { importer.received(url) } }
            // (what was shared waits while another import is going on)
            .task(id: phase == .active && library.engine != nil && !importer.isBusy) {
                guard phase == .active, library.engine != nil, let inbox = ShareInbox.shared else { return }
                inbox.removeAbandoned()
                for await _ in inbox.changes() { importer.takeShared(from: inbox) }
            }
            #if DEBUG
            .modifier(TestSources())
            #endif
            .sheet(isPresented: Binding { importer.isChoosing } set: { if !$0 { importer.close() } }) {
                ImportReviewView().presentationSizing(.page).interactiveDismissDisabled()
            }
            .safeAreaInset(edge: .bottom) {
                VStack {
                    if let following = importer.following {
                        FollowingBar(following: following).padding()
                    } else if importer.importing {
                        ImportProgress().padding()
                    } else if let camera = importer.cameras.news, !importer.isBusy, library.engine != nil {
                        CameraNotice(camera: camera).padding().transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.default, value: importer.cameras.news.map { ObjectIdentifier($0) })
            }
            .alert("Import", isPresented: Binding { importer.result != nil } set: { if !$0 { importer.result = nil } }, presenting: importer.result) { _ in
                if !importer.brackets.isEmpty {
                    Button(importer.brackets.count == 1 ? "Merge HDR Bracket…" : "Merge \(importer.brackets.count) HDR Brackets…") { router.output = .merge(.hdr, importer.brackets.flatMap(\.self)) }
                }
                Button("OK") {}
            } message: { result in
                Text(result)
            }
    }

    private func go() {
        defer { next = nil }
        switch next {
        case .camera(let camera): importer.open(camera)
        case .recent(let folder): Task { await importer.open(folder) }
        case .files: picking = true
        case .photos: pickingPhotos = true
        case nil: break
        }
    }
}

/// A card or camera was plugged in.
private struct CameraNotice: View {
    let camera: any Camera
    @Environment(ImportModel.self) private var importer

    var body: some View {
        HStack(spacing: 12) {
            Label("“\(camera.name)” is connected", systemImage: camera.symbol).lineLimit(2)
            Spacer(minLength: 0)
            Button("Import…") { importer.open(camera) }
                .buttonStyle(.borderedProminent).foregroundStyle(Design.onAccent).frame(minHeight: Design.row).accessibilityIdentifier("camera-import")
            Button("Not Now", systemImage: "xmark") { importer.cameras.answered() }
                .labelStyle(.iconOnly).buttonStyle(.plain).frame(width: Design.row, height: Design.row).contentShape(.rect)
        }
        .padding(.leading)
        .padding(.vertical, 8)
        .frame(maxWidth: 480)
        .glassEffect(in: .rect(cornerRadius: 20))
        .accessibilityElement(children: .contain)
        .onAppear { AccessibilityNotification.Announcement(String(localized: "“\(camera.name)” is connected")).post() }
    }
}

/// New shots of a camera join the library.
private struct FollowingBar: View {
    let following: ImportModel.Following
    @Environment(ImportModel.self) private var importer

    var body: some View {
        HStack(spacing: 16) {
            Label {
                VStack(alignment: .leading) {
                    Text("New shots from “\(following.camera.name)” are added")
                    let count = following.summary.imported.count
                    Text(count == 1 ? "1 so far" : "\(count) so far").font(.caption).foregroundStyle(Design.quiet).monospacedDigit()
                }
            } icon: {
                if following.isWorking { ProgressView() } else { Image(systemName: following.camera.symbol) }
            }
            Spacer(minLength: 0)
            Button("Stop") { importer.stopFollowing() }.frame(minHeight: Design.row)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .frame(maxWidth: 480)
        .glassEffect(in: .rect(cornerRadius: 20))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("following")
    }
}

private struct ImportProgress: View {
    @Environment(ImportModel.self) private var importer

    var body: some View {
        let task = importer.importTask
        let total = Int(task?.total ?? 0), done = min(Int(task?.done ?? 0), total)
        JobBar(
            text: total > 0 ? String(localized: "Importing \(done) of \(total)") : String(localized: "Importing…"),
            part: total > 0 ? Double(done) / Double(total) : 0, isStopping: task?.cancellable != true || task?.cancelling == true
        ) { importer.cancel(task) }
            .accessibilityIdentifier("import-progress")
    }
}

private struct ImportReviewView: View {
    @Environment(ImportModel.self) private var importer
    @State private var showsKnown = false
    @State private var showsOptions = false
    @State private var confirming = false
    @State private var following = false

    private var shown: [Shot] { showsKnown ? importer.shots : importer.shots.filter { $0.isNew || $0.problem != nil } }

    private struct Day: Identifiable { let id: String; let shots: [Shot] }

    private var days: [Day] {
        Dictionary(grouping: shown, by: \.day).sorted { $0.key > $1.key }.map { Day(id: $0.key, shots: $0.value) }
    }

    var body: some View {
        @Bindable var importer = importer
        NavigationStack {
            Group {
                if let why = importer.cameraProblem {
                    ContentUnavailableView {
                        Label("Can't Read It", systemImage: "cable.connector.slash")
                    } description: {
                        Text(why)
                    } actions: {
                        if let camera = importer.camera, importer.cameras.has(camera) { Button("Try Again") { importer.connect() } }
                    }
                } else if importer.gathered != nil || importer.reading && importer.shots.isEmpty {
                    reading
                } else if shown.isEmpty {
                    ContentUnavailableView(
                        importer.shots.isEmpty ? "No Photos Here" : "Nothing New", systemImage: "photo.on.rectangle",
                        description: Text(importer.shots.isEmpty ? "Choose another folder." : "Your library seems to have all of these already, going by name, size and date. Turn on Show Imported to choose some anyway: the import compares their contents."))
                } else {
                    grid
                }
            }
            .navigationTitle(importer.camera?.name ?? String(localized: "Import Photos"))
            .navigationBarTitleDisplayMode(.inline)
            .alert("Import", isPresented: Binding { importer.problem != nil } set: { if !$0 { importer.problem = nil } }) {
                Button("OK") {}
            } message: {
                Text(importer.problem ?? "")
            }
            .confirmationDialog("Remove Photos from the Source?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Import and Remove", role: .destructive) { Task { await importer.startImport() } }
            } message: {
                Text("Each photo is removed from where it is now as soon as its copy has been checked. This can't be undone.")
            }
            .confirmationDialog("Add New Shots Automatically?", isPresented: $following, titleVisibility: .visible) {
                Button("Start") { importer.startFollowing() }
            } message: {
                Text("While the camera stays connected and LightCraft is open, every photo you take is added to your library with these import options. Photos taken before are not imported.")
            }
            .sheet(isPresented: $showsOptions) { ImportOptionsView() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { importer.close() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import \(importer.chosen.count)") {
                        if importer.choices.removesOriginals, importer.canRemoveOriginals { confirming = true } else { Task { await importer.startImport() } }
                    }
                        .disabled(importer.chosen.isEmpty || importer.importing)
                        .accessibilityIdentifier("import-start")
                }
                if !importer.shots.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Options", systemImage: "slider.horizontal.3") { showsOptions = true }.accessibilityIdentifier("import-options")
                    }
                    if importer.camera?.isCard == false {
                        ToolbarItem(placement: .primaryAction) {
                            Button("Add New Shots Automatically", systemImage: "camera.badge.clock") { following = true }
                                .disabled(importer.reading).accessibilityIdentifier("import-follow")
                        }
                    }
                    ToolbarItemGroup(placement: .bottomBar) {
                        Toggle("Show Imported", isOn: $showsKnown)
                        Spacer()
                        TextField("New Album (optional)", text: $importer.albumName).frame(width: 220).padding(.horizontal, 12).textFieldStyle(.plain)
                        Spacer()
                        Button(allChosen ? "Choose None" : "Choose All") { importer.choose(shown, !allChosen, all: true) }.accessibilityIdentifier("import-choose-all")
                    }
                }
            }
        }
    }

    private var allChosen: Bool { shown.allSatisfy { !$0.isNew || importer.chosen.contains($0.id) } }

    @ViewBuilder private var reading: some View {
        if let gathered = importer.gathered {
            ProgressView(value: Double(gathered.done), total: Double(max(gathered.total, 1))) {
                Text("Getting \(min(gathered.done + 1, gathered.total)) of \(gathered.total)").monospacedDigit()
            }
            .frame(maxWidth: 320)
        } else {
            ProgressView("Looking for photos…")
        }
    }

    private var grid: some View {
        ScrollView {
            if importer.reading {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("\(importer.shots.count) found so far…").monospacedDigit().foregroundStyle(.secondary)
                }
                .padding(8)
                .accessibilityElement(children: .combine)
            }
            if importer.incomplete {
                Label("Some folders could not be read. There may be more photos.", systemImage: "exclamationmark.triangle").padding()
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8)], spacing: 8, pinnedViews: .sectionHeaders) {
                ForEach(days) { day in
                    Section {
                        ForEach(day.shots) { ShotCell(shot: $0) }
                    } header: {
                        header(day.id, day.shots)
                    }
                }
            }
            .padding(.horizontal)
        }
    }

    private func header(_ day: String, _ shots: [Shot]) -> some View {
        let new = shots.filter(\.isNew)
        let all = new.allSatisfy { importer.chosen.contains($0.id) }
        return HStack {
            Text(title(day)).font(.headline)
            Spacer()
            if !new.isEmpty {
                Button(all ? "Choose None" : "Choose Day") { importer.choose(new, !all) }
                    // (each day has one, and there is one for all)
                    .accessibilityLabel(all ? Text("Choose None, \(title(day))") : Text("Choose Day, \(title(day))"))
            }
        }
        .padding(8)
        .background(.bar)
    }

    private func title(_ day: String) -> String {
        DayTitle.text(day) ?? String(localized: "Unknown Date")
    }
}

private struct ShotCell: View {
    let shot: Shot
    @Environment(ImportModel.self) private var importer
    @State private var image: CGImage?
    /// It was asked for and there is none.
    @State private var hasNone = false

    private var chosen: Bool { importer.chosen.contains(shot.id) }

    var body: some View {
        Button {
            if chosen { importer.chosen.remove(shot.id) } else { importer.chosen.insert(shot.id) }
        } label: {
            Color(.secondarySystemBackground)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    Group { if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() } else { placeholder } }
                        .opacity(isDimmed ? 0.4 : 1)
                }
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                        .font(.title2).symbolRenderingMode(.palette).foregroundStyle(.white, chosen ? Color.accentColor : .white)
                        // (white on a white sky, or on the cell's own border)
                        .background(.black.opacity(chosen ? 0 : 0.45), in: .circle).padding(6).opacity(shot.problem == nil ? 1 : 0)
                }
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 4) {
                        if shot.isRawAndJPEG { badge(Text("RAW+JPEG")) }
                        if !shot.isNew, shot.problem == nil { badge(Text("Imported")) }
                    }
                    .padding(4)
                }
                .overlay(alignment: .bottomLeading) {
                    if shot.isVideo { Image(systemName: "video.fill").font(.caption).padding(6).background(.thinMaterial, in: .capsule).padding(4) }
                }
                .clipShape(.rect(cornerRadius: 6))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect()
        .disabled(shot.problem != nil)
        .accessibilityLabel(shot.isVideo ? Text("Video \(shot.name)") : Text(shot.name))
        .accessibilityValue(shot.problem ?? (shot.isNew ? "" : String(localized: "Already in the library")))
        .accessibilityAddTraits(chosen ? .isSelected : [])
        // (a raw may join the JPEG that was listed before it)
        .task(id: shot.id) {
            guard shot.problem == nil else { return }
            image = await importer.thumbnail(of: shot)
            if !Task.isCancelled { hasNone = image == nil }
        }
    }

    private var isDimmed: Bool { !shot.isNew && !chosen && shot.problem == nil }

    private func badge(_ text: Text) -> some View {
        text.font(.caption2.bold()).lineLimit(1).padding(.horizontal, 6).padding(.vertical, 4).background(.thinMaterial, in: .capsule)
    }

    /// What is known before the picture is here.
    private var placeholder: some View {
        VStack(spacing: 4) {
            if shot.problem != nil {
                Image(systemName: "exclamationmark.triangle")
            } else if hasNone {
                Image(systemName: "photo").accessibilityHidden(true)
            }
            Text(shot.name).lineLimit(1).truncationMode(.middle)
            Text(Int64(clamping: shot.bytes), format: .byteCount(style: .file)).monospacedDigit()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(8)
    }
}
