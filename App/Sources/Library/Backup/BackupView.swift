import LightCraftBridge
import SwiftUI

/// Settings: a copy of the library outside the app, and the way back.
struct BackupView: View {
    @Environment(BackupModel.self) private var backup
    @State private var picking = false
    /// What the folder being picked is for.
    @State private var restoring = false

    var body: some View {
        Form {
            Section {
                if backup.isRunning, let task = backup.task { BackupProgress(task: task) } else { actions }
            } header: {
                Text("Backup")
            } footer: {
                Text("Your library is only on this device. Deleting the app deletes it with all photos in it. A backup on a drive or in Files keeps your photos, edits, albums and presets. The next one copies only what is new.").foregroundStyle(Design.quiet)
            }
            Section {
                Button("Restore from a Backup…") { pick(toRestore: true) }
                    .accessibilityIdentifier("backup-restore")
            } footer: {
                Text("The library you have now is kept in the Files app under another name.").foregroundStyle(Design.quiet)
            }
            Section {
                NavigationLink("Import a Lightroom Catalog") { CatalogImportView() }.accessibilityIdentifier("backup-catalog")
            } footer: {
                Text("Brings photos, albums, ratings, keywords and most edits over from Adobe Lightroom Classic.").foregroundStyle(Design.quiet)
            }
        }
        .disabled(backup.isRunning && backup.task == nil)
        .navigationTitle("Library Backup")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { picked in
            guard case .success(let folder) = picked else { return }
            Task { if restoring { await backup.look(in: folder) } else { await backup.backUp(to: folder) } }
        }
        .asksBeforeRestoring(backup)
        .onChange(of: backup.isRunning, initial: true) { _, running in UIApplication.shared.isIdleTimerDisabled = running }
    }

    @ViewBuilder private var actions: some View {
        if let destination = backup.destination {
            LabeledContent("Folder", value: destination.name)
            if let last = destination.lastBackup { LabeledContent("Last Backup") { Text(last, format: .relative(presentation: .named)) } }
            Button("Back Up Now") { Task { await backup.backUpAgain() } }
                .accessibilityIdentifier("backup-now")
        }
        Button(backup.destination == nil ? "Choose a Folder and Back Up…" : "Back Up to Another Folder…") { pick(toRestore: false) }
            .accessibilityIdentifier("backup-choose")
    }

    private func pick(toRestore: Bool) {
        restoring = toRestore
        picking = true
    }
}

extension View {
    /// Asks before a backup that was found takes the library's place, and says what a backup or restore did.
    func asksBeforeRestoring(_ backup: BackupModel, seen: @escaping () -> Void = {}) -> some View {
        confirmationDialog("Restore This Backup?", isPresented: Binding { backup.found != nil } set: { if !$0 { backup.found = nil } }, titleVisibility: .visible, presenting: backup.found) { found in
            Button("Replace Library", role: .destructive) { Task { await backup.restore(found) } }
        } message: { found in
            Text("^[\(Int(found.info.photos)) photo](inflect: true), \(Int64(clamping: found.info.bytes).formatted(.byteCount(style: .file))), backed up on \(Date(timeIntervalSince1970: Double(found.info.created)).formatted(date: .long, time: .shortened)). It takes the place of the library you have now.")
        }
        .alert("Library Backup", isPresented: Binding { backup.outcome != nil } set: { if !$0 { backup.outcome = nil } }) {
            Button("OK", action: seen)
        } message: {
            Text(backup.outcome ?? "")
        }
    }
}

struct BackupProgress: View {
    let task: LightCraftBridge.BackgroundTask
    @Environment(BackupModel.self) private var backup

    var body: some View {
        let title = task.kind == "restore" ? Text("Restoring…") : Text("Backing up…")
        HStack(spacing: 16) {
            if task.total > 0 {
                ProgressView(value: Double(min(task.done, task.total)), total: Double(task.total)) {
                    title
                } currentValueLabel: {
                    Text("\(bytes(task.done)) of \(bytes(task.total))").monospacedDigit()
                }
            } else {
                ProgressView { title }
            }
            Button("Stop", role: .cancel) { backup.stop() }
                .disabled(!task.cancellable || task.cancelling)
        }
        .frame(minHeight: Design.row)
    }

    private func bytes(_ n: UInt64) -> String { Int64(clamping: n).formatted(.byteCount(style: .file)) }
}
