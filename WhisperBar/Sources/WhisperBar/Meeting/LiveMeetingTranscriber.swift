@preconcurrency import AVFoundation
import Foundation
import OSLog
import SwiftUI

enum LiveMeetingAudioSource: Sendable {
    case system
    case microphone
}

final class LiveMeetingAudioBuffer: @unchecked Sendable {
    static let sampleRate = 16_000

    private let lock = NSLock()
    private let systemResampler = LiveAudioResampler()
    private let microphoneResampler = LiveAudioResampler()
    private var startedAt: Date?
    private var baseSampleIndex = 0
    private var systemSamples: [Float] = []
    private var microphoneSamples: [Float] = []
    private var systemStarted = false
    private var microphoneStarted = false

    func startSession(at startedAt: Date) {
        self.lock.withLock {
            self.startedAt = startedAt
            self.baseSampleIndex = 0
            self.systemSamples.removeAll(keepingCapacity: true)
            self.microphoneSamples.removeAll(keepingCapacity: true)
            self.systemStarted = false
            self.microphoneStarted = false
        }
        self.systemResampler.reset()
        self.microphoneResampler.reset()
    }

    func skipPause(_ seconds: TimeInterval) {
        lock.withLock { startedAt = startedAt?.addingTimeInterval(seconds) }
    }

    func append(
        _ buffer: AVAudioPCMBuffer,
        source: LiveMeetingAudioSource,
        capturedAt: Date = Date()
    ) {
        let samples: [Float]
        switch source {
        case .system:
            samples = self.systemResampler.convert(buffer)
        case .microphone:
            samples = self.microphoneResampler.convert(buffer)
        }
        guard !samples.isEmpty else { return }

        self.lock.withLock {
            guard let startedAt = self.startedAt else { return }
            let initialOffset = max(
                self.baseSampleIndex,
                Int(max(0, capturedAt.timeIntervalSince(startedAt)) * Double(Self.sampleRate))
            )

            switch source {
            case .system:
                if !self.systemStarted {
                    self.pad(&self.systemSamples, through: initialOffset)
                    self.systemStarted = true
                }
                self.systemSamples.append(contentsOf: samples)
            case .microphone:
                if !self.microphoneStarted {
                    self.pad(&self.microphoneSamples, through: initialOffset)
                    self.microphoneStarted = true
                }
                self.microphoneSamples.append(contentsOf: samples)
            }
        }
    }

    var availableSampleCount: Int {
        self.lock.withLock {
            let systemEnd = self.baseSampleIndex + self.systemSamples.count
            let microphoneEnd = self.baseSampleIndex + self.microphoneSamples.count
            if self.systemStarted, self.microphoneStarted {
                return min(systemEnd, microphoneEnd)
            }
            return max(systemEnd, microphoneEnd)
        }
    }

    func mixedSamples(from start: Int, to end: Int) -> [Float] {
        self.lock.withLock {
            guard start >= self.baseSampleIndex, end > start else { return [] }
            let localStart = start - self.baseSampleIndex
            let localEnd = end - self.baseSampleIndex
            var mixed = [Float]()
            mixed.reserveCapacity(end - start)

            for index in localStart ..< localEnd {
                let system = index < self.systemSamples.count ? self.systemSamples[index] : nil
                let microphone = index < self.microphoneSamples.count ? self.microphoneSamples[index] : nil
                let value: Float
                switch (system, microphone) {
                case let (.some(system), .some(microphone)):
                    value = (system + microphone) * 0.5
                case let (.some(system), .none):
                    value = system
                case let (.none, .some(microphone)):
                    value = microphone
                case (.none, .none):
                    value = 0
                }
                mixed.append(min(1, max(-1, value)))
            }
            return mixed
        }
    }

    func discard(before sampleIndex: Int) {
        self.lock.withLock {
            let discardCount = max(0, sampleIndex - self.baseSampleIndex)
            guard discardCount > 0 else { return }
            self.systemSamples.removeFirst(min(discardCount, self.systemSamples.count))
            self.microphoneSamples.removeFirst(min(discardCount, self.microphoneSamples.count))
            self.baseSampleIndex += discardCount
        }
    }

    func endSession() {
        self.lock.withLock {
            self.startedAt = nil
            self.baseSampleIndex = 0
            self.systemSamples.removeAll(keepingCapacity: false)
            self.microphoneSamples.removeAll(keepingCapacity: false)
            self.systemStarted = false
            self.microphoneStarted = false
        }
    }

