import ImageIO
import SwiftUI

/// The person's other devices, to see what is edited there and to control it from here.
struct RemoteView: View {
    @Environment(SyncModel.self) private var sync
    @Environment(Router.self) private var router

    var body: some View {
        let near = sync.devicesNear
        // (what was open on devices that are not here now)
        let away = sync.openElsewhere.filter { !sync.isConnected($0.device.id) }
        List {
            if !near.isEmpty {
                Section {
                    ForEach(near) { device in
                        NavigationLink(value: device.id) { row(device, sync.live.shown[device.id]?.place.name ?? "", isNear: true) }.accessibilityIdentifier("remote-device")
                    }
                } header: {
                    Text("On This Wi-Fi").foregroundStyle(Design.quiet)
                } footer: {
                    Text("Shows the photo that is open there and lets you rate, step on and edit it from here.").foregroundStyle(Design.quiet)
                }
            }
            if !away.isEmpty {
                Section {
                    ForEach(away, id: \.device.id) { device, place in
                        Button { router.follows = device.id } label: { row(device, place.name, isNear: false) }.accessibilityIdentifier("continue")
                    }
                } header: {
                    Text("Last Open Elsewhere").foregroundStyle(Design.quiet)
                }
            }
        }
        .overlay { if near.isEmpty, away.isEmpty { nothing } }
        .navigationTitle("Remote")
        .navigationDestination(for: String.self) { RemoteControl(device: $0) }
    }

    private func row(_ device: SyncDevice, _ photo: String, isNear: Bool) -> some View {
        Label {
            Text(device.name).foregroundStyle(Color.primary)
            let detail = [isNear ? String(localized: "Connected") : nil, photo.isEmpty ? nil : photo].compactMap(\.self).joined(separator: " · ")
            if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(Design.quiet) }
        } icon: {
            Image(systemName: device.symbol)
        }
    }

    @ViewBuilder private var nothing: some View {
        if sync.isOn {
            ContentUnavailableView {
                Label("No Device Nearby", systemImage: "wifi.slash")
            } description: {
                Text(sync.settings.isLinked
                    ? "Open LightCraft on your iPad, or LightCraft with LightCraft Link on your Mac, on the same Wi-Fi and with the same Immich account."
                    : "Live Preview Nearby is turned off in the sync settings.")
            } actions: {
                NavigationLink("Open Sync Settings") { SyncView() }.buttonStyle(.glass)
            }
        } else {
            ContentUnavailableView {
                Label("Control Your iPad or Mac", systemImage: "av.remote")
            } description: {
                Text("See here what you edit there, rate it, step on, and move sliders. The devices find each other through your Immich server and then talk to each other directly.")
            } actions: {
                NavigationLink("Set Up Sync") { SyncView() }.buttonStyle(.glassProminent).foregroundStyle(Design.onAccent).accessibilityIdentifier("remote-set-up")
            }
        }
    }
}

/// One device in the hand: its photo, and what can be done to it from here.
private struct RemoteControl: View {
    let device: String
    @Environment(SyncModel.self) private var sync
    @Environment(LibraryModel.self) private var library
    @Environment(Router.self) private var router
    @Environment(\.displayScale) private var scale
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var picture: CGImage?
    /// It had time to answer and did not: an earlier version.
    @State private var isSilent = false
    @State private var isOpening = false
    /// What a finger here moves, ahead of the answer from there.
    @State private var moved: [String: Double] = [:]
    @State private var side = 0.0
    @State private var taps = 0

    private var remote: LinkRemote? { sync.live.remotes[device]?.state }
    private var name: String { sync.devices.first { $0.id == device }?.name ?? "" }
    private var isNear: Bool { sync.isConnected(device) }

    private struct Watch: Equatable { let isNear: Bool; let pixels: Int; let isActive: Bool }

