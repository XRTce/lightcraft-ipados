import SwiftUI
import UIKit

/// A sheet over the window for a set of photos.
enum OutputSheet: Identifiable, Hashable {
    case export([UInt64]), print([UInt64]), merge(MergeKind, [UInt64]), external(UInt64)
    var id: Self { self }
}

struct Slideshow: Identifiable, Hashable {
    let photos: [UInt64]
    var id: Self { self }
}

extension View {
    /// The window's export, print, merge and slideshow screens, and what of them runs.
    func outputsPhotos(_ router: Router) -> some View { modifier(OutputModifier(router: router)) }
}

private struct OutputModifier: ViewModifier {
    @Bindable var router: Router
    @Environment(ExportModel.self) private var exporter
    @Environment(MergeModel.self) private var merger
    @Environment(LibraryModel.self) private var library
    @Environment(SyncModel.self) private var sync
    @State private var linking: Outbox.Parcel?

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom) { running }
            .sheet(item: $router.output) { sheet in
                switch sheet {
                case .export(let photos): ExportSheet(photos: photos).presentationSizing(.page)
                case .print(let photos): PrintSheet(photos: photos).presentationSizing(.page)
                case .merge(let kind, let photos): MergeSheet(kind: kind, photos: photos).presentationSizing(.page)
                case .external(let photo): ExternalEditSheet(photo: photo).presentationSizing(.form)
                }
            }
            .fullScreenCover(item: $router.slideshow) { SlideshowView(photos: $0.photos) }
            // (views of their own: one view presents one sheet)
            .background { exports }
            .background { sent }
            .background { merges }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                guard BackgroundWork.running > 0 else { return }
                BackgroundWork.isWithoutGPU = true
                library.run(.gpu(false))
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                guard BackgroundWork.isWithoutGPU else { return }
                BackgroundWork.isWithoutGPU = false
                library.run(.gpu(true))
            }
    }

    private var exports: some View {
        @Bindable var exporter = exporter
        let isShown = Binding { exporter.report != nil } set: { if !$0 { exporter.report = nil } }
        return Color.clear
            .sheet(item: $exporter.shared) { shared in ShareSheet(files: shared.files).onDisappear { Staging.remove(shared.folder) } }
            .alert("Export", isPresented: isShown, presenting: exporter.report) { _ in
                Button("OK") {}
            } message: {
                Text($0.message)
            }
    }

    private var sent: some View {
        let isShown = Binding { sync.outbox.arrived != nil && router.isKey } set: { if !$0 { sync.outbox.arrived = nil } }
        return Color.clear
            .sheet(item: $linking) { LinkForm(parcel: $0) }
            .alert("Sent to Immich", isPresented: isShown, presenting: sync.outbox.arrived) { parcel in
                if parcel.target.albumID != nil { Button("Copy Link…") { linking = parcel } }
                Button("OK") {}
            } message: { parcel in
                Text(told(parcel))
            }
    }

    private func told(_ parcel: Outbox.Parcel) -> String {
        let album = parcel.target.album
        let photos = album.isEmpty ? counted("^[\(parcel.total) photo](inflect: true)") : counted("^[\(parcel.total) photo](inflect: true) in “\(album)”")
        return ([photos] + parcel.notes).joined(separator: "\n")
    }

    private var merges: some View {
        let isShown = Binding { merger.outcome != nil } set: { if !$0 { merger.outcome = nil } }
        return Color.clear
            .alert("Merge", isPresented: isShown, presenting: merger.outcome) { outcome in
                if let photo = outcome.photos.first { Button("Open") { router.edit(photo) } }
                Button("OK") {}
            } message: {
                Text($0.message)
            }
    }

    @ViewBuilder private var running: some View {
        VStack {
            if exporter.isRunning {
                JobBar(text: exporter.progressText, part: exporter.progress, isStopping: exporter.isStopping) { exporter.stop() }
                    .accessibilityIdentifier("export-progress")
            }
            if merger.isRunning {
                JobBar(text: merger.progressText, part: merger.progress, isStopping: merger.isStopping) { merger.stop() }
                    .accessibilityIdentifier("merge-progress")
            }
            if exporter.isCopying || exporter.note != nil {
                HStack(spacing: 8) {
                    if let note = exporter.note { Label(note, systemImage: "checkmark") } else { ProgressView(); Text("Copying Photo…") }
                }
                .padding(.horizontal, 20)
                .frame(minHeight: Design.row)
                .glassEffect(in: .capsule)
                .accessibilityIdentifier("export-note")
            }
        }
        .padding(.bottom, exporter.isRunning || merger.isRunning || exporter.isCopying || exporter.note != nil ? 8 : 0)
    }
}

/// A running job over the bottom of the window.
struct JobBar: View {
    let text: String
    /// 0 to 1.
    let part: Double
    let isStopping: Bool
    let stop: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            ProgressView(value: part.clamped(to: 0...1)) { Text(text).monospacedDigit() }
            Button("Stop", action: stop).disabled(isStopping).frame(minHeight: Design.row)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .frame(maxWidth: 480)
        .glassEffect(in: .rect(cornerRadius: 20))
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let files: [URL]
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: files, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, _ in
            // (after a cancelled app the person may choose another)
            if completed { dismiss() }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