    func appendForTesting(
        _ samples: [Float],
        source: LiveMeetingAudioSource,
        capturedAt: Date
    ) {
        self.lock.withLock {
            guard let startedAt = self.startedAt else { return }
            let initialOffset = max(
                self.baseSampleIndex,
                Int(max(0, capturedAt.timeIntervalSince(startedAt)) * Double(Self.sampleRate))
            )
            switch source {
            case .system:
                if !self.systemStarted {
                    self.pad(&self.systemSamples, through: initialOffset)
                    self.systemStarted = true
                }
                self.systemSamples.append(contentsOf: samples)
            case .microphone:
                if !self.microphoneStarted {
                    self.pad(&self.microphoneSamples, through: initialOffset)
                    self.microphoneStarted = true
                }
                self.microphoneSamples.append(contentsOf: samples)
            }
        }
    }

    private func pad(_ samples: inout [Float], through absoluteIndex: Int) {
        let requiredCount = max(0, absoluteIndex - self.baseSampleIndex)
        if samples.count < requiredCount {
            samples.append(contentsOf: repeatElement(0, count: requiredCount - samples.count))
        }
    }
}

private final class LiveAudioResampler: @unchecked Sendable {
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private let outputFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: Double(LiveMeetingAudioBuffer.sampleRate),
        channels: 1,
        interleaved: false
    )!

    func convert(_ input: AVAudioPCMBuffer) -> [Float] {
        self.lock.withLock {
            if self.inputFormat?.isEqual(input.format) != true {
                self.converter = AVAudioConverter(from: input.format, to: self.outputFormat)
                self.inputFormat = input.format
            }
            guard let converter = self.converter else { return [] }

            let ratio = self.outputFormat.sampleRate / input.format.sampleRate
            let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * ratio)) + 32
            guard let output = AVAudioPCMBuffer(
                pcmFormat: self.outputFormat,
                frameCapacity: capacity
            ) else {
                return []
            }

            let inputProvider = SingleBufferAudioInput(buffer: input)
            var conversionError: NSError?
            converter.convert(to: output, error: &conversionError) { _, status in
                inputProvider.next(status: status)
            }
            guard conversionError == nil,
                  output.frameLength > 0,
                  let channel = output.floatChannelData?[0]
            else {
                return []
            }
            return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
        }
    }

    func reset() {
        self.lock.withLock {
            self.converter = nil
            self.inputFormat = nil
        }
    }
}

final class SingleBufferAudioInput: @unchecked Sendable {
    private let lock = NSLock()
    private let buffer: AVAudioPCMBuffer
    private var suppliedInput = false

    init(buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func next(status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        self.lock.withLock {
            guard !self.suppliedInput else {
                status.pointee = .noDataNow
                return nil
            }
            self.suppliedInput = true
            status.pointee = .haveData
            return self.buffer
        }
    }
}

struct LiveDraftHandoff: Sendable {
    let historyID: String
    let baseName: String
    let transcriptPath: URL
    let language: String?
    let languageConfidence: Double?

    init(
        historyID: String,
        baseName: String,
        transcriptPath: URL,
        language: String? = nil,
        languageConfidence: Double? = nil
    ) {
        self.historyID = historyID
        self.baseName = baseName
        self.transcriptPath = transcriptPath
        self.language = language
        self.languageConfidence = languageConfidence
    }
}

@MainActor
final class LiveMeetingTranscriber: ObservableObject {
    @Published private(set) var isSessionActive = false
    @Published private(set) var draftURL: URL?
    @Published private(set) var noteReference: TranscriptNoteReference?
    @Published private(set) var calendarContext: CalendarMeetingContext?
    @Published private(set) var meetingName: String?
    @Published private(set) var excerptCount = 0
    @Published private(set) var statusText = "Live transcript idle"
    @Published private(set) var lastError: String?

    var onDraftChanged: (() -> Void)?

    private struct Session {
        let id: UUID
        let target: MeetingCaptureTarget
        let startedAt: Date
        let originalFilename: String
        let baseName: String
        let historyID: String
        let modelName: String
        let language: TranscriptionLanguage
        let computeDevice: ComputeDevice
        var processedSamples = 0
        var segments: [AppTranscriptionSegment] = []
        var detectedLanguage: String?
        var languageObservations: [LanguageDetectionObservation] = []
        var languageConfidence = 0.0
        var isFinishing = false
    }

