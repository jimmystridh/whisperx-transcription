import Foundation

enum TranscriptionStatus: Equatable, Sendable {
    case idle
    case recordingMeeting(String)
    case transcribing(filename: String, stage: String)
    case error(String)
    case disconnected
}

enum TranscriptPhase: String, Codable, Sendable {
    case draft
    case final
}

struct Transcript: Identifiable, Codable, Sendable {
    let id: String
    let originalFilename: String
    let transcriptPath: String
    let completedAt: String
    let durationSeconds: Double
    let language: String
    let speakerCount: Int
    let success: Bool
    let error: String?
    let transcriptPhase: TranscriptPhase
    let modelName: String?
    var customTitle: String?
    var manualNotes: String
    var generatedMeetingNotes: String
    var notesMarkdownPath: String?
    var recordingClassification: RecordingClassification?
    var localOnly = false
    var searchText = ""
    var participantNames = ""
    var note: TranscriptNoteDocument?
    var indexedSegments: [EditableTranscriptSegment] = []
    var indexedFingerprint: String?

    init(
        id: String,
        originalFilename: String,
        transcriptPath: String,
        completedAt: String,
        durationSeconds: Double,
        language: String,
        speakerCount: Int,
        success: Bool,
        error: String?,
        transcriptPhase: TranscriptPhase = .final,
        modelName: String? = nil,
        customTitle: String? = nil,
        manualNotes: String = "",
        generatedMeetingNotes: String = "",
        notesMarkdownPath: String? = nil
    ) {
        self.id = id
        self.originalFilename = originalFilename
        self.transcriptPath = transcriptPath
        self.completedAt = completedAt
        self.durationSeconds = durationSeconds
        self.language = language
        self.speakerCount = speakerCount
        self.success = success
        self.error = error
        self.transcriptPhase = transcriptPhase
        self.modelName = modelName
        self.customTitle = customTitle
        self.manualNotes = manualNotes
        self.generatedMeetingNotes = generatedMeetingNotes
        self.notesMarkdownPath = notesMarkdownPath
    }

    enum CodingKeys: String, CodingKey {
        case id
        case originalFilename = "original_filename"
        case transcriptPath = "transcript_path"
        case completedAt = "completed_at"
        case durationSeconds = "duration_seconds"
        case language
        case speakerCount = "speaker_count"
        case success
        case error
        case transcriptPhase = "transcript_phase"
        case modelName = "model_name"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.originalFilename = try container.decode(String.self, forKey: .originalFilename)
        self.transcriptPath = try container.decode(String.self, forKey: .transcriptPath)
        self.completedAt = try container.decode(String.self, forKey: .completedAt)
        self.durationSeconds = try container.decode(Double.self, forKey: .durationSeconds)
        self.language = try container.decode(String.self, forKey: .language)
        self.speakerCount = try container.decode(Int.self, forKey: .speakerCount)
        self.success = try container.decode(Bool.self, forKey: .success)
        self.error = try container.decodeIfPresent(String.self, forKey: .error)
        self.transcriptPhase = try container.decodeIfPresent(
            TranscriptPhase.self,
            forKey: .transcriptPhase
        ) ?? .final
        self.modelName = try container.decodeIfPresent(String.self, forKey: .modelName)
        self.customTitle = nil
        self.manualNotes = ""
        self.generatedMeetingNotes = ""
        self.notesMarkdownPath = nil
    }

    var displayName: String {
        if let customTitle = self.customTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !customTitle.isEmpty
        {
            return customTitle
        }
        return self.sourceDisplayName
    }

    var sourceDisplayName: String {
        let url = URL(fileURLWithPath: self.originalFilename)
        return url.deletingPathExtension().lastPathComponent
    }

    var formattedDuration: String {
        let minutes = Int(self.durationSeconds / 60)
        let seconds = Int(self.durationSeconds.truncatingRemainder(dividingBy: 60))
        if minutes > 0 {
            return "\(minutes)m \(seconds)s"
        }
        return "\(seconds)s"
    }

    var completedDate: Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: self.completedAt)
            ?? ISO8601DateFormatter().date(from: self.completedAt)
    }

    var languageFlag: String {
        switch self.language.lowercased() {
        case "sv": "🇸🇪"
        case "en": "🇺🇸"
        default: "🌐"
        }
    }

    var isDraft: Bool {
        self.transcriptPhase == .draft
    }

    var hasManualNotes: Bool {
        !self.manualNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasGeneratedMeetingNotes: Bool {
        !self.generatedMeetingNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasMeetingNotes: Bool {
        self.hasManualNotes || self.hasGeneratedMeetingNotes
    }

    func applying(note: TranscriptNoteDocument, markdownURL: URL) -> Transcript {
        var transcript = self
        transcript.note = note
        transcript.customTitle = note.title
        transcript.manualNotes = note.notes
        transcript.generatedMeetingNotes = note.generatedNotes ?? ""
        transcript.recordingClassification = note.recordingClassification
        transcript.localOnly = note.localOnly
        transcript.participantNames = (note.calendarContext?.participants.map(\.displayName) ?? []).joined(separator: "\n")
        transcript.notesMarkdownPath = markdownURL.path
        return transcript
    }
}
