import AVKit
import LightCraftBridge
import SwiftUI

/// A video in the place of the photo: playing it, and taking a clip or a frame from it as new files.
struct VideoStage: View {
    let photo: GridPhoto
    @Environment(LibraryModel.self) private var library
    @State private var file: URL?
    @State private var player = AVPlayer()
    @State private var trim: VideoTrim?
    @State private var frames: [CGImage] = []
    @State private var problem: String?
    @State private var saving = false
    @State private var saved: String?
    @State private var clip: URL?
    @State private var movingClip = false

    private var name: String { (photo.name as NSString).deletingPathExtension }

    var body: some View {
        VStack(spacing: 0) {
            if let problem {
                ContentUnavailableView("This Video Can't Be Played", systemImage: "video.slash", description: Text(problem))
            } else {
                VideoPlayer(player: player).accessibilityIdentifier("video-player")
                if let trim { controls(trim) }
            }
        }
        .task(id: photo.id) { await load() }
        .onDisappear { player.pause() }
        .fileMover(isPresented: $movingClip, file: clip) { if case .failure(let error) = $0 { library.failure = error.localizedDescription } }
        .alert(saved ?? "", isPresented: Binding { saved != nil } set: { if !$0 { saved = nil } }) { Button("OK") {} }
    }

    private func controls(_ trim: VideoTrim) -> some View {
        VStack(spacing: 8) {
            TrimBar(trim: Binding { trim } set: { self.trim = $0 }, frames: frames) { seek(to: $0) }
            HStack {
                Text("\(VideoTrim.text(trim.start)) to \(VideoTrim.text(trim.end))").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                if saving { ProgressView() }
                Button("Save Frame as Photo", systemImage: "camera") { save { try await VideoFrames.saveFrame(of: $0, at: player.currentTime(), name: name) } }
                    .accessibilityIdentifier("video-frame")
                Menu("Clip", systemImage: "scissors") {
                    Button("Save to Library", systemImage: "photo.on.rectangle") { save { try await VideoFrames.saveClip(of: $0, range: range(trim), name: name) } }
                    Button("Save to Files…", systemImage: "folder") { export(trim) }
                }
                .disabled(trim.isWhole)
                .accessibilityHint(trim.isWhole ? Text("Move the ends of the strip first.") : Text(""))
                .accessibilityIdentifier("video-clip")
            }
            .disabled(saving)
            Text("The original stays as it is.").font(.caption).foregroundStyle(Design.quiet)
        }
        .padding()
    }

    private func range(_ trim: VideoTrim) -> CMTimeRange {
        CMTimeRange(start: CMTime(seconds: trim.start, preferredTimescale: 600), end: CMTime(seconds: trim.end, preferredTimescale: 600))
    }

    private func seek(to seconds: Double) {
        player.pause()
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func load() async {
        (file, trim, frames, problem) = (nil, nil, [], nil)
        player.replaceCurrentItem(with: nil)
        do {
            guard let file = try await library.engine?.videoFile(photo.id) else { return }
            guard FileManager.default.isReadableFile(atPath: file.path(percentEncoded: false)) else {
                problem = String(localized: "Its file is not here. If it is on a drive, connect it.")
                return
            }
            let asset = AVURLAsset(url: file)
            guard try await asset.load(.isPlayable) else {
                problem = String(localized: "This kind of video can't be played here.")
                return
            }
            let duration = try await asset.load(.duration).seconds
            self.file = file
            player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
            trim = VideoTrim(duration: duration)
            for index in 0..<8 {
                let time = CMTime(seconds: duration * (Double(index) + 0.5) / 8, preferredTimescale: 600)
                // (a strip with a gap still trims)
                if let image = try? await VideoFrames.image(of: file, at: time, longEdge: 160) { frames.append(image) }
            }
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Make a file with `make` and take it into the library.
    private func save(_ make: @escaping (URL) async throws -> URL) {
        guard let file, let engine = library.engine else { return }
        player.pause()
        saving = true
        Task {
            await library.report {
                let made = try await make(file)
                defer { try? FileManager.default.removeItem(at: made.deletingLastPathComponent()) }
                let summary = try await engine.importPhotos(["paths": JSON([made.path(percentEncoded: false)]), "mode": "copy"])
                if let failure = summary.failed.first { throw CoreError.Command(message: failure.reason) }
                if let stopped = summary.stopped { throw CoreError.Command(message: stopped) }
                saved = summary.imported.isEmpty ? String(localized: "The library has this already.") : String(localized: "Saved to the library.")
            }
            saving = false
        }
    }

    private func export(_ trim: VideoTrim) {
        guard let file else { return }
        saving = true
        Task {
            await library.report {
                clip = try await VideoFrames.saveClip(of: file, range: range(trim), name: name)
                movingClip = true
            }
            saving = false
        }
    }
}

/// The clip as a strip of pictures with a handle at each end.
private struct TrimBar: View {
    @Binding var trim: VideoTrim
    let frames: [CGImage]
    let seek: (Double) -> Void

    var body: some View {
        GeometryReader { strip in
            let width = strip.size.width
            let x = { (time: Double) in trim.duration > 0 ? width * time / trim.duration : 0 }
            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    ForEach(Array(frames.enumerated()), id: \.offset) { _, frame in
                        Color.clear.overlay { Image(decorative: frame, scale: 1).resizable().scaledToFill() }.clipped()
                    }
                }
                .background(Design.raised)
                .clipShape(.rect(cornerRadius: 6))
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onChanged { seek(min(max(0, $0.location.x / width), 1) * trim.duration) })
                Color.black.opacity(0.6).frame(width: x(trim.start)).allowsHitTesting(false)
                Color.black.opacity(0.6).frame(width: max(0, width - x(trim.end))).offset(x: x(trim.end)).allowsHitTesting(false)
                handle("Start of the clip", at: x(trim.start), time: trim.start) { trim.moveStart(to: $0); return trim.start } width: { width }
                handle("End of the clip", at: x(trim.end), time: trim.end) { trim.moveEnd(to: $0); return trim.end } width: { width }
            }
            .coordinateSpace(.named("trim"))
        }
        .frame(height: 52)
        .padding(.horizontal, Design.row / 2)
    }

    private func handle(_ label: LocalizedStringKey, at x: Double, time: Double, move: @escaping (Double) -> Double, width: @escaping () -> Double) -> some View {
        Capsule().fill(Color.accentColor).frame(width: 8)
            .frame(width: Design.row, height: 52)
            .contentShape(.rect)
            .offset(x: x - Design.row / 2)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("trim")).onChanged { seek(move($0.location.x / max(1, width()) * trim.duration)) })
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(VideoTrim.text(time))
            .accessibilityAdjustableAction { direction in
                let step = trim.duration / 50
                seek(move(time + (direction == .increment ? step : -step)))
            }
    }
}
