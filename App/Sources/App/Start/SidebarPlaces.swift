import LightCraftBridge
import SwiftUI

/// What a row of the sidebar leads to. Choosing one is also what opens the photos in a narrow window.
nonisolated enum SidebarChoice: Hashable, Sendable { case source(PhotoSource), place(Router.Place) }

/// The parts of the app that are no list of photos, at the top of the sidebar.
struct SidebarPlaces: View {
    @Environment(SyncModel.self) private var sync

    var body: some View {
        // (an iPhone has a page for them)
        if !Device.isPhone { ContinueSection() }
        Section {
            place(.people, "People", "person.2")
            place(.map, "Map", "map")
            place(.brackets, "HDR Brackets", "square.stack.3d.down.right")
            if sync.isOn { place(.immich, "In Immich", "icloud.and.arrow.down") }
        }
    }

    private func place(_ place: Router.Place, _ title: LocalizedStringKey, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).tag(SidebarChoice.place(place)).accessibilityAddTraits(.isButton).accessibilityIdentifier("place-\(place.rawValue)")
    }
}

/// Shows that something runs in the background, what, and stops it.
struct ActivityButton: View {
    let library: LibraryModel
    @Environment(SyncModel.self) private var sync
    @State private var isOpen = false

    var body: some View {
        let count = library.tasks.count + sync.running
        if count > 0 {
            Button { isOpen = true } label: {
                Label { Text("\(count) running") } icon: { Image(systemName: "progress.indicator").symbolEffect(.variableColor.iterative, isActive: true) }
                    .labelStyle(.titleAndIcon)
            }
            .popover(isPresented: $isOpen) { ActivityList().environment(library).frame(minWidth: 340, idealWidth: 380).presentationCompactAdaptation(.popover) }
            .accessibilityIdentifier("activity")
        }
    }
}

struct ActivityList: View {
    @Environment(LibraryModel.self) private var library
    @Environment(SyncModel.self) private var sync

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if library.tasks.isEmpty, sync.running == 0 { Text("Nothing is running.").foregroundStyle(Design.quiet) }
            ForEach(library.tasks, id: \.id) { task in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(translated(task.label)).font(.headline)
                        if task.waiting {
                            Text("Waiting").font(.footnote).foregroundStyle(Design.quiet)
                        } else if task.total > 0 {
                            ProgressView(value: Double(min(task.done, task.total)), total: Double(task.total))
                        } else {
                            ProgressView().progressViewStyle(.linear)
                        }
                        if !task.detail.isEmpty { Text(verbatim: task.detail).font(.footnote).foregroundStyle(Design.quiet).lineLimit(1) }
                    }
                    if task.cancellable {
                        Button("Stop", systemImage: "xmark.circle.fill") { library.run(.stopTask(task.id)) }
                            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Design.quiet)
                            .frame(width: Design.row, height: Design.row).contentShape(.rect)
                            .disabled(task.cancelling)
                    }
                }
            }
            if sync.outbox.waiting > 0 {
                transfer(counted("Sending ^[\(sync.outbox.waiting) export](inflect: true) to Immich"), sync.outbox.progress, sync.outbox.pause)
            }
            if sync.isMoving, sync.count(.sending) > 0 {
                transfer(counted("Sending originals: ^[\(sync.count(.waiting) + sync.count(.sending)) photo](inflect: true) left"), nil, sync.problem)
            }
            if library.tasks.count(where: \.cancellable) > 1 { Button("Stop All", role: .destructive) { library.run(.stopAllTasks) }.frame(minHeight: Design.row) }
        }
        .padding()
    }

    private func transfer(_ title: String, _ part: Double?, _ note: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline).monospacedDigit()
            if let part { ProgressView(value: part) } else { ProgressView().progressViewStyle(.linear) }
            if let note { Text(note).font(.footnote).foregroundStyle(Design.quiet) }
        }
    }
}
