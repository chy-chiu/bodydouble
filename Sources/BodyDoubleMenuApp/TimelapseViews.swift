import AVFoundation
import AVKit
import BodyDoubleCore
import SwiftUI

// R4 player (spec §11): one unit or the whole day's reel, with red ticks at strikes and green ticks
// at returns on the scrubber.

/// Compact player used inside Today: one unit's recording or the day's reel, with strike/return
/// ticks on the scrubber and a speed control.
struct InlineTimelapsePlayer: View {
    let timelapse: TimelapseController
    let recordings: [TimelapseRecording]
    @State private var player = AVPlayer()
    @State private var progress = 0.0
    @State private var duration = 0.0
    @State private var observer: Any?
    @State private var message: String?
    @State private var speed: Float = 1
    @State private var aspect: CGFloat = 16 / 10

    var body: some View {
        VStack(spacing: 6) {
            PlayerView(player: player)
                .aspectRatio(aspect, contentMode: .fit)
                .frame(maxWidth: 720)
                .background(Color.black)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            MarkerScrubber(progress: $progress, markers: markers, onSeek: seek)
                .frame(height: 22)
                .frame(maxWidth: 720)
            HStack(spacing: 12) {
                Text(String(format: "%.0f / %.0f s", progress * duration, duration)).font(.caption.monospacedDigit())
                Picker("Speed", selection: $speed) {
                    Text("¼×").tag(Float(0.25))
                    Text("½×").tag(Float(0.5))
                    Text("1×").tag(Float(1))
                    Text("2×").tag(Float(2))
                }
                .pickerStyle(.segmented)
                .frame(width: 180)
                .onChange(of: speed) { _, value in
                    player.defaultRate = value
                    if player.rate != 0 { player.rate = value }
                }
                Spacer()
                Label("strike", systemImage: "line.diagonal").foregroundStyle(.red).font(.caption)
                Label("back to work", systemImage: "line.diagonal").foregroundStyle(.green).font(.caption)
            }
            .frame(maxWidth: 720)
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
        .onAppear(perform: load)
        .onDisappear {
            player.pause()
            if let observer { player.removeTimeObserver(observer) }
            observer = nil
        }
    }

    /// Marker fractions across everything playing, offset by each recording's place in the reel.
    private var markers: [(kind: TimelapseMarkerKind, fraction: Double)] {
        let total = recordings.reduce(0) { $0 + $1.playbackSeconds }
        guard total > 0 else { return [] }
        var offset = 0.0
        var result: [(kind: TimelapseMarkerKind, fraction: Double)] = []
        for recording in recordings {
            for marker in recording.markers {
                if let seconds = recording.videoSeconds(for: marker.at) {
                    result.append((marker.kind, (offset + seconds) / total))
                }
            }
            offset += recording.playbackSeconds
        }
        return result
    }

    private func load() {
        Task {
            guard let item = await timelapse.composition(recordings) else {
                message = "Nothing playable yet."
                return
            }
            player.replaceCurrentItem(with: item)
            duration = (try? await item.asset.load(.duration).seconds) ?? 0
            if let track = try? await item.asset.loadTracks(withMediaType: .video).first,
               let size = try? await track.load(.naturalSize), size.height > 0 {
                aspect = size.width / size.height
            }
            observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { time in
                MainActor.assumeIsolated {
                    if duration > 0 { progress = time.seconds / duration }
                }
            }
            player.defaultRate = speed
            player.play()
        }
    }

    private func seek(_ fraction: Double) {
        guard duration > 0 else { return }
        player.seek(to: CMTime(seconds: fraction * duration, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
}

struct MarkerScrubber: View {
    @Binding var progress: Double
    let markers: [(kind: TimelapseMarkerKind, fraction: Double)]
    let onSeek: (Double) -> Void

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary).frame(height: 6)
                Capsule().fill(.secondary).frame(width: max(width * progress, 0), height: 6)
                ForEach(Array(markers.enumerated()), id: \.offset) { _, marker in
                    Rectangle()
                        .fill(marker.kind == .strike ? Color.red : Color.green)
                        .frame(width: 2, height: 18)
                        .offset(x: width * marker.fraction - 1)
                }
                Circle().fill(.primary).frame(width: 12, height: 12).offset(x: width * progress - 6)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let fraction = min(max(value.location.x / max(width, 1), 0), 1)
                progress = fraction
                onSeek(fraction)
            })
        }
    }
}

struct TimelapseSettingsView: View {
    @ObservedObject var timelapse: TimelapseController
    let idleSeconds: Double

    var body: some View {
        Form {
            Section {
                Toggle("Record a timelapse while the Mac is in use", isOn: $timelapse.settings.enabled)
                Toggle("Include the camera", isOn: $timelapse.settings.cameraEnabled)
                    .disabled(!timelapse.settings.enabled)
                Text("All screens are recorded, with the camera as an inset; the camera light stays on while it is included.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Recording") {
                Stepper("One frame every \(Int(timelapse.settings.intervalSeconds)) s", value: $timelapse.settings.intervalSeconds, in: 1...10, step: 1)
                Stepper("Keep recordings for \(timelapse.settings.retentionDays) days", value: $timelapse.settings.retentionDays, in: 1...365)
                Text("Each session gets its own recording; time outside sessions is kept as \u{201C}Between sessions\u{201D}. An hour plays in about a minute. Frames are skipped while you are away (idle for \(GeneralSettingsView.duration(idleSeconds)), set in General), while paused, and while a protected app or site is in front.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Status") {
                LabeledContent("Now", value: !timelapse.isRecording ? "Not recording"
                    : timelapse.pausedForIdle ? "Paused while idle" : "Recording (\(timelapse.framesThisUnit) frames in this segment)")
                LabeledContent("Folder", value: "~/Library/Application Support/BodyDouble/timelapse").textSelection(.enabled)
                if let error = timelapse.lastError { Text(error).font(.caption).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
        .onChange(of: timelapse.settings) { _, _ in timelapse.saveSettings() }
    }
}

/// AVPlayerView wrapped for SwiftUI (SwiftUI's VideoPlayer is not available in this package build).
struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .minimal
        view.showsFullScreenToggleButton = true
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}
