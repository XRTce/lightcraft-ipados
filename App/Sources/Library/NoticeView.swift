import SwiftUI

/// Says for a moment what a key or a tap did, where the photo itself does not show it.
struct NoticeView: View {
    @Environment(LibraryModel.self) private var library

    var body: some View {
        ZStack {
            if let notice = library.notice {
                Text(notice)
                    .font(.subheadline)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassEffect(in: .capsule)
                    .padding(.vertical, 72)
                    .transition(.opacity)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("notice")
            }
        }
        .animation(.snappy, value: library.notice)
        .task(id: library.notice) {
            guard let notice = library.notice else { return }
            AccessibilityNotification.Announcement(notice).post()
            guard (try? await Task.sleep(for: .seconds(2.5))) != nil else { return }
            library.notice = nil
        }
    }
}
