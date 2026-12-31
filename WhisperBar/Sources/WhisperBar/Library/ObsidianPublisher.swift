import Foundation

enum VaultError: LocalizedError {
    case invalidVault, overlap, ineligible, scopeChanged, unsafePath, edited, stale

    var errorDescription: String? {
        switch self {
        case .invalidVault: "Choose an existing Obsidian vault containing a .obsidian folder."
        case .overlap: "Work and Private require separate, non-nested vaults."
        case .ineligible: "Only classified, non-local final recordings with notes can be published."
        case .scopeChanged: "Already published to another vault or privacy scope. Review the existing publication before exporting elsewhere."
        case .unsafePath: "An Obsidian destination is outside its expected folder or is a symbolic link."
        case .edited: "A managed section was edited in Obsidian. Move your edits outside the WhisperBar markers and restore the section before retrying."
        case .stale: "Regenerate the notes after editing the transcript before publishing."
        }
    }
}

struct VaultSettings: Codable, Equatable, Sendable {
    struct Destination: Codable, Equatable, Sendable {
        var url: URL
        var automatic = false
    }
    var work: Destination?
    var personal: Destination?

    subscript(scope: RecordingPrivacy) -> Destination? {
        get { scope == .work ? work : scope == .private ? personal : nil }
        set {
            if scope == .work { work = newValue }
            if scope == .private { personal = newValue }
        }
    }

    func validate() throws {
        guard let a = work?.url, let b = personal?.url else { return }
        let paths = [a, b].map { $0.resolvingSymlinksInPath().standardizedFileURL.path.lowercased() + "/" }
        guard !paths[0].hasPrefix(paths[1]), !paths[1].hasPrefix(paths[0]) else { throw VaultError.overlap }
    }

    static func vault(_ url: URL) throws -> URL {
        let vault = url.resolvingSymlinksInPath().standardizedFileURL
        let config = vault.appendingPathComponent(".obsidian")
        guard url.isFileURL, (try? config.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw VaultError.invalidVault
        }
        return vault
    }
}

