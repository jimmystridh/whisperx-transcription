import Darwin
import Foundation

struct RecordingRule: Codable, Equatable, Identifiable, Sendable {
    let id: String
    var name: String
    var privacy: RecordingPrivacy
    var kind: RecordingKind?
    var action: RecordingRuleAction
    var enabled: Bool?

    var requiresGeneratedNotes: Bool {
        switch self.action {
        case .exportNotes: true
        case let .runScript(_, _, requiresGeneratedNotes): requiresGeneratedNotes
        case .copyAudio, .copyTranscript: false
        }
    }

    func matches(_ classification: RecordingClassification) -> Bool {
        enabled != false && self.privacy != .uncertain && self.privacy == classification.privacy
            && (self.kind == nil || self.kind == classification.kind)
    }

    fileprivate func validate() throws {
        guard !self.id.isEmpty,
              self.id.utf8.count <= 80,
              self.id.utf8.allSatisfy({ byte in
                  (48 ... 57).contains(byte) || (65 ... 90).contains(byte) || (97 ... 122).contains(byte)
                      || byte == 45 || byte == 95
              }),
              !self.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw RecordingRuleError.invalidRule("Each rule needs a name and a short ID using letters, numbers, hyphens, or underscores.")
        }
        guard self.privacy != .uncertain else {
            throw RecordingRuleError.invalidRule("Rule \(self.id) must match private or work recordings.")
        }

        switch self.action {
        case let .copyAudio(directory), let .copyTranscript(directory), let .exportNotes(directory):
            try Self.validatePath(directory, ruleID: self.id)
        case let .runScript(executable, arguments, _):
            try Self.validatePath(executable, ruleID: self.id)
            guard arguments.allSatisfy({ !$0.utf8.contains(0) }) else {
                throw RecordingRuleError.invalidRule("Rule \(self.id) contains an invalid script argument.")
            }
        }
    }

    private static func validatePath(_ path: String, ruleID: String) throws {
        guard (path.hasPrefix("/") || path.hasPrefix("~/")), !path.utf8.contains(0) else {
            throw RecordingRuleError.invalidRule("Rule \(ruleID) must use an absolute path or a path starting with ~/.")
        }
    }
}

enum RecordingRuleAction: Codable, Equatable, Sendable {
    case copyAudio(directory: String)
    case copyTranscript(directory: String)
    case exportNotes(directory: String)
    case runScript(executable: String, arguments: [String], requiresGeneratedNotes: Bool)

    private enum ActionType: String, Codable {
        case copyAudio, copyTranscript, exportNotes, runScript
    }

    private enum CodingKeys: String, CodingKey {
        case type, directory, executable, arguments, requiresGeneratedNotes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(ActionType.self, forKey: .type) {
        case .copyAudio:
            self = .copyAudio(directory: try container.decode(String.self, forKey: .directory))
        case .copyTranscript:
            self = .copyTranscript(directory: try container.decode(String.self, forKey: .directory))
        case .exportNotes:
            self = .exportNotes(directory: try container.decode(String.self, forKey: .directory))
        case .runScript:
            self = .runScript(
                executable: try container.decode(String.self, forKey: .executable),
                arguments: try container.decodeIfPresent([String].self, forKey: .arguments) ?? [],
                requiresGeneratedNotes: try container.decodeIfPresent(Bool.self, forKey: .requiresGeneratedNotes) ?? false
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .copyAudio(directory):
            try container.encode(ActionType.copyAudio, forKey: .type)
            try container.encode(directory, forKey: .directory)
        case let .copyTranscript(directory):
            try container.encode(ActionType.copyTranscript, forKey: .type)
            try container.encode(directory, forKey: .directory)
        case let .exportNotes(directory):
            try container.encode(ActionType.exportNotes, forKey: .type)
            try container.encode(directory, forKey: .directory)
        case let .runScript(executable, arguments, requiresGeneratedNotes):
            try container.encode(ActionType.runScript, forKey: .type)
            try container.encode(executable, forKey: .executable)
            try container.encode(arguments, forKey: .arguments)
            try container.encode(requiresGeneratedNotes, forKey: .requiresGeneratedNotes)
        }
    }
}

enum RecordingRuleSet {
    static func fileURL(paths: AppPaths) -> URL {
        paths.appSupport.appendingPathComponent("RecordingRules.json")
    }

    static func prepareFile(paths: AppPaths) throws -> URL {
        let url = self.fileURL(paths: paths)
        try FileManager.default.createDirectory(at: paths.appSupport, withIntermediateDirectories: true)
        do {
            try Data("[]\n".utf8).write(to: url, options: .withoutOverwriting)
        } catch CocoaError.fileWriteFileExists {
            return url
        }
        return url
    }

