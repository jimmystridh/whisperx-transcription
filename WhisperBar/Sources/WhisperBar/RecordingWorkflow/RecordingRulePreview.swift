import SwiftUI

extension RecordingRuleAction {
    var description: String {
        switch self {
        case .copyAudio(let directory): "Copy audio to \(directory)"
        case .copyTranscript(let directory): "Copy transcript to \(directory)"
        case .exportNotes(let directory): "Export Markdown notes to \(directory)"
        case let .runScript(executable, arguments, _):
            "Run \(executable) with the recording manifest" + (arguments.isEmpty ? "" : " and \(arguments.debugDescription)")
        }
    }
}

struct RecordingRulePreview: View {
    @ObservedObject var store: TranscriptDetailStore
    @Environment(\.dismiss) private var dismiss
    @State private var matches: [RecordingRule] = []
    @State private var error: String?
    @State private var retry: RecordingRule?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rules & Receipts").font(.title2.bold())
            Text(store.title).foregroundStyle(.secondary).lineLimit(1)
            List {
                Section("Matching actions") {
                    if let error { Text(error).foregroundStyle(.red) }
                    else if matches.isEmpty { Text("No matching rules. Check the recording’s labels and enabled rules.") }
                    ForEach(matches) { rule in
                        let status = store.ruleRuns[rule.id]
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(rule.name).fontWeight(.medium)
                                Text(rule.action.description).textSelection(.enabled)
                                if rule.requiresGeneratedNotes {
                                    Text("May send the transcript to Codex for notes.").foregroundStyle(.orange)
                                }
                            }
                            Spacer()
                            if status == .failed || status == .started {
                                Button("Retry…") { retry = rule }
                            } else {
                                Text(status == .completed ? "Delivered" : "Ready").foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 4)
                    }
                }
                Section("Delivery history") {
                    if store.receipts.isEmpty { Text("No receipts yet.").foregroundStyle(.secondary) }
                    ForEach(store.receipts.reversed()) { receipt in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(receipt.rule.name).bold()
                                Text(receipt.result.rawValue.capitalized)
                                Spacer()
                                Text(receipt.time.formatted()).foregroundStyle(.secondary)
                            }
                            if let output = receipt.output {
                                Button(output.path) { NSWorkspace.shared.activateFileViewerSelecting([output]) }
                                    .buttonStyle(.link)
                            } else { Text(receipt.rule.action.description).font(.caption) }
                            if let message = receipt.message { Text(message).foregroundStyle(.red) }
                        }.padding(.vertical, 4)
                    }
                }
            }
            if let message = store.recordingClassificationError ?? store.recordingWorkflowStatus { Text(message) }
            HStack {
                Button("Refresh", action: reload)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply Ready Actions") { store.applyRecordingRules(preview: matches) }
                    .disabled(!matches.contains { store.ruleRuns[$0.id] == nil } || !store.canGenerateMeetingNotes)
            }
        }
        .disabled(store.isClassifyingRecording)
        .overlay { if store.isClassifyingRecording { ProgressView() } }
        .padding(20).frame(width: 600, height: 480)
        .onAppear(perform: reload)
        .alert("Retry this action?", isPresented: Binding(get: { retry != nil }, set: { if !$0 { retry = nil } }),
               presenting: retry) { rule in
            Button("Retry") { store.applyRecordingRules(preview: matches, retry: rule) }
            Button("Cancel", role: .cancel) {}
        } message: { rule in
            Text("\(rule.action.description). Check for existing files or script side effects first. An interrupted action may already have run.")
        }
    }

    private func reload() {
        error = nil
        do { matches = try store.matchingRules() }
        catch { matches = []; self.error = error.localizedDescription }
    }
}
