import AppKit
import SwiftUI

@MainActor
struct MeetingNagView: View {
    let event: UpcomingCalendarEvent
    let onJoin: (URL) -> Void
    let onDismiss: () -> Void
    let onSnooze: (TimeInterval) -> Void
    let onSnoozeUntilEvent: () -> Void

    var body: some View {
        ZStack {
            MeetingNagBackdrop()
            Color.black.opacity(0.35)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer(minLength: 40)

                self.titleBlock

                Spacer(minLength: 30)

                self.primaryActions

                Spacer(minLength: 30)

                self.snoozeSection
                    .padding(.bottom, 56)
            }
            .padding(.horizontal, 60)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preferredColorScheme(.dark)
        .ignoresSafeArea()
    }

    private var titleBlock: some View {
        VStack(spacing: 14) {
            HStack(alignment: .center, spacing: 20) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(self.calendarColor)
                    .frame(width: 9, height: 58)
                Text(self.event.title)
                    .font(.system(size: 58, weight: .bold))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.5)
            }

            Text(
                (self.event.startDate ..< self.event.endDate)
                    .formatted(date: .omitted, time: .shortened)
            )
            .font(.system(size: 36, weight: .regular))
            .foregroundStyle(.primary.opacity(0.95))

            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(self.countdown(now: context.date))
                    .font(.system(size: 22))
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 8)
        }
    }

    private var primaryActions: some View {
        VStack(spacing: 14) {
            if let url = self.event.meetingURL {
                Button {
                    self.onJoin(url)
                } label: {
                    Label("Join", systemImage: "video.fill")
                        .font(.title3.weight(.medium))
                        .frame(width: 320)
                        .padding(.vertical, 7)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .keyboardShortcut(.defaultAction)
            }

            Button("Review previous meeting & open actions") {
                self.onDismiss()
                TranscriptLibraryWindowManager.shared.openWorkspace(.meetings, prep: event)
            }.buttonStyle(.borderless)

            Button {
                self.onDismiss()
            } label: {
                Text("OK")
                    .font(.title3)
                    .frame(width: 320)
                    .padding(.vertical, 7)
            }
            .buttonStyle(.bordered)
            .keyboardShortcut(.cancelAction)
        }
        .controlSize(.large)
    }

    private var snoozeSection: some View {
        VStack(spacing: 14) {
            Text("Snooze")
                .font(.title3.weight(.semibold))

            TimelineView(.periodic(from: .now, by: 1)) { context in
                HStack(spacing: 18) {
                    self.snoozeButton("1 minute", interval: 60)
                    self.snoozeButton("5 minutes", interval: 5 * 60)

                    Button {
                        self.onSnoozeUntilEvent()
                    } label: {
                        Text("Until Event")
                            .frame(minWidth: 180)
                            .padding(.vertical, 5)
                    }
                    .disabled(self.event.hasStarted(at: context.date))
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
        }
    }

    private func snoozeButton(_ title: String, interval: TimeInterval) -> some View {
        Button {
            self.onSnooze(interval)
        } label: {
            Text(title)
                .frame(minWidth: 180)
                .padding(.vertical, 5)
        }
    }

    private var calendarColor: Color {
        self.event.calendarColorHex.flatMap(Color.init(hex:)) ?? .accentColor
    }

    private func countdown(now: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        let relative = formatter.localizedString(for: self.event.startDate, relativeTo: now)
        return self.event.hasStarted(at: now)
            ? "The event started \(relative)"
            : "The event will start \(relative)"
    }
}

extension Color {
    init?(hex: String) {
        var value: UInt64 = 0
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6, Scanner(string: cleaned).scanHexInt64(&value) else {
            return nil
        }
        self.init(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}

private struct MeetingNagBackdrop: NSViewRepresentable {
    func makeNSView(context _: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_: NSVisualEffectView, context _: Context) {}
}