    private let modelManager: ModelManager
    private let paths: AppPaths
    private let audioBuffer: LiveMeetingAudioBuffer
    private let engine: any LiveDraftTranscriptionEngine
    private let settingsProvider: () -> PipelineSettings
    private let chunkSampleCount: Int
    private let overlapSampleCount: Int
    private let minimumFlushSampleCount: Int
    private let pollInterval: Duration
    private let logger = Logger(subsystem: "com.whisperx.whisperbar", category: "live-transcript")
    private var session: Session?
    private var processingTask: Task<Void, Never>?

    init(
        modelManager: ModelManager,
        paths: AppPaths = .live,
        audioBuffer: LiveMeetingAudioBuffer = LiveMeetingAudioBuffer(),
        engine: (any LiveDraftTranscriptionEngine)? = nil,
        chunkDuration: TimeInterval = 8,
        overlapDuration: TimeInterval = 1.5,
        minimumFlushDuration: TimeInterval = 1,
        pollInterval: Duration = .milliseconds(400),
        settingsProvider: @escaping () -> PipelineSettings
    ) {
        self.modelManager = modelManager
        self.paths = paths
        self.audioBuffer = audioBuffer
        self.engine = engine ?? WhisperKitEngine(modelManager: modelManager)
        self.chunkSampleCount = max(1, Int(chunkDuration * Double(LiveMeetingAudioBuffer.sampleRate)))
        self.overlapSampleCount = max(0, Int(overlapDuration * Double(LiveMeetingAudioBuffer.sampleRate)))
        self.minimumFlushSampleCount = max(1, Int(minimumFlushDuration * Double(LiveMeetingAudioBuffer.sampleRate)))
        self.pollInterval = pollInterval
        self.settingsProvider = settingsProvider
    }

    func startSession(target: MeetingCaptureTarget, startedAt: Date) {
        self.cancelSession()
        let settings = self.settingsProvider()
        let originalFilename = MeetingAudioRecorder.recordingFilename(
            target: target,
            startedAt: startedAt
        )
        let preferredBaseName = URL(fileURLWithPath: originalFilename)
            .deletingPathExtension()
            .lastPathComponent
        let baseName = OutputFormatter().availableBaseName(
            preferred: preferredBaseName,
            outputDirectory: self.paths.transcripts,
            formats: [.txt, .json]
        )
        let session = Session(
            id: UUID(),
            target: target,
            startedAt: startedAt,
            originalFilename: originalFilename,
            baseName: baseName,
            historyID: UUID().uuidString,
            modelName: settings.draftModelName,
            language: target.manualOptions?.preset?.language ?? settings.language,
            computeDevice: settings.computeDevice
        )
        self.session = session
        self.lastError = nil
        self.calendarContext = nil
        self.meetingName = nil
        let noteReference = TranscriptNoteReference(
            documentID: session.historyID,
            baseName: session.baseName,
            originalFilename: session.originalFilename,
            paths: self.paths
        )
        self.noteReference = noteReference
        do {
            let repository = TranscriptNoteRepository(paths: self.paths)
            if let preset = target.manualOptions?.preset {
                try repository.savePreset(preset, reference: noteReference)
            } else {
                try repository.prepare(reference: noteReference)
            }
        } catch {
            self.lastError = "Could not create meeting note: \(error.localizedDescription)"
        }
        self.audioBuffer.startSession(at: startedAt)
        self.isSessionActive = true
        self.draftURL = nil
        self.excerptCount = 0
        self.statusText = "Preparing fast live transcript…"
        self.logger.info("Starting live transcript for \(target.displayName, privacy: .public)")
        self.processingTask = Task { @MainActor [weak self] in
            await self?.runSession(id: session.id)
        }
    }

    func finishSession() async -> LiveDraftHandoff? {
        guard var session = self.session else { return nil }
        session.isFinishing = true
        self.session = session
        self.statusText = "Finishing live draft…"
        await self.processingTask?.value
        self.processingTask = nil
        await self.engine.unloadModel()
        let completedSession = self.session ?? session

        let handoff = self.draftURL.map {
            LiveDraftHandoff(
                historyID: completedSession.historyID,
                baseName: completedSession.baseName,
                transcriptPath: $0,
                language: completedSession.detectedLanguage,
                languageConfidence: completedSession.languageConfidence
            )
        }
        self.session = nil
        self.audioBuffer.endSession()
        self.isSessionActive = false
        self.statusText = handoff == nil
            ? "No live speech was transcribed"
            : "Live draft ready for final refinement"
        return handoff
    }

