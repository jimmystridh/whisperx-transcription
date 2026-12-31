import SwiftUI

struct NoteWorkflowEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft = NoteWorkflows()
    @State private var selection: String? = "meeting"
    @State private var failure: String?
    @State private var loaded = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack {
                    List(draft.workflows, selection: $selection) { item in
                        Text(item.name).tag(item.id)
                    }
                    HStack {
                        Button {
                            let workflow = NoteWorkflow(name: "New workflow", instructions: "")
                            draft.workflows.append(workflow)
                            selection = workflow.id
                        } label: { Image(systemName: "plus") }
                        Button {
                            draft.workflows.removeAll { $0.id == selection }
                            draft.defaults = draft.defaults.filter { $0.value != selection }
                            selection = "meeting"
                        } label: { Image(systemName: "minus") }
                            .disabled(selection == nil || NoteWorkflow.builtIns.contains { $0.id == selection })
                        Spacer()
                    }.padding()
                }.frame(width: 175)
                Divider()
                Form {
                    if let index = draft.workflows.firstIndex(where: { $0.id == selection }) {
                        Section("Workflow") {
                            TextField("Name", text: $draft.workflows[index].name)
                            Text("Editorial instructions for Codex").font(.headline)
                            TextEditor(text: $draft.workflows[index].instructions).frame(minHeight: 75)
                            Text("Markdown template").font(.headline)
                            TextEditor(text: $draft.workflows[index].template)
                                .font(.body.monospaced()).frame(minHeight: 120)
                            Text("Placeholders include their headings. Empty sections are omitted. Use {{title}}, {{summary}}, {{discussion}}, {{decisions}}, {{actions}}, {{questions}}, {{risks}}.")
                                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            if let original = NoteWorkflow.builtIns.first(where: { $0.id == selection }) {
                                Button("Restore this template") { draft.workflows[index] = original }
                            }
                        }
                    }
                    Section("Automatic defaults by type") {
                        ForEach(RecordingKind.allCases) { kind in
                            Picker(kind.displayName, selection: Binding(
                                get: { draft.defaults[kind.rawValue] },
                                set: { draft.defaults[kind.rawValue] = $0 }
                            )) {
                                Text(kind == .meeting ? "Standard meeting" : "Manual only").tag(nil as String?)
                                ForEach(draft.workflows) { Text($0.name).tag(Optional($0.id)) }
                            }
                        }
                        Text("Selecting a default enables hosted generation for that type when Automatic Meeting Notes is on. Preset overrides take precedence. Local-only recordings are never sent.").font(.caption)
                    }
                }.formStyle(.grouped)
            }
            Divider()
            HStack {
                if let failure { Text(failure).foregroundStyle(.red).lineLimit(3) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    do { try draft.save(); dismiss() }
                    catch { failure = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(!loaded)
            }.padding()
        }.frame(width: 790, height: 680)
        .onAppear {
            do { draft = try NoteWorkflows.load(); loaded = true }
            catch { failure = error.localizedDescription }
        }
    }
}
