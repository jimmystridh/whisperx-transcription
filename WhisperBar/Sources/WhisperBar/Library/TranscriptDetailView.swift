import AppKit
import SwiftUI

enum SpeakerPalette {
    static let colors: [Color] = [.blue, .green, .orange, .purple, .pink, .teal, .indigo, .brown]

    static func color(at index: Int) -> Color {
        self.colors[index % self.colors.count]
    }
}

@MainActor
struct TranscriptDetailView: View {
    @StateObject private var store: TranscriptDetailStore
    @StateObject private var player = RecordingPlayer()
    @State private var jump: Int?
    @State private var jumpRevision = 0
    private let source: TranscriptSource?
    private let report: CaptureReport?
    let onReprocess: (Transcript) -> Void
    @State private var searchQuery = ""
    @State private var editingSegmentID: Int?
    @State private var editingText = ""
    @State private var isNotesVisible: Bool
    @State private var copyConfirmation: String?
    @State private var errorMessage: String?
    @State private var isGoogleDocsExportPresented = false
    @State private var isLunaConfirmationPresented = false
    @State private var isRuleConfirmationPresented = false
    @AppStorage(TranscriptMarkdownOptions.includeTimestampsKey)
    private var markdownIncludesTimestamps = false
    @AppStorage(TranscriptMarkdownOptions.includeSpeakersKey)
    private var markdownIncludesSpeakers = true

    init(
        transcript: Transcript,
        source: TranscriptSource? = nil,
        onReprocess: @escaping (Transcript) -> Void
    ) {
        self.source = source
        self.report = transcript.note?.captureReport
        _store = StateObject(wrappedValue: TranscriptDetailStore(transcript: transcript))
        self.onReprocess = onReprocess
        _isNotesVisible = State(initialValue: transcript.hasMeetingNotes)
    }

    private var visibleSegments: [EditableTranscriptSegment] {
        self.store.segments(matching: self.searchQuery)
    }

