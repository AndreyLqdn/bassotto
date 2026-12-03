import AppKit
import SwiftUI

/// What's going on, in an Apple popover above the pill under the dog: the timer (with its
/// settings), then today's one thing and thoughts, then Focus mode.
@MainActor
final class StatusPopover: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private let app: AppDelegate
    /// Closes the popover on a click in another app (we're not the active app, so .transient
    /// alone wouldn't notice).
    private var outsideClicks: Any?

    init(app: AppDelegate) {
        self.app = app
        super.init()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
    }

    func toggle(from anchor: NSView) {
        if popover.isShown { popover.performClose(nil); return }
        popover.contentViewController = NSHostingController(rootView: StatusView(
            focus: app.focus, settings: app.settings, oneThing: app.oneThing, companion: app.companion,
            close: { [weak self] in self?.popover.performClose(nil) },
            fullScreen: { [weak self] in
                self?.popover.performClose(nil)
                self?.app.focusScreen.show(byHand: true)
            }))
        // No app activation here: activating brings every Bassotto window forward, so a dashboard
        // left open behind her apps jumped in front. The popover works without it; only the
        // thought field activates the app, when she clicks into it to type.
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.popover.performClose(nil) }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
    }
}

private struct StatusView: View {
    let focus: FocusTimer
    @Bindable var settings: AppSettings
    let oneThing: OneThingStore
    let companion: Companion
    let close: () -> Void
    let fullScreen: () -> Void

    @State private var newThought = ""
    @State private var showSettings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            timer
            if oneThing.task != nil || !oneThing.thoughts.isEmpty {
                Divider()
                oneThingSection
            }
            Divider()
            focusMode
        }
        .padding(16)
        .frame(width: 300)
        // Still glass, just a touch more frosted than the bare popover so it reads over anything.
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.45))
    }

    // MARK: Timer

    private var timer: some View {
        VStack(spacing: 12) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let total = focus.isRunning ? max(focus.duration, 1) : TimeInterval(settings.focusMinutes * 60)
                let left = focus.isRunning ? focus.remaining : total
                HStack(spacing: 16) {
                    ZStack {
                        Circle().stroke(.quaternary, lineWidth: 7)
                        Circle()
                            .trim(from: 0, to: left / total)
                            .stroke(focus.mode == .rest && focus.isRunning ? Color.teal : Color.orange,
                                    style: StrokeStyle(lineWidth: 7, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(.linear(duration: 1), value: left)
                        Image(systemName: focus.isRunning && focus.mode == .rest ? "cup.and.saucer.fill" : "timer")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.clock(left))
                            .font(.system(size: 34, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        Text(focus.isRunning ? (focus.mode == .focus ? "Focusing" : "On a break") : "Ready to focus")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .overlay(alignment: .topTrailing) {
                    if focus.isRunning {
                        Button(action: fullScreen) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .buttonStyle(.borderless)
                        .help("Full screen")
                    }
                }
            }

            HStack(spacing: 8) {
                if focus.isRunning {
                    if focus.mode == .rest, focus.session != nil {
                        Button("Skip break") { focus.skipBreak() }.buttonStyle(.bordered)
                    }
                    Button(focus.session != nil ? "End" : "Stop", role: .destructive) { focus.stop() }
                        .buttonStyle(.bordered)
                    Button("+5 min") { focus.extend(minutes: 5) }
                        .buttonStyle(.bordered)
                } else {
                    Button { settings.startFocus(on: focus) } label: {
                        Label(settings.sessionMinutes > settings.focusMinutes
                              ? "Start \(Companion.hours(settings.sessionMinutes))" : "Start focus",
                              systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    Button("Break") { focus.start(minutes: settings.breakMinutes, mode: .rest) }
                        .buttonStyle(.bordered)
                }
                Spacer(minLength: 0)
                Button { withAnimation(.snappy) { showSettings.toggle() } } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .buttonStyle(.borderless)
                .help("Timer settings")
            }
            .controlSize(.regular)

            if showSettings {
                VStack(spacing: 6) {
                    Picker("Session", selection: $settings.sessionMinutes) {
                        ForEach([0, 60, 120, 180, 240], id: \.self) { m in
                            Text(m == 0 ? "One round" : Companion.hours(m)).tag(m)
                        }
                    }
                    Stepper(value: $settings.focusMinutes, in: 5...120, step: 5) {
                        LabeledContent("Focus", value: "\(settings.focusMinutes) min")
                    }
                    Stepper(value: $settings.breakMinutes, in: 1...30) {
                        LabeledContent("Break", value: "\(settings.breakMinutes) min")
                    }
                    Toggle("Sounds", isOn: $settings.soundsOn)
                    LabeledContent("Today", value: "\(Int(focus.focusedSecondsToday / 60)) min · \(focus.completedToday) rounds")
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
                .padding(10)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    // MARK: One thing and thoughts

    private var oneThingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let task = oneThing.task {
                Text("ONE THING").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Button { withAnimation(.snappy) { oneThing.toggleTask() } } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: oneThing.taskDone ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(oneThing.taskDone ? Color.green : Color.secondary)
                        Text(task)
                            .font(.body.weight(.medium))
                            .strikethrough(oneThing.taskDone, color: .secondary)
                            .foregroundStyle(oneThing.taskDone ? .secondary : .primary)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            let open = oneThing.thoughts.filter { !$0.done }.suffix(4)
            if !open.isEmpty {
                Text("THOUGHTS").font(.caption2.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
                ForEach(Array(open)) { thought in
                    Button { oneThing.toggle(thought) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "circle").font(.caption).foregroundStyle(.tertiary)
                            Text(thought.text).font(.callout).lineLimit(2)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            TextField("Add a thought…", text: $newThought)
                .textFieldStyle(.roundedBorder)
                .simultaneousGesture(TapGesture().onEnded { NSApp.activateIgnoringOtherApps() })
                .onSubmit {
                    oneThing.addThought(newThought)
                    newThought = ""
                }
        }
    }

    // MARK: Focus mode

    private var focusMode: some View {
        HStack {
            Image(systemName: "moon.fill").foregroundStyle(.indigo)
            VStack(alignment: .leading, spacing: 1) {
                Text("Focus mode").font(.callout.weight(.medium))
                Text(companion.focusModeOn
                     ? "Quiet until \((companion.quietUntil ?? .now).formatted(date: .omitted, time: .shortened))"
                     : "No sounds or reminders for a while")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if companion.focusModeOn {
                Button("End") { companion.setFocusMode(minutes: nil) }.buttonStyle(.bordered).controlSize(.small)
            } else {
                Menu("Turn on") {
                    Button("For 30 minutes") { companion.setFocusMode(minutes: 30) }
                    Button("For 1 hour") { companion.setFocusMode(minutes: 60) }
                    Button("For 2 hours") { companion.setFocusMode(minutes: 120) }
                }
                .menuStyle(.borderedButton)
                .controlSize(.small)
                .fixedSize()
            }
        }
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded(.up))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