    static func load(paths: AppPaths) throws -> [RecordingRule] {
        let data: Data
        do {
            data = try Data(contentsOf: self.fileURL(paths: paths))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
        let rules: [RecordingRule]
        do {
            rules = try JSONDecoder().decode([RecordingRule].self, from: data)
        } catch let error as DecodingError {
            throw RecordingRuleError.invalidRule(Self.description(for: error))
        }
        try validate(rules)
        return rules
    }

    static func save(_ rules: [RecordingRule], paths: AppPaths) throws {
        try validate(rules)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(at: paths.appSupport, withIntermediateDirectories: true)
        try encoder.encode(rules).write(to: fileURL(paths: paths), options: .atomic)
    }

    private static func validate(_ rules: [RecordingRule]) throws {
        var ruleIDs = Set<String>()
        for rule in rules {
            try rule.validate()
            guard ruleIDs.insert(rule.id).inserted else {
                throw RecordingRuleError.invalidRule("The rule ID \(rule.id) is used more than once.")
            }
        }
    }

    private static func description(for error: DecodingError) -> String {
        let context: DecodingError.Context
        let key: (any CodingKey)?
        switch error {
        case let .typeMismatch(_, value), let .valueNotFound(_, value), let .dataCorrupted(value):
            context = value
            key = nil
        case let .keyNotFound(missing, value):
            context = value
            key = missing
        @unknown default:
            return "The rules file could not be decoded."
        }
        let path = (context.codingPath + [key].compactMap { $0 }).map {
            $0.intValue.map { "[\($0)]" } ?? $0.stringValue
        }.joined(separator: ".")
        return path.isEmpty ? "Use a valid JSON array of rules." : "Check the value at \(path)."
    }
}

struct RecordingRuleContext: Sendable {
    let classification: RecordingClassification
    let reference: TranscriptNoteReference
    let recordingURL: URL?
    let note: TranscriptNoteDocument

    fileprivate var standaloneNotes: String? {
        guard let generatedNotes = self.note.generatedNotes,
              !MeetingNotesMarkdown.standalone(generatedNotes).isEmpty
        else { return nil }
        return GoogleDocsMarkdownBuilder.markdown(for: GoogleDocsExportSource(
            reference: self.reference,
            title: self.note.title,
            generatedNotes: generatedNotes,
            language: self.note.generatedNotesLanguage,
            generatedAt: self.note.generatedAt,
            calendarContext: nil,
            previousExport: nil
        ))
    }
}

actor RecordingRuleExecutor {
    private let paths: AppPaths

    init(paths: AppPaths = .live) {
        self.paths = paths
    }

    func execute(_ rule: RecordingRule, context: RecordingRuleContext) async throws -> URL? {
        try Task.checkCancellation()
        try context.note.requireExternalProcessing()
        try rule.validate()
        guard rule.matches(context.classification) else { throw RecordingRuleError.ruleDoesNotMatch }

        switch rule.action {
        case let .copyAudio(directory):
            guard let recordingURL = context.recordingURL else { throw RecordingRuleError.recordingUnavailable }
            let destination = try self.destination(directory: directory, filename: recordingURL.lastPathComponent)
            try FileManager.default.copyItem(at: recordingURL, to: destination)
            return destination
        case let .copyTranscript(directory):
            guard FileManager.default.fileExists(atPath: context.reference.textURL.path) else {
                throw RecordingRuleError.transcriptUnavailable
            }
            let destination = try self.destination(directory: directory, filename: context.reference.textURL.lastPathComponent)
            try FileManager.default.copyItem(at: context.reference.textURL, to: destination)
            return destination
        case let .exportNotes(directory):
            guard let markdown = context.standaloneNotes else { throw RecordingRuleError.notesUnavailable }
            let destination = try self.destination(directory: directory, filename: "\(context.reference.baseName).md")
            try Data(markdown.utf8).write(to: destination, options: .withoutOverwriting)
            return destination
        case let .runScript(executable, arguments, requiresGeneratedNotes):
            let notes = context.standaloneNotes
            if requiresGeneratedNotes, notes == nil { throw RecordingRuleError.notesUnavailable }
            let executable = Self.fileURL(executable)
            guard FileManager.default.isExecutableFile(atPath: executable.path),
                  (try? executable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            else { throw RecordingRuleError.scriptUnavailable }
            try await Self.runScript(executable: executable, arguments: arguments, ruleID: rule.id, context: context, notes: notes)
            return nil
        }
    }

    private func destination(directory: String, filename: String) throws -> URL {
        let directory = Self.resolvingDirectoryAncestors(of: Self.fileURL(directory))
        let cleanFilename = (filename as NSString).lastPathComponent
        guard !cleanFilename.isEmpty, cleanFilename != ".", cleanFilename != ".." else {
            throw RecordingRuleError.invalidOutputName
        }
        try self.requireOutsideIncoming(directory)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let resolved = directory.resolvingSymlinksInPath()
        try self.requireOutsideIncoming(resolved)
        return self.paths.availableURL(in: resolved, preferredName: cleanFilename)
    }

    private func requireOutsideIncoming(_ directory: URL) throws {
        let roots = [self.paths.incoming.standardizedFileURL, self.paths.incoming.resolvingSymlinksInPath()]
        for target in [directory.standardizedFileURL, directory.resolvingSymlinksInPath()] {
            guard !roots.contains(where: { target.pathComponents.starts(with: $0.pathComponents) }) else {
                throw RecordingRuleError.destinationIsIncoming
            }
        }
    }

    private static func fileURL(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath()
    }

    private static func resolvingDirectoryAncestors(of directory: URL) -> URL {
        var ancestor = directory
        var components: [String] = []
        while !FileManager.default.fileExists(atPath: ancestor.path), ancestor.path != "/" {
            components.append(ancestor.lastPathComponent)
            ancestor.deleteLastPathComponent()
        }
        return components.reversed().reduce(ancestor.resolvingSymlinksInPath()) { parent, component in
            parent.appendingPathComponent(component, isDirectory: true)
        }
    }

    private static func runScript(
        executable: URL,
        arguments: [String],
        ruleID: String,
        context: RecordingRuleContext,
        notes: String?
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result {
                    try Self.runScriptAndWait(
                        executable: executable,
                        arguments: arguments,
                        ruleID: ruleID,
                        context: context,
                        notes: notes
                    )
                })
            }
        }
    }