actor ObsidianPublisher {
    private struct Receipt: Codable {
        let scope: RecordingPrivacy
        let vault: String
        let pages: Set<String>
    }

    private let paths: AppPaths
    init(paths: AppPaths = .live) { self.paths = paths }

    func publish(_ name: String, settings: VaultSettings, manual: Bool) throws -> URL? {
        guard !name.isEmpty, !name.hasPrefix("."), name == (name as NSString).lastPathComponent else {
            throw VaultError.unsafePath
        }
        let repo = TranscriptNoteRepository(paths: paths)
        guard let note = repo.loadIfExists(baseName: name), note.baseName == name, !note.localOnly,
              let classification = note.recordingClassification,
              let destination = settings[classification.privacy], manual || destination.automatic,
              ![note.notes, note.generatedNotes ?? ""].joined().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            if manual { throw VaultError.ineligible }
            return nil
        }
        let source = paths.transcripts.appendingPathComponent("formats/\(name).json")
        guard let item = TranscriptArchive.read(source, paths: paths), !item.isDraft, item.id == note.documentID else {
            if manual { throw VaultError.ineligible }
            return nil
        }
        if let fingerprint = note.generatedFromTranscriptFingerprint, fingerprint != item.indexedFingerprint {
            throw VaultError.stale
        }
        try settings.validate()
        let vault = try VaultSettings.vault(destination.url)
        guard vault.path == destination.url.standardizedFileURL.path else { throw VaultError.unsafePath }
        let record = MeetingRecord(item.applying(note: note, markdownURL: repo.markdownURL(baseName: name)))
        let key = Self.hash(note.documentID)
        let vaultID = Self.hash(vault.path)
        let receipts = paths.appSupport.appendingPathComponent("ObsidianReceipts")
        let receiptURL = receipts.appendingPathComponent(key + ".json")
        let fm = FileManager.default
        var previous = Set<String>()
        if fm.fileExists(atPath: receiptURL.path) {
            let receipt = try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: receiptURL))
            guard receipt.scope == classification.privacy, receipt.vault == vaultID else { throw VaultError.scopeChanged }
            previous = receipt.pages
        }

        let root = try Self.child("WhisperBar", in: vault)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let marker = try Self.child(".scope", in: root)
        let scope = classification.privacy.rawValue
        if fm.fileExists(atPath: marker.path) {
            guard try String(contentsOf: marker, encoding: .utf8) == scope else { throw VaultError.overlap }
        } else {
            try Data(scope.utf8).write(to: marker, options: .withoutOverwriting)
        }
        let (main, pages) = Self.pages(record, note: note, key: key)
        var writes: [(URL, String, String)] = []
        let current = Set(pages.keys)
        for path in previous.union(current).sorted() {
            let parts = path.components(separatedBy: "/")
            guard parts.count == 2, ["Recordings", "People", "Daily", "Decisions"].contains(parts[0]) else {
                throw VaultError.unsafePath
            }
            let folder = try Self.child(parts[0], in: root)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = try Self.child(parts[1] + ".md", in: folder)
            let original = try Self.read(file)
            let result = try Self.merging(pages[path], key: key, into: original)
            if original != result { writes.append((file, original, result)) }
        }
        try Task.checkCancellation()
        guard repo.loadIfExists(baseName: name) == note else { throw VaultError.stale }
        try fm.createDirectory(at: receipts, withIntermediateDirectories: true)
        func remember(_ files: Set<String>) throws {
            let receipt = Receipt(scope: classification.privacy, vault: vaultID, pages: files)
            try JSONEncoder().encode(receipt).write(to: receiptURL, options: .atomic)
        }
        try remember(previous.union(current))
        for (file, original, result) in writes {
            try Task.checkCancellation()
            guard try Self.read(file) == original else { throw VaultError.edited }
            try result.write(to: file, atomically: true, encoding: .utf8)
        }
        try remember(current)
        return root.appendingPathComponent(main + ".md")
    }

    private static func child(_ name: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
              (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) == nil else {
            throw VaultError.unsafePath
        }
        return url
    }

    private static func read(_ url: URL) throws -> String {
        guard FileManager.default.fileExists(atPath: url.path) else { return "" }
        return try String(contentsOf: url, encoding: .utf8)
    }

    private static func hash(_ text: String) -> String { TranscriptFingerprint.make(from: Data(text.utf8)) }

    private static func merging(_ body: String?, key: String, into original: String) throws -> String {
        let start = "<!-- WhisperBar:\(key):"
        let end = "<!-- /WhisperBar:\(key) -->"
        let block = body.map {
            let safe = $0.replacingOccurrences(of: "<!--", with: "&lt;!--")
            return "\(start)\(hash(safe)) -->\n\(safe)\n\(end)"
        }
        guard let first = original.range(of: start) else {
            guard !original.contains(end) else { throw VaultError.edited }
            guard let block else { return original }
            return original + (original.isEmpty ? "" : "\n\n") + block + "\n"
        }
        guard let last = original.range(of: end), first.upperBound < last.lowerBound,
              let divider = original.range(of: " -->\n", range: first.upperBound..<last.lowerBound),
              divider.upperBound < last.lowerBound, original[..<last.lowerBound].hasSuffix("\n"),
              original[first.upperBound...].range(of: start) == nil,
              original[last.upperBound...].range(of: end) == nil,
              hash(String(original[divider.upperBound..<last.lowerBound].dropLast())) == original[first.upperBound..<divider.lowerBound]
        else { throw VaultError.edited }
        return original.replacingCharacters(in: first.lowerBound..<last.upperBound, with: block ?? "")
    }

    private static func pages(_ record: MeetingRecord, note: TranscriptNoteDocument, key: String) -> (String, [String: String]) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let day = formatter.string(from: record.date)
        func label(_ value: String) -> String {
            value.components(separatedBy: CharacterSet(charactersIn: "[]|#/\\:*?\"<>^").union(.controlCharacters))
                .joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        func link(_ path: String, _ title: String) -> String { "[[WhisperBar/\(path)|\(label(title))]]" }
        let main = "Recordings/\(day) \(key.prefix(16))"
        let daily = "Daily/\(day)"
        let decisions = "Decisions/\(day)"
        let source = link(main, note.title)
        var pages = [String: String]()
        var contents = ["# " + label(note.title), link(daily, day)]
        var people = [String]()
        for name in record.names.sorted() where !label(name).isEmpty {
            let path = "People/\(String(label(name).prefix(40))) \(hash(name.lowercased()).prefix(10))"
            people.append(link(path, name))
            pages[path] = "### \(label(name)) · \(day)\n\n- \(source)"
        }
        if !people.isEmpty { contents.append(people.joined(separator: " · ")) }
        if !note.notes.isEmpty { contents.append(note.notes) }
        if let generated = note.generatedNotes { contents.append(generated) }
        var entry = "### \(source)\n\n"
        if note.recordingClassification?.kind == .diary {
            entry += [note.notes, note.generatedNotes ?? ""].filter { !$0.isEmpty }.joined(separator: "\n\n")
        } else {
            entry += record.memory.summary
        }
        if !record.memory.decisions.isEmpty {
            let lines = record.memory.decisions.map { "- " + $0.decision }.joined(separator: "\n")
            pages[decisions] = "### \(source)\n\n" + lines
            contents.append(link(decisions, "Decisions"))
            entry += "\n\n" + link(decisions, "Decisions")
        }
        for action in record.actions {
            let fields = [action.item.action, action.item.owner, action.item.deadline].filter { !$0.isEmpty && $0 != "—" }
            entry += "\n- [\(action.done ? "x" : " ")] " + fields.joined(separator: " · ")
        }
        pages[main] = contents.joined(separator: "\n\n")
        pages[daily] = entry
        return (main, pages)
    }
}
