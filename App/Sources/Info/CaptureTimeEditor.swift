import LightCraftBridge
import SwiftUI

/// Corrects a camera clock that was wrong: the time of the first photo, or a shift for all.
struct CaptureTimeEditor: View {
    let info: PhotoInfo
    let ids: [UInt64]
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var shifting = false
    @State private var time: Date
    @State private var backward = false
    @State private var days = 0
    @State private var hours = 0
    @State private var minutes = 0

    init(info: PhotoInfo, ids: [UInt64]) {
        self.info = info
        self.ids = ids
        _time = State(initialValue: CaptureTime.date(info.captured.value) ?? CaptureTime.date("2026-01-01T12:00:00") ?? .now)
    }

    private var shift: Int { (backward ? -1 : 1) * ((days * 24 + hours) * 60 + minutes) * 60 }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Change", selection: $shifting) {
                    Text("Set Time").tag(false)
                    Text("Shift Time").tag(true)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("time-mode")
                if shifting {
                    Section {
                        Picker("Direction", selection: $backward) {
                            Text("Later").tag(false)
                            Text("Earlier").tag(true)
                        }
                        Stepper("^[\(days) day](inflect: true)", value: $days, in: 0...3650)
                        Stepper("^[\(hours) hour](inflect: true)", value: $hours, in: 0...23)
                        Stepper("^[\(minutes) minute](inflect: true)", value: $minutes, in: 0...59)
                    } footer: {
                        Text("For a camera that was set to another time zone, shift by the hours between them.").foregroundStyle(Design.quiet)
                    }
                } else {
                    Section {
                        DatePicker("Taken", selection: $time).environment(\.timeZone, .gmt)
                    } footer: {
                        if ids.count > 1 { Text("The first photo gets this time. The others move by the same amount, so they stay in order.").foregroundStyle(Design.quiet) }
                    }
                }
            }
            .navigationTitle("Capture Time")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Change") {
                        apply()
                        dismiss()
                    }
                    .disabled(shifting && shift == 0)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private nonisolated struct Result: Decodable, Sendable { let unreadable: JSON? }

    private func apply() {
        let call = shifting ? Call.shiftCaptureTime(seconds: shift, of: ids) : .setCaptureTime(CaptureTime.text(time), of: ids)
        Task {
            guard let left = await library.ask(call, as: Result.self)?.unreadable else { return }
            let count = left.array.isEmpty ? Int(left.double ?? 0) : left.array.count
            if count > 0 { library.failure = counted("Without a capture time that could be shifted, so unchanged: ^[\(count) photo](inflect: true).") }
        }
    }
}