    private static func runScriptAndWait(
        executable: URL,
        arguments: [String],
        ruleID: String,
        context: RecordingRuleContext,
        notes: String?
    ) throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhisperBar-RecordingRule-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        defer { try? FileManager.default.removeItem(at: folder) }
        let notesURL = try notes.map { markdown in
            let url = folder.appendingPathComponent("Notes.md")
            try Data(markdown.utf8).write(to: url, options: .withoutOverwriting)
            return url
        }
        let manifest = RecordingRuleManifest(
            ruleID: ruleID,
            documentID: context.reference.documentID,
            title: context.note.title,
            privacy: context.classification.privacy,
            kind: context.classification.kind,
            recordingPath: context.recordingURL?.path,
            transcriptPath: context.reference.textURL.path,
            structuredTranscriptPath: context.reference.jsonURL.path,
            notesPath: notesURL?.path
        )
        let manifestURL = folder.appendingPathComponent("Recording.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(manifest).write(to: manifestURL, options: .withoutOverwriting)

        let finished = DispatchSemaphore(value: 0)
        let process = Process()
        process.executableURL = executable
        process.arguments = [manifestURL.path] + arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        guard finished.wait(timeout: .now() + .seconds(300)) == .success else {
            if process.isRunning { process.terminate() }
            if finished.wait(timeout: .now() + .seconds(3)) == .timedOut, process.isRunning {
                Darwin.kill(process.processIdentifier, SIGKILL)
            }
            throw RecordingRuleError.scriptTimedOut
        }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw RecordingRuleError.scriptFailed(process.terminationStatus)
        }
    }
}

private struct RecordingRuleManifest: Encodable {
    let ruleID: String
    let documentID: String
    let title: String
    let privacy: RecordingPrivacy
    let kind: RecordingKind
    let recordingPath: String?
    let transcriptPath: String
    let structuredTranscriptPath: String
    let notesPath: String?
}

enum RecordingRuleError: LocalizedError {
    case invalidRule(String)
    case ruleDoesNotMatch
    case destinationIsIncoming
    case invalidOutputName
    case recordingUnavailable
    case transcriptUnavailable
    case notesUnavailable
    case scriptUnavailable
    case scriptTimedOut
    case scriptFailed(Int32)

    var errorDescription: String? {
        switch self {
        case let .invalidRule(message): "Recording rules: \(message)"
        case .ruleDoesNotMatch: "The rule does not match this classification."
        case .destinationIsIncoming: "Recording rules cannot write into the incoming audio folder."
        case .invalidOutputName: "The recording has an invalid output filename."
        case .recordingUnavailable: "The archived recording is unavailable."
        case .transcriptUnavailable: "The plain text transcript is unavailable."
        case .notesUnavailable: "Generated meeting notes are unavailable."
        case .scriptUnavailable: "The configured script must be an executable file."
        case .scriptTimedOut: "The configured script exceeded its five-minute limit."
        case let .scriptFailed(status): "The configured script exited with status \(status)."
        }
    }
}