    private var markdownOptions: TranscriptMarkdownOptions {
        TranscriptMarkdownOptions(
            includeTimestamps: self.markdownIncludesTimestamps,
            includeSpeakers: self.markdownIncludesSpeakers
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            self.header
            if let report {
                CaptureReportBar(report: report, reference: store.reference, seek: seek)
            }
            if let url = store.audioURL, !store.isDraft { PlaybackBar(player: player, url: url) }
            Divider()
            HSplitView {
                self.transcriptPane
                    .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
                if self.isNotesVisible {
                    self.notesPane
                        .frame(minWidth: 260, idealWidth: 320, maxWidth: 460)
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .background(
            Button("") { self.store.saveNoteNow() }
                .keyboardShortcut("s", modifiers: [.command])
                .hidden()
        )
        .onDisappear {
            player.pause()
            self.store.saveNoteNow()
        }
        .sheet(isPresented: self.$isGoogleDocsExportPresented) {
            GoogleDocsExportView(source: self.store.googleDocsExportSource)
        }
        .alert("Couldn’t save the edit", isPresented: Binding(
            get: { self.errorMessage != nil },
            set: { if !$0 { self.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(self.errorMessage ?? "Unknown error")
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                TextField(
                    "Transcript title",
                    text: Binding(
                        get: { self.store.title },
                        set: { self.store.setTitle($0) }
                    )
                )
                .textFieldStyle(.plain)
                .font(.title2.weight(.semibold))
                .lineLimit(1)

                Spacer()

                self.phaseBadge
            }

            HStack(spacing: 12) {
                if let date = self.store.transcript.completedDate {
                    Label(
                        date.formatted(date: .abbreviated, time: .shortened),
                        systemImage: "calendar"
                    )
                }
                Label(self.store.transcript.formattedDuration, systemImage: "clock")
                if !self.store.transcript.language.isEmpty {
                    Text("\(self.store.transcript.languageFlag) \(self.store.transcript.language.uppercased())")
                }
                if self.store.transcript.speakerCount > 0 {
                    Label("\(self.store.transcript.speakerCount)", systemImage: "person.2")
                }
                if let model = self.store.modelDisplayName {
                    Label(model, systemImage: "cpu")
                }
                if let inviteeCount = self.store.calendarContext?.inviteeCount, inviteeCount > 0 {
                    Label("\(inviteeCount) invited", systemImage: "person.crop.circle")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if self.store.transcript.success, !self.store.isDraft {
                self.recordingClassificationControls
            }

            self.actionBar

            if self.store.isDraft {
                Label(
                    "Live draft — the transcript updates as the meeting continues. Your title and notes are stored separately and will not be overwritten.",
                    systemImage: "bolt.fill"
                )
                .font(.caption)
                .foregroundStyle(.orange)
            }

            if let context = self.store.calendarContext {
                self.calendarCard(context)
            }

            if let error = self.store.transcript.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(self.store.transcript.success ? .orange : .red)
                    .lineLimit(2)
            }

            if let loadError = self.store.loadError, !self.store.segments.isEmpty {
                Label(loadError, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if let noteError = self.store.noteSaveError {
                Label(noteError, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if let generationError = self.store.meetingNotesGenerationError {
                Label(generationError, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if let classificationError = self.store.recordingClassificationError {
                Label(classificationError, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if let workflowStatus = self.store.recordingWorkflowStatus {
                Label(workflowStatus, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var recordingClassificationControls: some View {
        let classification = self.store.recordingClassification
        return HStack(spacing: 8) {
            Menu {
                Picker("Privacy", selection: Binding(
                    get: { self.store.recordingClassification?.privacy ?? .uncertain },
                    set: { privacy in
                        self.store.setRecordingClassification(
                            privacy: privacy,
                            kind: self.store.recordingClassification?.kind ?? .other
                        )
                    }
                )) {
                    ForEach(RecordingPrivacy.allCases) { privacy in
                        Text(privacy.displayName).tag(privacy)
                    }
                }
                Picker("Type", selection: Binding(
                    get: { self.store.recordingClassification?.kind ?? .other },
                    set: { kind in
                        self.store.setRecordingClassification(
                            privacy: self.store.recordingClassification?.privacy ?? .uncertain,
                            kind: kind
                        )
                    }
                )) {
                    ForEach(RecordingKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                if let title = classification?.title, !title.isEmpty, title != self.store.title {
                    Divider()
                    Button("Use Suggested Title: \(title)") {
                        self.store.setTitle(title)
                        self.store.saveNoteNow()
                    }
                }
            } label: {
                Label(
                    classification.map { "\($0.privacy.displayName) · \($0.kind.displayName)" }
                        ?? "Unclassified",
                    systemImage: "tag"
                )
            }
            .help("Set the recording’s privacy and type")

            if store.localOnly {
                Label("Local only", systemImage: "lock.fill").foregroundStyle(.secondary)
            } else {
            Button {
                self.isLunaConfirmationPresented = true
            } label: {
                Label("Classify with Luna", systemImage: "sparkles")
            }
            .disabled(self.store.isClassifyingRecording || !self.store.canGenerateMeetingNotes)
            .alert("Classify with Luna?", isPresented: self.$isLunaConfirmationPresented) {
                Button("Classify") { self.store.classifyRecording() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("WhisperBar sends the final transcript and any matched calendar title to your configured Codex provider to suggest a title and classification.")
            }

            Button {
                self.isRuleConfirmationPresented = true
            } label: {
                Label("Rules & Receipts…", systemImage: "arrow.triangle.branch")
            }
            .sheet(isPresented: self.$isRuleConfirmationPresented) {
                RecordingRulePreview(store: store)
            }
            }

            if self.store.isClassifyingRecording {
                ProgressView().controlSize(.small)
            }
        }
        .disabled(self.store.isClassifyingRecording)
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func calendarCard(_ context: CalendarMeetingContext) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 12) {
                Label(
                    context.startDate.formatted(date: .abbreviated, time: .shortened),
                    systemImage: "calendar"
                )
                Label(context.calendarName, systemImage: "calendar.badge.checkmark")
                if let meetingURL = context.meetingURL {
                    Link(destination: meetingURL) {
                        Label("Join link", systemImage: "video")
                    }
                }
                if let location = context.location, !location.isEmpty {
                    Label(location, systemImage: "mappin.and.ellipse")
                        .lineLimit(1)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            let invitees = context.participants.filter { !$0.isCurrentUser }
            if context.organizer != nil || !invitees.isEmpty {
                Text(Self.participantSummary(context: context, invitees: invitees))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.blue.opacity(0.08))
        )
    }

    private static func participantSummary(
        context: CalendarMeetingContext,
        invitees: [CalendarParticipant]
    ) -> String {
        var parts: [String] = []
        if let organizer = context.organizer {
            parts.append("Organizer: \(organizer.displayName)")
        }
        if !invitees.isEmpty {
            parts.append("Invitees: \(invitees.map(\.displayName).joined(separator: ", "))")
        }
        return parts.joined(separator: " · ")
    }

    private var phaseBadge: some View {
        let (label, color): (String, Color) = if !self.store.transcript.success {
            ("FAILED", .red)
        } else if self.store.isDraft {
            ("LIVE DRAFT", .orange)
        } else {
            ("FINAL", .green)
        }
        return Text(label)
            .font(.caption.weight(.bold))
            .foregroundStyle(color)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Capsule().fill(color.opacity(0.12)))
    }

    private var actionBar: some View {
        HStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                self.actionButtons
                self.actionButtons.labelStyle(.iconOnly)
            }

            if let confirmation = self.copyConfirmation {
                Label(confirmation, systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
                    .transition(.opacity)
            } else if let editStatus = self.store.editStatus {
                Label(editStatus, systemImage: "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Toggle(isOn: self.$isNotesVisible.animation(.easeInOut(duration: 0.15))) {
                Label("Notes", systemImage: "sidebar.trailing")
            }
            .toggleStyle(.button)
            .help("Show or hide the notes panel")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private var actionButtons: some View {
        HStack(spacing: 8) {
            Button {
                self.copy(self.store.plainTextTranscript, confirmation: "Transcript copied")
            } label: {
                Label("Copy Transcript", systemImage: "doc.on.doc")
            }
            .disabled(self.store.plainTextTranscript.isEmpty)
            .help("Copy the plain transcript text")

            Menu {
                Toggle("Include Timestamps", isOn: self.$markdownIncludesTimestamps)
                Toggle("Include Speaker Names", isOn: self.$markdownIncludesSpeakers)
            } label: {
                Label("Copy as Markdown", systemImage: "doc.richtext")
            } primaryAction: {
                self.copy(
                    self.store.combinedMarkdown(options: self.markdownOptions),
                    confirmation: "Note + transcript copied"
                )
            }
            .fixedSize()
            .disabled(self.store.segments.isEmpty)
            .help("Copy the meeting details, notes, and transcript as Markdown")

            if self.store.transcript.speakerCount > 0 || !self.store.orderedSpeakers.isEmpty {
                Button {
                    SpeakerReviewWindowManager.shared.open(transcript: self.store.transcript)
                } label: {
                    Label("Review Speakers", systemImage: "person.wave.2")
                }
                .help("Name the speakers in this transcript")
            }

            Menu {
                ForEach(MeetingNotesLanguage.allCases) { language in
                    Button("Generate in \(language.displayName)") {
                        self.generateMeetingNotes(language: language)
                    }
                }
                Divider()
                ForEach((try? NoteWorkflows.load().workflows) ?? []) { workflow in
                    Menu(workflow.name) {
                        ForEach(MeetingNotesLanguage.allCases) { language in
                            Button("Generate in \(language.displayName)") {
                                isNotesVisible = true
                                store.generateMeetingNotes(language: language, workflowID: workflow.id)
                            }
                        }
                    }
                }
            } label: {
                if self.store.isGeneratingMeetingNotes {
                    HStack(spacing: 5) {
                        ProgressView()
                            .controlSize(.mini)
                        Text("Generating Notes…")
                    }
                } else {
                    Label(
                        self.store.generatedMeetingNotes.isEmpty
                            ? "Generate Notes"
                            : "Regenerate Notes",
                        systemImage: "sparkles"
                    )
                }
            } primaryAction: {
                self.generateMeetingNotes(language: self.store.defaultMeetingNotesLanguage)
            }
            .fixedSize()
            .disabled(!self.store.canGenerateMeetingNotes || self.store.isGeneratingMeetingNotes)
            .help("Turn the transcript into structured meeting notes")

            Button {
                self.store.saveNoteNow()
                self.isGoogleDocsExportPresented = true
            } label: {
                Label("Google Docs…", systemImage: "doc.badge.plus")
            }
            .disabled(store.localOnly || self.store.generatedMeetingNotes.isEmpty)
            .help("Create and optionally share a Google Docs version of the generated notes")

            ObsidianPublishButton(store: store)

            Button {
                self.store.saveNoteNow()
                self.onReprocess(self.store.transcript)
            } label: {
                Label("Reprocess…", systemImage: "arrow.clockwise")
            }
            .help("Transcribe this recording again with another model or language")

            Button {
                self.store.saveNoteNow()
            } label: {
                Label("Save", systemImage: "square.and.arrow.down")
                    .labelStyle(.iconOnly)
            }
            .help("Save the title and notes now (⌘S)")

            Menu {
                Button("Show Transcript in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting(
                        [URL(fileURLWithPath: self.store.transcript.transcriptPath)]
                    )
                }
                Button("Show Meeting Note in Finder") {
                    self.store.saveNoteNow()
                    NSWorkspace.shared.activateFileViewerSelecting([self.store.noteMarkdownURL])
                }
            } label: {
                Label("Show in Finder", systemImage: "folder")
            } primaryAction: {
                NSWorkspace.shared.activateFileViewerSelecting(
                    [URL(fileURLWithPath: self.store.transcript.transcriptPath)]
                )
            }
            .fixedSize()
            .help("Reveal the transcript or the meeting note in Finder")
        }
    }

    // MARK: Transcript pane

    @ViewBuilder
    private var transcriptPane: some View {
        if self.store.segments.isEmpty {
            self.transcriptFallback
        } else {
            VStack(spacing: 0) {
                self.searchBar

                ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(self.visibleSegments) { segment in
                            TranscriptSegmentRow(
                                segment: segment,
                                isHighlighted: player.playing
                                    ? player.position >= segment.start && player.position < segment.end
                                    : jump == segment.id,
                                onPlay: store.audioURL == nil || store.isDraft ? nil : { player.play(from: segment.start) },
                                speakerColor: segment.speaker.map { speaker in
                                    SpeakerPalette.color(
                                        at: self.store.colorIndex(forSpeaker: speaker)
                                    )
                                },
                                isEditable: self.store.canEditSegments,
                                isEditing: self.editingSegmentID == segment.id,
                                editingText: self.$editingText,
                                onBeginEditing: { self.beginEditing(segment) },
                                onCommit: { remember in self.commitEdit(segment, remember: remember) },
                                onCancel: { self.cancelEdit() }
                            )
                            .id(segment.id)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
                }
                .onChange(of: jumpRevision) { if let jump { reader.scrollTo(jump, anchor: .center) } }
                .task(id: source) {
                    if let source {
                        await Task.yield()
                        seek(source.seconds)
                    }
                }
                }
            }
        }
    }

    @ViewBuilder
    private var transcriptFallback: some View {
        if !self.store.transcript.success {
            ContentUnavailableView(
                "Transcription Failed",
                systemImage: "exclamationmark.triangle",
                description: Text(self.store.transcript.error ?? "This recording could not be transcribed.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if self.store.isDraft, !self.store.hasTranscript {
            ContentUnavailableView(
                "Listening for Speech",
                systemImage: "waveform",
                description: Text("Keep writing notes. The first live transcript excerpts will appear automatically.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !self.store.plainTextTranscript.isEmpty {
            ScrollView {
                Text(self.store.plainTextTranscript)
                    .font(.body)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
        } else {
            ContentUnavailableView(
                "No Transcript Content",
                systemImage: "doc.questionmark",
                description: Text(self.store.loadError ?? "The transcript files could not be found on disk.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search this transcript…", text: self.$searchQuery)
                .textFieldStyle(.plain)
            if !self.searchQuery.isEmpty {
                Button {
                    self.searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            Text(
                self.searchQuery.isEmpty
                    ? "\(self.store.segments.count) segments"
                    : "\(self.visibleSegments.count) of \(self.store.segments.count)"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .textBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.primary.opacity(0.1))
        )
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    // MARK: Notes pane

    private var notesPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(store.generatedWorkflowName.map { "\($0) Notes" } ?? "Generated Notes", systemImage: "sparkles")
                    .font(.headline).lineLimit(1)
                Spacer()
                if let language = self.store.generatedMeetingNotesLanguage {
                    Text(language.localizedDisplayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if store.localOnly {
                Label("Local only · write your own notes below", systemImage: "lock")
                    .foregroundStyle(.secondary)
            } else if self.store.isGeneratingMeetingNotes {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Codex is turning the transcript into structured notes…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 130)
            } else if self.store.generatedMeetingNotes.isEmpty {
                ContentUnavailableView {
                    Label("No Generated Notes", systemImage: "sparkles")
                } description: {
                    Text(
                        self.store.isDraft
                            ? "Notes can be generated after the final transcript is ready."
                            : "Use Generate Notes above. The transcript language is selected by default."
                    )
                }
                .frame(maxWidth: .infinity, minHeight: 130)
            } else {
                ScrollView {
                    let current = store.citationsCurrent
                    if !current, store.generatedFingerprint != nil {
                        Text("Transcript changed. Regenerate notes to refresh references.").font(.caption).foregroundStyle(.orange)
                    }
                    MeetingNotesMarkdownView(markdown: current
                        ? NoteCitation.linkify(store.generatedMeetingNotes) : store.generatedMeetingNotes)
                        .environment(\.openURL, OpenURLAction { url in
                            guard url.scheme == "whisperbar-source" else { return .systemAction }
                            guard current, let segment = NoteCitation.segment(for: url, in: store.segments) else { return .discarded }
                            searchQuery = ""
                            jump = segment.id
                            jumpRevision += 1
                            if store.audioURL != nil { player.play(from: segment.start) }
                            return .handled
                        })
                        .padding(.vertical, 4)
                }
                .frame(minHeight: 130)
            }

            if let export = self.store.latestGoogleDocsExport {
                Link(destination: export.documentURL) {
                    Label("Open Google Docs version", systemImage: "arrow.up.right.square")
                }
                .font(.caption)
            }

            Divider()

            HStack {
                Label("My Notes", systemImage: "square.and.pencil")
                    .font(.headline)
                Spacer()
                Text(self.noteSaveStatus)
                    .font(.caption)
                    .foregroundStyle(self.store.noteSaveError == nil ? Color.secondary : Color.orange)
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: Binding(
                    get: { self.store.notes },
                    set: { self.store.setNotes($0) }
                ))
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(7)

                if self.store.notes.isEmpty {
                    Text("Decisions, questions, action items, links…")
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 15)
                        .allowsHitTesting(false)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.primary.opacity(0.1))
            )
            .frame(minHeight: 130)

            Text("Saved as Markdown beside your transcripts")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(16)
    }

    private var noteSaveStatus: String {
        if self.store.noteSaveError != nil { return "Not saved" }
        if self.store.isSavingNote { return "Saving…" }
        if self.store.lastSavedAt != nil { return "Saved" }
        return "Ready"
    }

    // MARK: Actions

    private func seek(_ seconds: Double) {
        searchQuery = ""
        jump = (store.segments.last { $0.start <= seconds } ?? store.segments.first)?.id
        jumpRevision += 1
        player.seek(seconds)
    }

    private func beginEditing(_ segment: EditableTranscriptSegment) {
        self.editingSegmentID = segment.id
        self.editingText = segment.text
    }

    private func commitEdit(_ segment: EditableTranscriptSegment, remember: Bool) {
        do {
            try self.store.updateSegment(id: segment.id, text: self.editingText)
            if remember, let rule = VocabularyRule.difference(segment.text, editingText) {
                Personalization.shared.add(rule)
                errorMessage = Personalization.shared.failure
            }
            self.cancelEdit()
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    private func cancelEdit() {
        self.editingSegmentID = nil
        self.editingText = ""
    }

    private func generateMeetingNotes(language: MeetingNotesLanguage) {
        self.isNotesVisible = true
        self.store.generateMeetingNotes(language: language)
    }

    private func copy(_ content: String, confirmation: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(content, forType: .string)
        withAnimation { self.copyConfirmation = confirmation }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            withAnimation { self.copyConfirmation = nil }
        }
    }
}

@MainActor
private struct TranscriptSegmentRow: View {
    let segment: EditableTranscriptSegment
    let isHighlighted: Bool
    let onPlay: (() -> Void)?
    let speakerColor: Color?
    let isEditable: Bool
    let isEditing: Bool
    @Binding var editingText: String
    let onBeginEditing: () -> Void
    let onCommit: (Bool) -> Void
    let onCancel: () -> Void

    @State private var isHovered = false
    @State private var remember = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button(self.segment.timestamp) { onPlay?() }
                .buttonStyle(.plain)
                .disabled(onPlay == nil)
                .help(onPlay == nil ? "Audio unavailable" : "Play from this line")
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 52, alignment: .trailing)
                .padding(.top, 3)

            VStack(alignment: .leading, spacing: 5) {
                if let speaker = self.segment.speaker, let color = self.speakerColor {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(color)
                            .frame(width: 7, height: 7)
                        Text(speaker)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(color)
                    }
                }

                if self.isEditing {
                    self.editor
                } else {
                    Text(self.segment.text)
                        .font(.body)
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onTapGesture(count: 2) {
                            if self.isEditable { self.onBeginEditing() }
                        }
                }
            }

            if self.isEditable, self.isHovered, !self.isEditing {
                Button {
                    self.onBeginEditing()
                } label: {
                    Image(systemName: "pencil")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Edit this text (or double-click it)")
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(nsColor: .textBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(
                    self.isEditing || isHighlighted
                        ? Color.accentColor.opacity(0.55)
                        : Color.primary.opacity(0.08)
                )
        )
        .onHover { self.isHovered = $0 }
    }

    private var editor: some View {
        VStack(alignment: .trailing, spacing: 8) {
            TextEditor(text: self.$editingText)
                .font(.body)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 56)
                .padding(5)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color(nsColor: .windowBackgroundColor))
                )

            if let rule = VocabularyRule.difference(segment.text, editingText) {
                Toggle("Remember for all recordings: \(rule.heard) → \(rule.replacement)", isOn: $remember)
                    .font(.caption).onDisappear { remember = false }
            }
            HStack(spacing: 8) {
                Text("Saves to TXT, SRT, VTT, and TSV too")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Cancel", action: self.onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save") { self.onCommit(remember) }
                    .keyboardShortcut(.return, modifiers: [.command])
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        self.editingText
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                            .isEmpty
                    )
            }
            .controlSize(.small)
        }
    }
}
