import SwiftUI

@MainActor
struct TranscriptReprocessingView: View {
    let transcript: Transcript
    let onSubmit: (WhisperModel, TranscriptionLanguage) throws -> Void

    @State private var model: WhisperModel
    @State private var language: TranscriptionLanguage
    @State private var errorMessage: String?
    @Environment(\.dismiss) private var dismiss

    init(
        transcript: Transcript,
        defaultModel: WhisperModel,
        defaultLanguage: TranscriptionLanguage,
        onSubmit: @escaping (WhisperModel, TranscriptionLanguage) throws -> Void
    ) {
        self.transcript = transcript
        self.onSubmit = onSubmit
        _model = State(initialValue: defaultModel)
        _language = State(initialValue: defaultLanguage)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Reprocess Meeting")
                    .font(.title2.weight(.semibold))
                Text(self.transcript.displayName)
                    .font(.headline)
                    .lineLimit(2)
                Text(
                    "The transcript will be replaced in place. Its title, meeting notes, and archived recording are kept."
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 14) {
                GridRow {
                    Text("Language")
                    Picker("Language", selection: self.$language) {
                        ForEach(TranscriptionLanguage.allCases, id: \.self) { language in
                            Text(language.displayName).tag(language)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                }

                GridRow {
                    Text("Model")
                    Picker("Model", selection: self.$model) {
                        ForEach(WhisperModel.allCases, id: \.self) { model in
                            Text(model.displayName).tag(model)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                }
            }

            Text("A model that is not already installed will download before transcription starts.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    self.dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Reprocess") {
                    self.submit()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 480)
        .alert("Couldn’t Reprocess Meeting", isPresented: Binding(
            get: { self.errorMessage != nil },
            set: { if !$0 { self.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(self.errorMessage ?? "Unknown error")
        }
    }

    private func submit() {
        do {
            try self.onSubmit(self.model, self.language)
            self.dismiss()
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }
}