    var body: some View {
        GeometryReader { window in
            let lies = window.size.width > window.size.height
            let layout = lies ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                stage
                if let remote, remote.name != nil, isNear {
                    controls(remote).frame(width: lies ? 340 : nil, height: lies ? nil : window.size.height * 0.52).background(Design.panel, ignoresSafeAreaEdges: .all)
                }
            }
        }
        .background(Design.surround)
        .environment(\.colorScheme, .dark)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarVisibility(.hidden, for: .tabBar)
        .navigationTitle(name)
        .navigationSubtitle(remote?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if isOpening { ProgressView() } else {
                    Button("Continue Here", systemImage: "pencil.and.outline") { goOn() }.disabled(sync.live.shown[device] == nil).accessibilityIdentifier("remote-continue")
                }
            }
        }
        .task(id: Watch(isNear: isNear, pixels: Int(side), isActive: phase == .active)) { await watch() }
        .task(id: sync.live.remotes[device]?.picture) {
            guard let data = sync.live.remotes[device]?.picture else { return picture = nil }
            let new = await Task.detached(priority: .userInitiated) { Self.decode(data) }.value
            // (one that was overtaken still shows the way there)
            if let new { picture = new }
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            sync.live.ask(LinkAsk(LinkAsk.watch, nil, 0), of: device)
        }
        .sensoryFeedback(.selection, trigger: taps)
    }

    private func watch() async {
        isSilent = false
        guard isNear, side > 0, phase == .active else { return }
        sync.live.ask(LinkAsk(LinkAsk.watch, nil, side), of: device)
        try? await Task.sleep(for: .seconds(6))
        if !Task.isCancelled { isSilent = remote == nil }
    }

    private nonisolated static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    // MARK: Photo

    private var stage: some View {
        ZStack {
            if let remote, isNear, remote.name != nil, let picture {
                Image(decorative: picture, scale: scale).resizable().scaledToFit()
                    .accessibilityElement().accessibilityLabel(remote.name ?? "").accessibilityAddTraits(.isImage).accessibilityIdentifier("remote-picture")
            } else {
                state
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(.rect)
        .onGeometryChange(for: Double.self) { max($0.size.width, $0.size.height) } action: { side = ($0 * scale).rounded(.up) }
        .gesture(DragGesture(minimumDistance: 30).onEnded { drag in
            guard remote?.isAllowed == true, abs(drag.translation.width) > 2 * abs(drag.translation.height) else { return }
            ask(LinkAsk(LinkAsk.step, nil, drag.translation.width < 0 ? 1 : -1))
        })
        .overlay(alignment: .topLeading) { if remote?.showsBefore == true { Text("Before").badge() } }
    }

    @ViewBuilder private var state: some View {
        if !isNear {
            ContentUnavailableView("Not Connected", systemImage: "wifi.slash", description: Text("\(name) is no longer on this Wi-Fi, or LightCraft is closed there."))
        } else if let remote, remote.name == nil {
            ContentUnavailableView {
                Label("No Photo Is Open", systemImage: "photo")
            } description: {
                Text("Open one on \(name), or from here.")
            } actions: {
                Button("Open a Photo") { ask(LinkAsk(LinkAsk.open)) }.buttonStyle(.glass).disabled(!remote.isAllowed).accessibilityIdentifier("remote-open")
            }
        } else if isSilent {
            ContentUnavailableView {
                Label("Can't Be Controlled", systemImage: "av.remote")
            } description: {
                Text("LightCraft on \(name) is an earlier version. Update it to control it from here. You can still watch what is edited there.")
            } actions: {
                Button("Watch") { router.follows = device }.buttonStyle(.glass).disabled(sync.live.shown[device] == nil)
            }
        } else {
            ProgressView()
        }
    }

    // MARK: Controls

    private func ask(_ ask: LinkAsk) {
        taps += 1
        sync.live.ask(ask, of: device)
    }

    @ViewBuilder private func controls(_ remote: LinkRemote) -> some View {
        if remote.isAllowed {
            VStack(spacing: 0) {
                HStack {
                    big("Previous Photo", "chevron.left", "remote-previous") { ask(LinkAsk(LinkAsk.step, nil, -1)) }
                    Spacer()
                    big("Undo", "arrow.uturn.backward", "remote-undo") { ask(LinkAsk(LinkAsk.undo)) }.disabled(!remote.canUndo)
                    big("Redo", "arrow.uturn.forward", "remote-redo") { ask(LinkAsk(LinkAsk.redo)) }.disabled(!remote.canRedo)
                    if !remote.sliders.isEmpty { big("Auto", "wand.and.sparkles", "remote-auto") { ask(LinkAsk(LinkAsk.auto)) } }
                    if let before = remote.showsBefore {
                        big("Before", "square.split.2x1", "remote-before") { ask(LinkAsk(LinkAsk.before, nil, before ? 0 : 1)) }
                            .foregroundStyle(before ? Color.accentColor : .white).accessibilityAddTraits(before ? .isSelected : [])
                    }
                    Spacer()
                    big("Next Photo", "chevron.right", "remote-next") { ask(LinkAsk(LinkAsk.step, nil, 1)) }
                }
                .padding(.horizontal, 8)
                marks(remote)
                Divider()
                ScrollView {
                    VStack(spacing: 4) { ForEach(remote.sliders) { slider($0) } }.padding(.horizontal, Design.margin).padding(.vertical, 8)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        } else {
            ContentUnavailableView("Only to Watch", systemImage: "eye", description: Text("Remote Control is turned off on \(name), in its sync settings."))
        }
    }

    private func big(_ title: LocalizedStringKey, _ symbol: String, _ id: String, _ action: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol, action: action)
            .labelStyle(.iconOnly).buttonStyle(RemoteButtonStyle())
            .accessibilityIdentifier(id)
    }

    private func marks(_ remote: LinkRemote) -> some View {
        HStack(spacing: 0) {
            flag(remote, "reject", "Reject", on: "flag.slash.fill", off: "flag.slash")
            flag(remote, "pick", "Pick", on: "flag.fill", off: "flag")
            Spacer(minLength: 0)
            ForEach(1...5, id: \.self) { star in
                // The star that is set already takes the rating away.
                Button { ask(LinkAsk(LinkAsk.rate, nil, Double(remote.rating == star ? 0 : star))) } label: {
                    Image(systemName: star <= remote.rating ? "star.fill" : "star").foregroundStyle(star <= remote.rating ? Color.white : Design.quiet)
                        .frame(width: 38, height: Design.row).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(star) stars").accessibilityAddTraits(star == remote.rating ? .isSelected : [])
                .accessibilityIdentifier("remote-star-\(star)")
            }
            Spacer(minLength: 0)
            Menu {
                ForEach(PhotoActions.labels + ["none"], id: \.self) { label in
                    Button(PhotoActions.title(ofLabel: label), systemImage: (remote.label ?? "none") == label ? "checkmark" : "circle.fill") { ask(LinkAsk(LinkAsk.label, label)) }
                        .tint(label == "none" ? nil : Color(uiColor: .label(label)))
                }
            } label: {
                Image(systemName: remote.label == nil ? "circle" : "circle.fill").foregroundStyle(remote.label.map { Color(uiColor: .label($0)) } ?? .white)
                    .frame(width: Design.row, height: Design.row).contentShape(.rect)
            }
            .accessibilityLabel("Color Label").accessibilityValue(PhotoActions.title(ofLabel: remote.label ?? "none")).accessibilityIdentifier("remote-label")
        }
        .padding(.horizontal, 8)
    }

    private func flag(_ remote: LinkRemote, _ id: String, _ title: LocalizedStringKey, on: String, off: String) -> some View {
        let isOn = remote.flag == id
        return Button { ask(LinkAsk(LinkAsk.flag, isOn ? "none" : id)) } label: {
            Image(systemName: isOn ? on : off).foregroundStyle(isOn && id == "reject" ? Color.red : .white).frame(width: Design.row, height: Design.row).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title).accessibilityAddTraits(isOn ? .isSelected : []).accessibilityIdentifier("remote-\(id)")
    }

    private func slider(_ slider: LinkRemote.Slider) -> some View {
        ValueSlider(
            title: translated(slider.label), value: moved[slider.id] ?? slider.value, range: slider.min...max(slider.max, slider.min + slider.step), neutral: slider.neutral, step: slider.step,
            decimals: slider.decimals,
            onChange: { value in
                moved[slider.id] = value
                sync.live.ask(LinkAsk(LinkAsk.set, slider.id, value), of: device)
            },
            onDrag: { begins in
                sync.live.ask(LinkAsk(begins ? LinkAsk.hold : LinkAsk.letGo), of: device)
                if !begins { forget(slider.id) }
            },
            onReset: {
                ask(LinkAsk(LinkAsk.reset, slider.id))
                forget(slider.id)
            })
            .disabled(slider.works == false)
    }

    /// From here on the value from there counts again, once it had time to come.
    private func forget(_ id: String) {
        let last = moved[id]
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            if moved[id] == last { moved[id] = nil }
        }
    }

    private func goOn() {
        guard let place = sync.live.shown[device]?.place else { return }
        isOpening = true
        Task {
            await library.report { try await router.goOn(at: place, sync) }
            isOpening = false
        }
    }
}

/// Large enough to hit without looking.
private struct RemoteButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.title3)
            .opacity(isEnabled ? configuration.isPressed ? 0.5 : 1 : 0.3)
            .frame(width: 52, height: 52)
            .contentShape(.rect)
    }
}
