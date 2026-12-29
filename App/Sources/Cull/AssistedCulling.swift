import LightCraftBridge
import SwiftUI

/// The engine looks for blurred and look-alike photos and marks them.
struct AssistedCullingView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    let photos: [GridPhoto]
    @State private var picksBest = true
    @State private var stacks = false
    @State private var rejects = false
    @State private var threshold = 20.0
    @State private var work: Task<Void, Never>?
    @State private var done = 0
    @State private var found: Found?

    private struct Found { var picked = 0, rejected = 0, groups = 0, failed = 0, seen = 0 }
    private nonisolated struct Answer: Decodable, Sendable { var picked: Int; var rejected: Int; var groups: Int; var failed: [JSON]; var photos: [JSON] }

    var body: some View {
        NavigationStack {
            Form {
                if let found, work == nil {
                    Section {
                        LabeledContent("Photos looked at", value: found.seen, format: .number)
                        LabeledContent("Groups of similar shots", value: found.groups, format: .number)
                        LabeledContent("Picked", value: found.picked, format: .number)
                        LabeledContent("Rejected", value: found.rejected, format: .number)
                        if found.failed > 0 { LabeledContent("Could not be read", value: found.failed, format: .number) }
                    } footer: {
                        Text("Undo takes this back in steps of a few photos.").foregroundStyle(Design.quiet)
                    }
                } else if work != nil {
                    ProgressView(value: Double(done), total: Double(max(photos.count, 1))) { Text("Looking at \(done) of \(photos.count) photos").monospacedDigit() }
                } else {
                    Section {
                        Toggle("Pick the Best of Similar Shots", isOn: $picksBest)
                        Toggle("Stack Similar Shots", isOn: $stacks)
                        Toggle("Reject Blurred Photos", isOn: $rejects)
                        if rejects {
                            LabeledContent("Reject below") {
                                Slider(value: $threshold, in: 0...100, step: 1) { Text("Reject below") }
                                Text(threshold, format: .number).monospacedDigit().frame(width: 36, alignment: .trailing)
                            }
                        }
                    } footer: {
                        Text("Every photo gets a focus score from 0 to 100, which filters and smart albums can use. Flags can be undone.").foregroundStyle(Design.quiet)
                    }
                }
            }
            .navigationTitle("Find Blurred and Similar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(work == nil ? "Close" : "Stop") { if work == nil { dismiss() } else { work?.cancel() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Start", action: start).disabled(work != nil || found != nil || photos.isEmpty)
                }
            }
        }
        .presentationSizing(.form)
        .interactiveDismissDisabled(work != nil)
    }

    private func start() {
        let batches = CullPlan.batches(photos.map { ($0.id, $0.captured.flatMap { try? Date($0 + "Z", strategy: .iso8601).timeIntervalSince1970 }) })
        done = 0
        work = Task {
            var sum = Found()
            for batch in batches where !Task.isCancelled {
                guard
                    let answer: Answer = await library.ask(.analyze(batch, rejectBelow: rejects ? threshold : nil, pickBest: picksBest, stack: stacks))
                else { break }
                sum.picked += answer.picked
                sum.rejected += answer.rejected
                sum.groups += answer.groups
                sum.failed += answer.failed.count
                sum.seen += answer.photos.count
                done += batch.count
            }
            found = sum
            work = nil
        }
    }
}
