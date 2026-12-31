import SwiftUI

struct AskRecordingsView: View {
    let transcripts: [Transcript]
    @ObservedObject var selection: TranscriptLibrarySelection
    @State private var question = ""
    @State private var scope = RecordingPrivacy.work
    @State private var search = RecordingSearch()
    @State private var hits: [RecordingPassage] = []
    @State private var answer: RecordingAnswer?
    @State private var task: Task<Void, Never>?
    @State private var failed: String?
    @State private var searched = false
    @State private var confirming = false
    @State private var semantic = false
    @State private var available = false
    @State private var status = ""
    @State private var request = UUID()

    private var sendable: [RecordingPassage] { hits.filter(\.canSend) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Ask your recordings").font(.title2.bold())
                Spacer()
                Picker("Scope", selection: $scope) {
                    Text("Work").tag(RecordingPrivacy.work)
                    Text("Private").tag(RecordingPrivacy.private)
                }.pickerStyle(.segmented).fixedSize()
            }
            HStack {
                TextField("What did we decide about…", text: $question).textFieldStyle(.roundedBorder)
                    .onSubmit { find() }
                Button("Search locally", action: find).disabled(task != nil || question.isEmpty)
                if task != nil { ProgressView().controlSize(.small); Button("Cancel", action: reset) }
            }
            HStack {
                Toggle("Include semantic matches · Swedish + English", isOn: $semantic)
                    .disabled(!available || task != nil)
                if !available {
                    Button("Download Apple language model…") { download() }.disabled(task != nil)
                }
                if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
            }
            Text("Searches final transcripts in one scope. Unclassified recordings are excluded. Local-only results stay on this Mac.")
                .foregroundStyle(.secondary)
            if let failed { Text(failed).foregroundStyle(.red) }
            if let answer {
                Text(answer.answer).textSelection(.enabled)
                HStack {
                    ForEach(Array(Set(answer.sources)).sorted(), id: \.self) { number in
                        if sendable.indices.contains(number - 1) {
                            Button("Source \(number)") { open(sendable[number - 1]) }
                        }
                    }
                }
            } else if !sendable.isEmpty {
                Button("Ask Luna about \(sendable.count) shareable excerpts…") { confirming = true }
                    .disabled(task != nil)
            }
            if searched && hits.isEmpty {
                ContentUnavailableView.search(text: question)
            } else {
                List(hits) { hit in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            let time = hit.start.map { Duration.seconds($0).formatted(.time(pattern: .minuteSecond)) } ?? ""
                            Button("\(hit.transcript.displayName)  \(time)") { open(hit) }.buttonStyle(.link)
                            if !hit.canSend { Label("Local result", systemImage: "lock").font(.caption) }
                        }
                        Text(hit.text).textSelection(.enabled)
                    }.padding(.vertical, 6)
                }
            }
        }.padding(24)
        .task {
            available = await search.modelAvailable()
            semantic = available
        }
        .onChange(of: semantic) { reset() }
        .onChange(of: scope) { question = ""; reset() }
        .onChange(of: question) { reset() }
        .onDisappear { reset() }
        .confirmationDialog("Send this question and \(sendable.count) \(scope.displayName) excerpts to your configured Codex provider?",
                            isPresented: $confirming, titleVisibility: .visible) {
            Button("Send to Luna") { synthesize() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func open(_ hit: RecordingPassage) { selection.focus(transcriptID: hit.transcript.id, at: hit.start) }

    private func reset() {
        request = UUID()
        status = ""
        task?.cancel()
        task = nil
        answer = nil
        searched = false
        failed = nil
        hits = []
    }

    private func download() {
        reset()
        status = "Downloading model…"
        task = Task {
            defer { if !Task.isCancelled { task = nil; status = "" } }
            do {
                try await search.downloadModel()
                try Task.checkCancellation()
                available = true
                semantic = true
            } catch { if !Task.isCancelled { failed = error.localizedDescription } }
        }
    }

    private func find() {
        reset()
        let id = request
        task = Task {
            defer { if !Task.isCancelled { task = nil; status = "" } }
            do {
                let results: [RecordingPassage]
                if semantic {
                    results = try await search.semanticSearch(question, scope: scope, transcripts: transcripts) { done, total in
                        Task { @MainActor in
                            if request == id, task != nil { status = "Searching \(done) of \(total) recordings…" }
                        }
                    }
                } else {
                    results = try await search.search(question, scope: scope, transcripts: transcripts)
                }
                guard !Task.isCancelled else { return }
                hits = results
                searched = true
            } catch { if !Task.isCancelled { failed = error.localizedDescription } }
        }
    }

    private func synthesize() {
        task = Task {
            defer { if !Task.isCancelled { task = nil } }
            do {
                let result = try await RecordingAnswer.generate(question: question, scope: scope, passages: sendable)
                if !Task.isCancelled { answer = result }
            } catch { if !Task.isCancelled { failed = error.localizedDescription } }
        }
    }
}
