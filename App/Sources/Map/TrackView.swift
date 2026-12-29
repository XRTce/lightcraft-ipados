import LightCraftBridge
import SwiftUI
import UniformTypeIdentifiers

/// A GPS track from a phone, watch or logger: photos get their places from it by the time they were taken.
struct TrackView: View {
    let map: MapModel
    /// The photos in the grid.
    let photos: [UInt64]
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var replaces = false
    @State private var matches: Matches?
    @State private var outcome: String?

    private nonisolated struct Matches: Decodable, Sendable {
        nonisolated struct Skipped: Decodable, Sendable { let noTime: Int; let outside: Int; let hasGps: Int }
        let tagged: Int
        let skipped: Skipped
    }
    private struct Question: Equatable { let track: LoadedTrack?; let replaces: Bool; let photos: [UInt64] }

    var body: some View {
        NavigationStack {
            Form {
                if let track = map.track { loaded(track) } else {
                    Section {
                        Button("Choose GPX File…", systemImage: "point.topleft.down.to.point.bottomright.curvepath") { picking = true }.accessibilityIdentifier("track-choose")
                    } footer: {
                        Text("Record a track with your phone, watch or a logger while you photograph. LightCraft gives each photo the place where the track was when it was taken.").foregroundStyle(Design.quiet)
                    }
                }
            }
            .navigationTitle("GPS Track")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [UTType(filenameExtension: "gpx", conformingTo: .xml) ?? .xml, .xml]) { picked in
            guard case .success(let file) = picked else { return }
            Task { await map.loadTrack(file) }
        }
        .task(id: Question(track: map.track, replaces: replaces, photos: photos)) {
            matches = nil
            if map.track != nil, !photos.isEmpty { matches = await library.ask(.placeFromTrack(photos, replacing: replaces, trying: true), as: Matches.self) }
        }
        .alert("GPS Track", isPresented: Binding { outcome != nil } set: { if !$0 { outcome = nil } }) { Button("OK") { dismiss() } } message: { Text(outcome ?? "") }
    }

    @ViewBuilder private func loaded(_ track: LoadedTrack) -> some View {
        Section {
            LabeledContent("Track", value: track.name ?? String(localized: "Without a Name"))
            if let tracks = track.tracks, tracks.count > 1 {
                Picker("Use", selection: Binding { track.active } set: { index in Task { await map.readTrack(.useTrack(index)) } }) {
                    Text("All Tracks").tag(Int?.none)
                    ForEach(tracks, id: \.index) { Text($0.name ?? String(localized: "Track \($0.index + 1)")).tag(Optional($0.index)) }
                }
            }
            if let start = track.startLocal, let end = track.endLocal {
                LabeledContent("From", value: shown(start))
                LabeledContent("To", value: shown(end))
            }
            Picker("Camera Clock", selection: Binding { track.offset ?? "+00:00" } set: { offset in Task { await map.readTrack(.setTrackOffset(offset)) } }) {
                ForEach(offsets(track.offset), id: \.self) { Text(verbatim: $0 == "+00:00" ? "UTC" : "UTC\($0)").tag($0) }
            }
        } footer: {
            Text("Tracks have world time. Say which time zone the camera’s clock was set to, unless the photos know it.").foregroundStyle(Design.quiet)
        }
        Section {
            Toggle("Also Photos That Have a Place", isOn: $replaces)
            if let matches {
                LabeledContent("Photos on the Track", value: matches.tagged.formatted())
                if matches.skipped.outside > 0 { LabeledContent("Taken at Another Time", value: matches.skipped.outside.formatted()) }
                if matches.skipped.noTime > 0 { LabeledContent("Without a Time", value: matches.skipped.noTime.formatted()) }
                if matches.skipped.hasGps > 0 { LabeledContent("Have a Place Already", value: matches.skipped.hasGps.formatted()) }
            }
            Button("Set the Places of ^[\(matches?.tagged ?? 0) Photo](inflect: true)") { Task { await tag() } }
                .disabled((matches?.tagged ?? 0) == 0)
                .accessibilityIdentifier("track-tag")
        } header: {
            Text("^[\(photos.count) Photo](inflect: true) in the Grid")
        }
        Section {
            Button("Choose Another File…") { picking = true }
            Button("Remove Track from Map", role: .destructive) { Task { await map.readTrack(.clearTrack) } }
        }
    }

    private func tag() async {
        guard let done = await library.ask(.placeFromTrack(photos, replacing: replaces, trying: false), as: Matches.self) else { return }
        outcome = counted("Placed: ^[\(done.tagged) photo](inflect: true). You can undo it.")
    }

    /// `2026-05-01T10:00:00` as people read it.
    private func shown(_ iso: String) -> String {
        let format = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day().time(includingFractionalSeconds: false)
        guard let date = try? Date(String(iso.prefix(19)), strategy: format) else { return iso }
        var style = Date.FormatStyle(date: .abbreviated, time: .shortened)
        style.timeZone = .gmt
        return date.formatted(style)
    }

    private func offsets(_ now: String?) -> [String] {
        let all = [-12, -11, -10, -9.5, -9, -8, -7, -6, -5, -4, -3.5, -3, -2, -1, 0, 1, 2, 3, 3.5, 4, 4.5, 5, 5.5, 5.75, 6, 6.5, 7, 8, 9, 9.5, 10, 10.5, 11, 12, 13, 14].map { hours in
            String(format: "%@%02d:%02d", hours < 0 ? "-" : "+", Int(abs(hours)), Int(abs(hours) * 60) % 60)
        }
        return now.map { all.contains($0) ? all : [$0] + all } ?? all
    }
}
