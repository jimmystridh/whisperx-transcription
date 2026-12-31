import SwiftUI

struct ProcessingDashboard: View {
    @ObservedObject var pipeline: TranscriptionPipeline
    @ObservedObject var selection: TranscriptLibrarySelection

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Processing").font(.title2.bold())
                Spacer()
                Text("\(pipeline.queueCount) waiting").foregroundStyle(.secondary)
                AddFilesButton()
            }.padding(.horizontal).padding(.top)
            if let error = pipeline.journalError {
                Text(error).foregroundStyle(.red).padding(.horizontal)
                Button("Retry Queue Recovery") { pipeline.resumeQueue() }.padding(.horizontal)
            }
            if pipeline.jobs.isEmpty {
                ContentUnavailableView("No transcription jobs", systemImage: "waveform",
                    description: Text("Record or import audio to see processing progress here."))
            } else {
                List {
                    group("In progress", pipeline.jobs.filter { $0.state == .running })
                    group("Waiting", pipeline.jobs.filter { $0.state == .waiting })
                    group("Needs attention", pipeline.jobs.filter(\.retryable).reversed())
                    group("Recently finished", pipeline.jobs.filter { $0.state == .completed }.reversed())
                }
            }
        }
    }

    @ViewBuilder private func group(_ title: String, _ jobs: [ProcessingJob]) -> some View {
        if !jobs.isEmpty {
            Section(title) {
                ForEach(jobs) { job in
                    HStack(spacing: 14) {
                        Image(systemName: job.preservesSource ? "arrow.clockwise" : "waveform").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(job.originalFilename ?? job.sourceURL.lastPathComponent).font(.headline).lineLimit(1)
                            Text("\(job.state.rawValue.capitalized) · \(job.settings.language.displayName) · \(job.settings.automaticModelSelection ? "Automatic model" : job.settings.modelName) · \(job.updated.formatted())")
                                .font(.caption).foregroundStyle(.secondary)
                            if job.state == .running, let progress = pipeline.progress {
                                ProgressView(value: progress.percent, total: 100)
                                Text(progress.detail).font(.callout)
                            } else if !job.detail.isEmpty {
                                Text(job.detail).font(.callout).textSelection(.enabled)
                            }
                        }
                        Spacer()
                        if job.state.active { Button("Cancel") { pipeline.cancel(job.id) } }
                        else if job.retryable { Button("Retry") { pipeline.retry(job.id) } }
                        else if let id = job.historyID { Button("Open") { selection.focus(transcriptID: id) } }
                    }.padding(.vertical, 6)
                }
            }
        }
    }
}
