import SwiftUI

@MainActor
final class CapturePanel {
    static let shared = CapturePanel()
    private var panel: NSPanel?

    func show(recorder: MeetingAudioRecorder, stop: @escaping () -> Void) {
        hide()
        guard UserDefaults.standard.object(forKey: "capture.showPanel") as? Bool ?? true else { return }
        let content = CaptureIndicator(recorder: recorder, stop: stop)
        let window = NSPanel(contentRect: .zero, styleMask: [.titled, .nonactivatingPanel, .utilityWindow],
                             backing: .buffered, defer: false)
        window.title = "WhisperBar"
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isMovableByWindowBackground = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.contentViewController = NSHostingController(rootView: content)
        window.setContentSize(NSSize(width: 315, height: 128))
        if let screen = NSScreen.main?.visibleFrame {
            window.setFrameTopLeftPoint(NSPoint(x: screen.maxX - 335, y: screen.maxY - 20))
        }
        window.setFrameAutosaveName("CaptureIndicator")
        window.orderFrontRegardless()
        panel = window
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }
}

struct CaptureButtons: View {
    @ObservedObject var recorder: MeetingAudioRecorder

    var body: some View {
        let paused = recorder.timeline.pausedAt != nil
        HStack {
            Button { recorder.togglePause() } label: {
                Label(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill")
            }
            Button { recorder.bookmark() } label: {
                Label("Mark (\(recorder.bookmarkCount))", systemImage: "bookmark.fill")
            }.disabled(paused).help("Bookmark this point in the transcript")
        }
    }
}

private struct CaptureIndicator: View {
    @ObservedObject var recorder: MeetingAudioRecorder
    let stop: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                let paused = recorder.timeline.pausedAt != nil
                Circle().fill(paused ? Color.orange : .red).frame(width: 8, height: 8)
                Text(paused ? "Paused" : recorder.currentTarget?.displayName ?? "Recording").lineLimit(1)
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(Duration.seconds(recorder.timeline.elapsed(at: context.date)).formatted(.time(pattern: .hourMinuteSecond)))
                        .monospacedDigit()
                }
            }
            MeetingAudioLevelMeters(levels: recorder.audioLevels,
                                    systemAudioLabel: recorder.currentTarget?.includesSystemAudio == true ? "System" : nil)
            if let warning = recorder.healthWarning { Text(warning).font(.caption).foregroundStyle(.orange).lineLimit(2) }
            HStack {
                CaptureButtons(recorder: recorder)
                Spacer()
                Button("Stop", action: stop).buttonStyle(.borderedProminent).tint(.red)
            }
        }.padding(12).frame(width: 315)
    }
}