    func cancelSession() {
        self.processingTask?.cancel()
        self.processingTask = nil
        self.session = nil
        self.audioBuffer.endSession()
        self.isSessionActive = false
        self.draftURL = nil
        self.noteReference = nil
        self.calendarContext = nil
        self.meetingName = nil
        self.excerptCount = 0
        Task { await self.engine.unloadModel() }
    }

    func applyMeetingName(_ name: String) {
        guard let noteReference = self.noteReference, name != self.meetingName else { return }
        do {
            try TranscriptNoteRepository(paths: self.paths).adoptTitle(
                reference: noteReference,
                title: name,
                replacing: self.meetingName
            )
            self.meetingName = name
            self.onDraftChanged?()
            NotificationCenter.default.post(
                name: .transcriptNoteDidChange,
                object: noteReference.baseName
            )
        } catch {
            self.lastError = "Could not use the meeting name: \(error.localizedDescription)"
        }
    }

    func applyCalendarContext(_ context: CalendarMeetingContext) {
        guard let noteReference = self.noteReference else { return }
        do {
            try TranscriptNoteRepository(paths: self.paths).enrich(
                reference: noteReference,
                calendarContext: context
            )
            self.calendarContext = context
            self.onDraftChanged?()
            NotificationCenter.default.post(
                name: .transcriptNoteDidChange,
                object: noteReference.baseName
            )
        } catch {
            self.lastError = "Could not attach calendar details: \(error.localizedDescription)"
        }
    }

