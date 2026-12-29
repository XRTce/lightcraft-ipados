import SwiftUI

/// Over the grid while ``FileWork`` goes on.
struct FileWorkBar: View {
    let work: FileWork

    var body: some View {
        if work.isRunning {
            HStack(spacing: 12) {
                ProgressView(value: Double(min(work.done, work.total)), total: Double(work.total)) {
                    Text(work.title).font(.subheadline)
                }
                Text("\(work.done) of \(work.total)").font(.subheadline).monospacedDigit().foregroundStyle(Design.quiet)
                Button("Stop", action: work.stop).frame(minHeight: Design.row)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
            .glassEffect(in: .rect(cornerRadius: 20))
            .padding(.horizontal, Design.margin)
            .padding(.top, 6)
            .frame(maxWidth: 560)
            .accessibilityIdentifier("file-work")
        }
    }
}
