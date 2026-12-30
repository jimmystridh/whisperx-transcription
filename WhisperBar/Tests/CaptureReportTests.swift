import Foundation
import Testing

@testable import WhisperBar

struct CaptureReportTests {
    @Test
    func interruptedStreamYieldsToTheLongerAudibleBackup() {
        let url = URL(fileURLWithPath: "/tmp/example")
        let stream = CapturedMeetingAudioPart(url: url, presentationTime: nil, peakAmplitude: 0.1, duration: 13)
        let backup = CapturedMeetingAudioPart(url: url, presentationTime: nil, peakAmplitude: 0.2, duration: 60)
        let silent = CapturedMeetingAudioPart(url: url, presentationTime: nil, peakAmplitude: 0, duration: 70)
        #expect(CapturedMeetingAudioPart.preferredMic(stream: stream, fallback: backup)?.duration == 60)
        #expect(CapturedMeetingAudioPart.preferredMic(stream: stream, fallback: silent)?.duration == 13)
    }

    @Test
    func repeatedPausesFreezeBookmarksAndExcludePausedTime() {
        let start = Date()
        var timeline = CaptureTimeline(start: start)
        timeline.toggle(at: start.addingTimeInterval(10))
        #expect(timeline.elapsed(at: start.addingTimeInterval(21)) == 10)
        timeline.toggle(at: start.addingTimeInterval(30))
        timeline.toggle(at: start.addingTimeInterval(37))
        timeline.toggle(at: start.addingTimeInterval(42))
        #expect(timeline.elapsed(at: start.addingTimeInterval(45)) == 20)
        let gate = MicrophoneGate()
        gate.isMuted = true
        gate.isPaused = true
        gate.isPaused = false
        #expect(gate.isMuted && !gate.isPaused)
    }

    @Test
    func captureDiagnosticsSeparateSilenceClippingAndMicrophoneEvidence() {
        var report = CaptureReport(retention: .mix)
        for i in 0..<8 { report.measure(.init(systemAmplitude: 0, microphoneAmplitude: 1), elapsed: Double(i)) }
        report.measure(.init(systemAmplitude: 0.1, microphoneAmplitude: 0.4), elapsed: 3.1)
        report.finish(system: true, micAudible: true, systemAudible: false, interrupted: false)
        #expect(report.warnings.count == 2)
        #expect(!report.microphoneSeconds.contains(3))
        let segments = [EditableTranscriptSegment(id: 1, start: 0, end: 8, text: "Hello", speaker: "A"),
                        EditableTranscriptSegment(id: 2, start: 8, end: 16, text: "Hi", speaker: "B")]
        #expect(VoiceProfile.microphoneSpeaker(segments, seconds: report.microphoneSeconds) == "A")
        #expect(VoiceProfile.microphoneSpeaker(segments, seconds: Set(0..<16)) == nil)
        var diary = CaptureReport(retention: .mix)
        diary.finish(system: false, micAudible: true, systemAudible: false, interrupted: false)
        #expect(diary.warnings.isEmpty)
    }

    @Test
    func separateTracksRequireExplicitPerKindOptIn() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
        defer { defaults.removePersistentDomain(forName: root.lastPathComponent) }
        defaults.set(AudioRetention.tracks.rawValue, forKey: AudioRetention.key(.meeting))
        #expect(AudioRetention.policy(for: .diary, defaults: defaults) == .mix)
        let paths = AppPaths(projectRoot: root, appSupport: root, stateDirectory: root)
        try paths.createRuntimeDirectories()
        let parts = try ["microphone.caf", "system.caf"].map { name in
            let url = root.appendingPathComponent(name)
            try Data(name.utf8).write(to: url)
            return CapturedMeetingAudioPart(url: url, presentationTime: nil)
        }
        var report = CaptureReport(retention: .policy(for: .meeting, defaults: defaults))
        try report.retain(parts, paths: paths)
        #expect(report.tracks.map(\.lastPathComponent) == ["microphone.caf", "system.caf"])
        #expect(try Data(contentsOf: report.tracks[0]) == Data("microphone.caf".utf8))
        var other = CaptureReport(retention: .mix)
        try other.retain(parts, paths: paths)
        #expect(other.tracks.isEmpty)
    }

    @Test
    func rememberedCorrectionsAreWholePhrasesAndNeverCascade() throws {
        let correction = try #require(VocabularyRule.difference("Vi använder visa spis.", "Vi använder Visma Spiris."))
        let vocabulary = Vocabulary([correction, .init(heard: "Visma", replacement: "Other"),
                                     .init(heard: "visa", replacement: "Visa")])
        #expect(vocabulary.correct("VISA SPIS, förvisa visa.") == "Visma Spiris, förvisa Visa.")
        #expect(VocabularyRule.difference("Hello", "Hello") == nil)
        #expect(VocabularyRule.difference("Delete this", "Delete") == nil)
    }
}
