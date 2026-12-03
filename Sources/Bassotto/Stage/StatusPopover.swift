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
        // Never hasFullSizeContent: on the real dog it pushes the popover off to the side.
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
        // Point at the top of the dog (not the pill under him), so it sits just above him.
        var dog: NSView? = anchor
        while let view = dog, !(view is SpriteDog) { dog = view.superview }
        if let dog = dog as? SpriteDog {
            popover.show(relativeTo: dog.popoverRect, of: dog, preferredEdge: .maxY)
            snapDown(to: dog)
        } else {
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        }
        becomeFrontmost()
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.popover.performClose(nil) }
        }
    }

    /// He lives in the Dock's strip, and macOS keeps popovers out of it, so the popover lands
    /// far above him. Once it's up, slide it down so the arrow's tip sits right on his head.
    private func snapDown(to dog: SpriteDog) {
        guard let dogWindow = dog.window else { return }
        let rect = dog.popoverRect
        let tip = dogWindow.convertPoint(toScreen: dog.convert(CGPoint(x: rect.midX, y: rect.maxY), to: nil))
        let move = { [weak self] in
            guard let window = self?.popover.contentViewController?.view.window else { return }
            NSLog("Bassotto popover: window minY %.0f, dog head tip %.0f", window.frame.minY, tip.y)
            guard window.frame.minY > tip.y + 1 else { return }
            window.setFrameOrigin(CGPoint(x: window.frame.minX, y: tip.y))
        }
        move()
        // Again once the show animation has settled its frame.
        for delay in [0.0, 0.12, 0.35] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { move() } }
        }
    }

    /// The app she was in before the popover opened; it gets the front back when it closes.
    private var previousApp: NSRunningApplication?

    /// macOS draws a popover's glass light and frosted only while its app is the active one;
    /// otherwise it's the grey see-through look. So Bassotto steps in front while the popover is
    /// open, but any other Bassotto window (the dashboard) goes straight back behind her apps.
    private func becomeFrontmost() {
        let me = ProcessInfo.processInfo.processIdentifier
        let front = NSWorkspace.shared.frontmostApplication
        guard front?.processIdentifier != me else { return }
        previousApp = front
        let behind = NSApp.windows.filter {
            $0.isVisible && $0.level == .normal && $0 !== popover.contentViewController?.view.window
        }
        let topOfFront = front.flatMap { Self.topWindowNumber(of: $0.processIdentifier) }
        // Activating raises every Bassotto window. Make them invisible first, so the dashboard
        // never flashes in front; once it's back behind her apps, it reappears where it was.
        hidden = behind
        tuckBelow = topOfFront
        for window in behind { window.alphaValue = 0 }
        NotificationCenter.default.addObserver(self, selector: #selector(didActivate),
                                               name: NSApplication.didBecomeActiveNotification, object: nil)
        NSApp.activateIgnoringOtherApps()
        popover.contentViewController?.view.window?.makeKey()
        // Fallback in case the activation notice never comes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            MainActor.assumeIsolated { self?.reveal() }
        }
    }

    private var hidden: [NSWindow] = []
    private var tuckBelow: Int?

    @objc private func didActivate() {
        NotificationCenter.default.removeObserver(self, name: NSApplication.didBecomeActiveNotification, object: nil)
        tuck()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            MainActor.assumeIsolated { self?.reveal() }
        }
    }

    private func tuck() {
        for window in hidden {
            if let tuckBelow { window.order(.below, relativeTo: tuckBelow) } else { window.orderBack(nil) }
        }
    }

    private func reveal() {
        NotificationCenter.default.removeObserver(self, name: NSApplication.didBecomeActiveNotification, object: nil)
        guard !hidden.isEmpty else { return }
        tuck()
        for window in hidden { window.alphaValue = 1 }
        hidden = []
    }

    /// The front-most normal window of another app.
    private static func topWindowNumber(of pid: pid_t) -> Int? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        return list.first {
            ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
        }?[kCGWindowNumber as String] as? Int
    }

    func popoverDidClose(_ notification: Notification) {
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
        // Back to the app she was in, unless the popover handed over to the focus screen.
        let previous = previousApp
        previousApp = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, NSApp.isActive, !self.app.focusScreen.isShown,
                  let previous, !previous.isTerminated else { return }
            previous.activate()
        }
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
        // Plain system glass, so the arrow and the card are exactly the same colour.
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
            }
            .controlSize(.regular)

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
