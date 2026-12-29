import LightCraftBridge
import SwiftUI
import UIKit

extension LibraryModel {
    /// iPadOS may end the app at any moment once it is in the background, so everything is saved right then.
    func enterBackground() async {
        guard let engine else { return }
        pace = .pause
        ahead.stop()
        engine.pauseThumbnails(true)
        let time = UIApplication.shared.beginBackgroundTask(withName: "Save library")
        await report {
            try await engine.saveAll()
            // (what uses much memory is ended first)
            try await engine.freeStages()
        }
        if time != .invalid { UIApplication.shared.endBackgroundTask(time) }
    }

    func becomeActive() {
        engine?.pauseThumbnails(false)
        pace = .normal
    }
}

private struct LifecycleModifier: ViewModifier {
    let model: LibraryModel
    /// Read in the `App`, where it is the state of all windows together.
    let phase: ScenePhase

    func body(content: Content) -> some View {
        content
            .onChange(of: phase) { _, phase in
                switch phase {
                case .background: Task { await model.enterBackground() }
                case .active: model.becomeActive()
                default: break
                }
            }
            .onChange(of: model.failure) { Failure.show(model) }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                Task { await model.report { try await model.engine?.freeMemory() } }
            }
    }
}

/// The one way an error reaches the person. An alert of the window that is in use, over whatever it shows: SwiftUI's
/// alerts do not appear while the view that has them presents a sheet, and the error would be lost.
private enum Failure {
    static func show(_ model: LibraryModel) {
        guard model.failure != nil, let host = front(), !(host is UIAlertController) else { return }
        // (a sheet or menu on its way out takes the alert with it)
        guard !host.isBeingDismissed, !host.isBeingPresented else {
            Task {
                try? await Task.sleep(for: .milliseconds(200))
                show(model)
            }
            return
        }
        let shown = model.failure
        let alert = UIAlertController(title: String(localized: "Something went wrong"), message: shown, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default) { _ in
            // (what failed meanwhile is shown next)
            if model.failure == shown { model.failure = nil } else { Task { show(model) } }
        })
        host.present(alert, animated: true)
    }

    private static func front() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.sorted { $0.activationState.order < $1.activationState.order }
        let windows = scenes.compactMap(\.keyWindow) + scenes.flatMap(\.windows)
        var top = windows.first?.rootViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }
}

private extension UIScene.ActivationState {
    var order: Int { self == .foregroundActive ? 0 : self == .foregroundInactive ? 1 : 2 }
}

extension View {
    func followsLifecycle(of model: LibraryModel, phase: ScenePhase) -> some View {
        modifier(LifecycleModifier(model: model, phase: phase))
    }
}

/// Shown instead of the grid when the library does not open: an empty grid would look like lost photos.
struct LibraryUnavailableView: View {
    let error: any Error
    @Environment(LibraryModel.self) private var model
    @Environment(BackupModel.self) private var backup
    @State private var confirming = false
    @State private var picking = false

    private var inUse: Bool {
        if case .LibraryInUse = error as? CoreError { true } else { false }
    }

    var body: some View {
        ContentUnavailableView {
            Label("The Library Can't Be Opened", systemImage: "externaldrive.badge.exclamationmark")
        } description: {
            if inUse {
                Text(text(of: error))
            } else {
                Text("The file that lists your photos and edits can't be read. The photos themselves have not been changed.")
                Text(text(of: error)).font(.footnote).foregroundStyle(Design.quiet).padding(.top, 4).textSelection(.enabled)
            }
        } actions: {
            if backup.isRunning {
                if let task = backup.task { BackupProgress(task: task).frame(maxWidth: 420) } else { ProgressView() }
            } else {
                Button("Try Again") { model.start() }.buttonStyle(.borderedProminent).foregroundStyle(Design.onAccent).accessibilityIdentifier("library-retry")
                if !inUse {
                    Button("Restore from a Backup…") { picking = true }.accessibilityIdentifier("library-restore")
                    Button("Start a New Library…") { confirming = true }.accessibilityIdentifier("library-new")
                }
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { picked in
            guard case .success(let folder) = picked else { return }
            Task { await backup.look(in: folder) }
        }
        .asksBeforeRestoring(backup) { model.start() }
        .confirmationDialog("Start a New Library?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Start a New Library") { Task { await model.startNewLibrary() } }
        } message: {
            Text("The current library is kept under a new name in the Files app, in this app's folder.")
        }
    }
}
