import AVFoundation
import SwiftUI

enum NoteCitation {
    static func linkify(_ markdown: String) -> String {
        markdown.replacing(/〔([0-9]{1,6}:[0-5][0-9](?::[0-5][0-9])?)〕/) { match in
            "[\(match.1)](whisperbar-source://time/\(match.1))"
        }
    }

    static func segment(for url: URL, in segments: [EditableTranscriptSegment]) -> EditableTranscriptSegment? {
        guard url.scheme == "whisperbar-source", url.host == "time", url.pathComponents.count == 2 else { return nil }
        return segments.first { $0.timestamp == url.lastPathComponent }
    }
}

@MainActor
final class RecordingPlayer: ObservableObject {
    @Published private(set) var position = 0.0
    @Published private(set) var duration = 0.0
    @Published private(set) var playing = false
    @Published private(set) var error: String?
    @Published var rate: Float = 1 { didSet { player?.rate = rate } }
    private var player: AVAudioPlayer?
    private var ticker: Task<Void, Never>?

    func load(_ url: URL?) {
        pause()
        player = nil
        error = nil
        position = 0
        duration = 0
        guard let url else { return }
        do {
            let audio = try AVAudioPlayer(contentsOf: url)
            audio.enableRate = true
            audio.rate = rate
            duration = audio.duration
            player = audio
        } catch { self.error = "Unable to play this audio: \(error.localizedDescription)" }
    }

    func seek(_ seconds: Double) {
        position = min(max(seconds, 0), duration)
        player?.currentTime = position
    }

    func play(from seconds: Double? = nil) {
        guard let player else { return }
        if let seconds { seek(seconds) }
        else if position >= duration { seek(0) }
        guard !playing else { return }
        guard player.play() else { error = "Could not start playback."; return }
        playing = true
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(150))
                guard let self, !Task.isCancelled, let audio = self.player else { return }
                if !audio.isPlaying {
                    self.pause()
                    self.seek(0)
                    return
                }
                self.position = audio.currentTime
            }
        }
    }

    func pause() {
        ticker?.cancel()
        ticker = nil
        player?.pause()
        playing = false
    }
}

struct PlaybackBar: View {
    @ObservedObject var player: RecordingPlayer
    let url: URL

    var body: some View {
        HStack(spacing: 10) {
            if let error = player.error { Text(error).font(.caption).foregroundStyle(.orange) }
            else {
                Button { player.playing ? player.pause() : player.play() } label: {
                    Image(systemName: player.playing ? "pause.fill" : "play.fill").frame(width: 14)
                }.help(player.playing ? "Pause" : "Play recording")
                Button { player.seek(player.position - 10) } label: { Image(systemName: "gobackward.10") }
                Slider(value: Binding(get: { player.position }, set: player.seek), in: 0...max(0.01, player.duration))
                    .accessibilityLabel("Audio position")
                Text("\(time(player.position)) / \(time(player.duration))").font(.caption.monospacedDigit())
                Picker("Playback speed", selection: $player.rate) {
                    ForEach([Float(0.75), 1, 1.25, 1.5, 2], id: \.self) { Text("\($0.formatted())×").tag($0) }
                }.labelsHidden().fixedSize()
            }
            Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                Image(systemName: "folder")
            }.help("Show original audio")
        }
        .buttonStyle(.borderless).controlSize(.small)
        .padding(.horizontal, 20).padding(.bottom, 10)
        .onChange(of: url, initial: true) { player.load(url) }
        .onDisappear { player.load(nil) }
    }

    private func time(_ seconds: Double) -> String {
        String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }
}
