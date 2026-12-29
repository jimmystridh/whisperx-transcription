@preconcurrency import AVFoundation
import SwiftUI

struct CaptureHealth: Sendable {
    let includesSystem: Bool
    private var lastMic: Date
    private var lastSystem: Date
    private var lastUpdate: Date

    init(start: Date, includesSystem: Bool) {
        self.includesSystem = includesSystem
        lastMic = start
        lastSystem = start
        lastUpdate = start
    }

    mutating func record(_ levels: MeetingAudioLevels, at time: Date) {
        lastUpdate = time
        if levels.systemAmplitude >= CapturedMeetingAudioPart.audibleAmplitudeThreshold { lastSystem = time }
        if levels.microphoneAmplitude >= CapturedMeetingAudioPart.audibleAmplitudeThreshold { lastMic = time }
    }

    mutating func warning(at time: Date, muted: Bool, freeBytes: Int64?) -> String? {
        if muted { lastMic = time }
        if let freeBytes, freeBytes < 1_000_000_000 { return "Less than 1 GB free. Save your recording soon." }
        if time.timeIntervalSince(lastUpdate) >= 10 { return "Audio levels stopped updating. Check your input device." }
        var silent: [String] = []
        if !muted, time.timeIntervalSince(lastMic) >= 30 { silent.append("microphone") }
        if includesSystem, time.timeIntervalSince(lastSystem) >= 30 { silent.append("system audio") }
        return silent.isEmpty ? nil : "No audible \(silent.joined(separator: " or ")) for 30 seconds."
    }
}

struct CaptureRecovery: Identifiable, Sendable {
    let directory: URL
    let tracks: [URL]
    let date: Date
    var id: URL { directory }

    static func scan(paths: AppPaths) -> [Self] {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: paths.meetingCaptureTemp, includingPropertiesForKeys: [.creationDateKey, .isDirectoryKey, .isSymbolicLinkKey],
            options: .skipsHiddenFiles
        )) ?? []
        return folders.compactMap { folder -> Self? in
            guard let info = try? folder.resourceValues(forKeys: [.creationDateKey, .isDirectoryKey, .isSymbolicLinkKey]),
                  info.isDirectory == true, info.isSymbolicLink != true,
                  !FileManager.default.fileExists(atPath: folder.appendingPathComponent("Recovered").path)
            else { return nil }
            let tracks = ["system.caf", "microphone.caf", "microphone-fallback.caf", "mix.m4a"].compactMap { name -> URL? in
                let url = folder.appendingPathComponent(name)
                guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                      info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) > 0 else { return nil }
                return url
            }
            guard !tracks.isEmpty else { return nil }
            return Self(directory: folder, tracks: tracks, date: info.creationDate ?? .distantPast)
        }.sorted { $0.date > $1.date }
    }

    static func bestTracks(_ tracks: [URL]) -> [URL] {
        let system = tracks.first { $0.lastPathComponent == "system.caf" }
        let mic = tracks.first { $0.lastPathComponent == "microphone.caf" }
            ?? tracks.first { $0.lastPathComponent == "microphone-fallback.caf" }
        let raw = [system, mic].compactMap { $0 }
        return raw.isEmpty ? Array(tracks.prefix(1)) : raw
    }

    func recover(paths: AppPaths) async throws -> URL {
        var readable: [URL] = []
        for track in tracks {
            let asset = AVURLAsset(url: track)
            if let duration = try? await asset.load(.duration), duration.seconds > 0,
               let audio = try? await asset.loadTracks(withMediaType: .audio), !audio.isEmpty {
                readable.append(track)
            }
        }
        let parts = Self.bestTracks(readable).map { CapturedMeetingAudioPart(url: $0, presentationTime: nil) }
        guard !parts.isEmpty else { throw MeetingRecordingError.noAudioCaptured }
        let mix = directory.appendingPathComponent("recovery-\(UUID().uuidString).m4a")
        try await MeetingAudioMixer.export(parts: parts, to: mix)
        let preset = RecordingPreset(name: "Recovered", kind: .other)
        let name = "LocalOnly-Recovered \(date.ISO8601Format().replacingOccurrences(of: ":", with: ".")) \(UUID().uuidString.prefix(8))"
        let destination = paths.incoming.appendingPathComponent("\(name).m4a")
        let intake = RecordingIntake(preset: preset, baseName: name, documentID: UUID().uuidString)
        try intake.publish(mix: mix, to: destination, paths: paths)
        try? Data(destination.lastPathComponent.utf8).write(to: directory.appendingPathComponent("Recovered"), options: .atomic)
        return destination
    }
}

struct RecoveryView: View {
    @ObservedObject var store: NativeTranscriptionStore
    @State private var active: URL?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Interrupted recordings").font(.title2.bold())
            Text("Recover readable tracks as a new local-only recording. Timing between tracks is approximate. Originals stay in the capture folder.")
                .foregroundStyle(.secondary)
            List(store.recoveries) { item in
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.date.formatted()).fontWeight(.medium)
                        Text(item.tracks.map(\.lastPathComponent).joined(separator: " · ")).font(.caption)
                    }
                    Spacer()
                    Button("Show Files") { NSWorkspace.shared.open(item.directory) }
                    if active == item.id { ProgressView().controlSize(.small) }
                    else {
                        Button("Recover & Transcribe") {
                            active = item.id
                            Task {
                                do {
                                    try await store.recover(item)
                                    message = "Recovered audio queued for local transcription."
                                } catch { message = error.localizedDescription }
                                active = nil
                            }
                        }.disabled(active != nil)
                    }
                }.padding(.vertical, 6)
            }
            if let message { Text(message).textSelection(.enabled) }
            if store.recoveries.isEmpty { Text("No interrupted recordings found.").foregroundStyle(.secondary) }
        }.padding(20).frame(minWidth: 580, minHeight: 340)
    }
}