    private func runSession(id: UUID) async {
        guard let session, session.id == id else { return }
        do {
            if self.modelManager.modelPath(for: session.modelName) == nil {
                try await self.modelManager.downloadModel(session.modelName) { [weak self] _, message in
                    Task { @MainActor in self?.statusText = "Live draft: \(message)" }
                }
            }
            try Task.checkCancellation()
            try await self.engine.loadModel(
                session.modelName,
                computeDevice: session.computeDevice
            ) { [weak self] progress in
                Task { @MainActor in self?.statusText = "Live draft: \(progress.detail)" }
            }
            self.statusText = "Listening for live speech…"

            while !Task.isCancelled {
                guard let current = self.session, current.id == id else { return }
                var processedChunk = false
                while self.audioBuffer.availableSampleCount - currentProcessedSamples(id: id)
                    >= self.chunkSampleCount
                {
                    let end = currentProcessedSamples(id: id) + self.chunkSampleCount
                    try await self.processWindow(sessionID: id, endSample: end)
                    processedChunk = true
                }

                guard let latest = self.session, latest.id == id else { return }
                if latest.isFinishing {
                    let remaining = self.audioBuffer.availableSampleCount - latest.processedSamples
                    if remaining >= self.minimumFlushSampleCount {
                        try await self.processWindow(
                            sessionID: id,
                            endSample: self.audioBuffer.availableSampleCount
                        )
                    }
                    return
                }

                if !processedChunk {
                    try await Task.sleep(for: self.pollInterval)
                }
            }
        } catch is CancellationError {
            return
        } catch {
            self.lastError = error.localizedDescription
            self.statusText = "Live transcript unavailable"
            self.logger.error("Live transcription failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func currentProcessedSamples(id: UUID) -> Int {
        guard let session, session.id == id else { return 0 }
        return session.processedSamples
    }

    private func processWindow(sessionID: UUID, endSample: Int) async throws {
        guard let session, session.id == sessionID else { return }
        let isFirstChunk = session.processedSamples == 0
        let startSample = max(0, session.processedSamples - (isFirstChunk ? 0 : self.overlapSampleCount))
        let audioSamples = self.audioBuffer.mixedSamples(from: startSample, to: endSample)
        guard !audioSamples.isEmpty else { return }

        self.statusText = self.draftURL == nil
            ? "Creating first live draft…"
            : "Updating live draft…"
        let language = session.detectedLanguage ?? session.language.languageCode
        let output = try await self.engine.transcribe(
            audioSamples: audioSamples,
            language: language,
            onProgress: nil
        )
        try Task.checkCancellation()
        guard var latest = self.session, latest.id == sessionID else { return }

        let chunkStartSeconds = Double(startSample) / Double(LiveMeetingAudioBuffer.sampleRate)
        let acceptAfter = isFirstChunk
            ? 0
            : Double(self.overlapSampleCount) / Double(LiveMeetingAudioBuffer.sampleRate)
        let adjusted = output.result.segments.compactMap { segment -> AppTranscriptionSegment? in
            let midpoint = (segment.start + segment.end) * 0.5
            guard midpoint >= acceptAfter else { return nil }
            return AppTranscriptionSegment(
                start: segment.start + chunkStartSeconds,
                end: segment.end + chunkStartSeconds,
                text: segment.text,
                words: segment.words.map { word in
                    AppWordTiming(
                        word: word.word,
                        start: word.start + chunkStartSeconds,
                        end: word.end + chunkStartSeconds,
                        speaker: nil
                    )
                }
            )
        }
        latest.segments.append(contentsOf: adjusted)
        latest.processedSamples = endSample
        if latest.language == .automatic, latest.detectedLanguage == nil {
            latest.languageObservations.append(LanguageDetectionObservation(
                language: output.result.language,
                confidence: output.result.languageConfidence,
                probabilities: [output.result.language: output.result.languageConfidence]
            ))
            if let decision = LanguageDetectionStrategy.decide(
                from: latest.languageObservations
            ) {
                latest.languageConfidence = decision.confidence
                if latest.languageObservations.count >= 3 {
                    latest.detectedLanguage = decision.language
                }
            }
        } else if latest.language != .automatic {
            latest.detectedLanguage = output.result.language
            latest.languageConfidence = output.result.languageConfidence
        }
        self.session = latest
        self.audioBuffer.discard(before: max(0, endSample - self.overlapSampleCount))

        if !latest.segments.isEmpty {
            try self.publish(latest)
            self.statusText = "Live draft updated just now"
        }
    }

    private func publish(_ session: Session) throws {
        let currentDetection = LanguageDetectionStrategy.decide(
            from: session.languageObservations
        )
        let result = AppTranscriptionResult(
            segments: session.segments,
            language: session.language.languageCode
                ?? session.detectedLanguage
                ?? currentDetection?.language
                ?? "",
            languageConfidence: session.languageConfidence,
            audioDuration: Double(session.processedSamples) / Double(LiveMeetingAudioBuffer.sampleRate),
            processingTime: Date().timeIntervalSince(session.startedAt),
            transcriptPhase: .draft,
            modelName: session.modelName
        )
        let files = try OutputFormatter().saveAll(
            result: result,
            baseName: session.baseName,
            outputDirectory: self.paths.transcripts,
            formats: [.txt, .json],
            includeSpeakers: false
        )
        guard let textURL = files.first(where: { $0.pathExtension == "txt" }) else {
            throw PipelineError.noOutputFiles
        }
        try self.upsertHistory(result: result, session: session, transcriptPath: textURL)
        self.draftURL = textURL
        self.excerptCount = result.segments.count
        self.onDraftChanged?()
        self.logger.info("Published \(result.segments.count) live transcript excerpts")
    }

    private func upsertHistory(
        result: AppTranscriptionResult,
        session: Session,
        transcriptPath: URL
    ) throws {
        var transcripts: [Transcript] = []
        if FileManager.default.fileExists(atPath: self.paths.historyFile.path) {
            do {
                let data = try Data(contentsOf: self.paths.historyFile)
                transcripts = try JSONDecoder()
                    .decode([String: [Transcript]].self, from: data)["transcripts"] ?? []
            } catch {
                let backup = self.paths.availableURL(
                    in: self.paths.stateDirectory,
                    preferredName: "history-corrupt-\(Int(Date().timeIntervalSince1970)).json"
                )
                try FileManager.default.moveItem(at: self.paths.historyFile, to: backup)
            }
        }

        let transcript = Transcript(
            id: session.historyID,
            originalFilename: session.originalFilename,
            transcriptPath: transcriptPath.path,
            completedAt: ISO8601DateFormatter().string(from: Date()),
            durationSeconds: result.audioDuration,
            language: result.language,
            speakerCount: 0,
            success: true,
            error: nil,
            transcriptPhase: .draft,
            modelName: session.modelName
        )
        if let index = transcripts.firstIndex(where: { $0.id == session.historyID }) {
            transcripts.remove(at: index)
        }
        transcripts.insert(transcript, at: 0)
        let data = try JSONEncoder().encode(["transcripts": Array(transcripts.prefix(50))])
        try FileManager.default.createDirectory(
            at: self.paths.stateDirectory,
            withIntermediateDirectories: true
        )
        try data.write(to: self.paths.historyFile, options: .atomic)
    }
}
