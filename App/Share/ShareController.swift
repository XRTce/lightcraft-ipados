import SwiftUI
import UIKit

/// The window iPadOS shows when LightCraft is chosen in another app's share sheet.
@objc(ShareController)
final class ShareController: UIViewController {
    nonisolated deinit {}
    override func viewDidLoad() {
        super.viewDidLoad()
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let delivery = ShareDelivery(items.flatMap { $0.attachments ?? [] }, inbox: .shared)
        let page = UIHostingController(rootView: ShareView(delivery: delivery) { [weak self] arrived in
            if arrived {
                self?.extensionContext?.completeRequest(returningItems: nil)
            } else {
                self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
            }
        })
        addChild(page)
        page.view.frame = view.bounds
        page.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(page.view)
        page.didMove(toParent: self)
    }
}

private struct ShareView: View {
    let delivery: ShareDelivery
    /// Closes the window. `true`: photos are waiting in LightCraft.
    let close: (Bool) -> Void

    var body: some View {
        NavigationStack {
            Group {
                switch delivery.state {
                case .copying(let done):
                    VStack(spacing: 16) {
                        ProgressView(value: Double(done), total: Double(max(1, delivery.total))).frame(maxWidth: 320)
                        Text("\(done) of \(delivery.total)").monospacedDigit()
                        Text("Keep this open until all have arrived.").font(.subheadline).foregroundStyle(.primary.opacity(0.7))
                    }
                case .waiting(let count):
                    ContentUnavailableView {
                        Label("^[\(count) File](inflect: true) Ready", systemImage: "checkmark.circle")
                    } description: {
                        Text("Open LightCraft to choose what to import.")
                        if !delivery.problems.isEmpty { Text(verbatim: delivery.problems.prefix(5).joined(separator: "\n")) }
                    }
                case .failed(let why):
                    ContentUnavailableView { Label("Nothing Arrived", systemImage: "exclamationmark.triangle") } description: { Text(verbatim: why) }
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(Text(verbatim: "LightCraft"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if case .waiting = delivery.state {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { close(true) } }
                } else {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            delivery.cancel()
                            close(false)
                        }
                    }
                }
            }
        }
        .task { await delivery.start() }
    }
}
