import Foundation

struct NoteWorkflow: Codable, Equatable, Identifiable, Sendable {
    var id = UUID().uuidString
    var name: String
    var instructions: String
    var template = "{{summary}}\n\n{{discussion}}\n\n{{decisions}}\n\n{{actions}}\n\n{{questions}}\n\n{{risks}}"

    static let builtIns: [Self] = [
        .init(id: "meeting", name: "Meeting", instructions: ""),
        .init(id: "one-on-one", name: "1:1",
              instructions: "Focus on feedback, support requested, goals and follow-ups for each participant. Avoid guessing emotions or motives.",
              template: "{{summary}}\n\n{{actions}}\n\n{{discussion}}\n\n{{questions}}\n\n{{decisions}}"),
        .init(id: "standup", name: "Standup",
              instructions: "Group progress and next steps by person when known. Surface blockers first. Keep each update brief.",
              template: "{{summary}}\n\n{{risks}}\n\n{{discussion}}\n\n{{actions}}\n\n{{decisions}}"),
        .init(id: "brainstorm", name: "Brainstorm",
              instructions: "Group ideas by theme. Keep alternatives, tradeoffs and experiments distinct from agreed decisions.",
              template: "{{discussion}}\n\n{{questions}}\n\n{{decisions}}\n\n{{actions}}"),
        .init(id: "diary", name: "Diary",
              instructions: "Write a reflective first-person journal entry in the speaker’s own voice. Include only stated feelings and intentions. Do not frame this as a meeting.",
              template: "{{summary}}\n\n{{discussion}}\n\n{{questions}}\n\n{{actions}}")
    ]

    static let tokens = ["title", "summary", "discussion", "decisions", "actions", "questions", "risks"]

    func render(_ notes: GeneratedMeetingNotes, title: String, language: MeetingNotesLanguage,
                timestamps: Set<String>) -> String {
        let standard = notes.markdown(language: language, timestamps: timestamps)
        let headings = [language.summaryHeading, language.discussionHeading, language.decisionsHeading,
                        language.actionItemsHeading, language.openQuestionsHeading, language.risksHeading]
        var sections = ["title": title]
        var key: String?
        for line in standard.components(separatedBy: "\n") {
            if line.hasPrefix("## "), let index = headings.firstIndex(of: String(line.dropFirst(3))) {
                key = Self.tokens[index + 1]
            }
            if let key { sections[key, default: ""] += line + "\n" }
        }
        let rendered = template.replacing(/\{\{([a-z]+)\}\}/) { match in
            sections[String(match.1)]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }.replacing(/\n{3,}/, with: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return rendered.isEmpty ? standard : rendered
    }
}

struct NoteWorkflows: Codable, Equatable, Sendable {
    var workflows = NoteWorkflow.builtIns
    var defaults: [String: String] = [:]

    enum Failure: LocalizedError {
        case invalid
        var errorDescription: String? {
            "Give each workflow a unique name and include at least one valid notes placeholder in its Markdown template."
        }
    }

    static func url(_ paths: AppPaths) -> URL { paths.appSupport.appendingPathComponent("NoteWorkflows.json") }

    static func load(paths: AppPaths = .live) throws -> Self {
        guard FileManager.default.fileExists(atPath: url(paths).path) else { return Self() }
        let result = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url(paths)))
        try result.validate()
        return result
    }

    func validate() throws {
        var names = Set<String>(), ids = Set<String>()
        for workflow in workflows {
            let name = workflow.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let tags = workflow.template.matches(of: /\{\{([^{}]*)\}\}/).map { String($0.1) }
            guard !name.isEmpty, names.insert(name).inserted, ids.insert(workflow.id).inserted,
                  tags.contains(where: { $0 != "title" }), tags.allSatisfy(NoteWorkflow.tokens.contains),
                  workflow.instructions.count <= 8000, workflow.template.count <= 16000
            else { throw Failure.invalid }
        }
        guard ids.contains("meeting"), defaults.values.allSatisfy(ids.contains) else { throw Failure.invalid }
    }

    func save(paths: AppPaths = .live) throws {
        try validate()
        try FileManager.default.createDirectory(at: paths.appSupport, withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: Self.url(paths), options: .atomic)
    }

    func resolve(_ note: TranscriptNoteDocument, override: String? = nil) -> NoteWorkflow {
        let kind = note.recordingClassification?.kind ?? note.recordingPreset?.kind
        let options = [override, note.recordingPreset?.workflowID, kind.flatMap { defaults[$0.rawValue] },
                       kind == .diary ? "diary" : "meeting"]
        for id in options.compactMap({ $0 }) {
            if let match = workflows.first(where: { $0.id == id }) { return match }
        }
        return NoteWorkflow.builtIns[0]
    }

    func allowsAutomatic(_ note: TranscriptNoteDocument) -> Bool {
        guard !note.localOnly else { return false }
        let kind = note.recordingClassification?.kind ?? note.recordingPreset?.kind
        if kind == .meeting || kind == nil { return true }
        guard let kind else { return false }
        return defaults[kind.rawValue] != nil || workflows.contains { $0.id == note.recordingPreset?.workflowID }
    }
}
