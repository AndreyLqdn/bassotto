import CoreGraphics
import Foundation

/// A gentle nudge the dog can deliver.
enum Reminder: Sendable, CaseIterable, Hashable {
    case water, stretch, eyes

    /// Short bubble headline. Rotates every few minutes; always pairs with `message`.
    var title: String { variant.title }

    /// One friendly line under the title.
    var message: String { variant.message }

    /// SF Symbol name for the bubble.
    var symbol: String {
        switch self {
        case .water: "drop.fill"
        case .stretch: "figure.flexibility"
        case .eyes: "eye"
        }
    }

    /// All copy variants, as (title, message) pairs.
    var variants: [(title: String, message: String)] {
        switch self {
        case .water:
            [
                ("Sip break 💧", "A little water? He's thirsty too."),
                ("Water time 💧", "One glass for you, one bowl for me."),
                ("Hydrate, hooman 💧", "Tiny sip, big love."),
            ]
        case .stretch:
            [
                ("Stretch with me 🐾", "Up you get! Reach for the sky, then wiggle."),
                ("Long dog, long stretch", "I do it all the time. Your turn!"),
                ("Little walk? 🐾", "A few steps around the room, I'll wait."),
            ]
        case .eyes:
            [
                ("Eyes off the screen 👀", "Look at something 6 m away for 20 seconds."),
                ("Gaze out the window", "Twenty seconds, far away. I'll count."),
                ("Blink break ✨", "Find something far, soften your eyes, breathe."),
            ]
        }
    }

    /// Picks a variant from a 10-minute time bucket so title and message match.
    private var variant: (title: String, message: String) {
        let all = variants
        let bucket = Int(Date().timeIntervalSince1970 / 600)
        return all[bucket % all.count]
    }
}

/// Schedules water, stretch and eye-break reminders based on real activity
/// (keyboard, mouse, trackpad), not wall-clock time.
@MainActor
final class CareReminders {
    // MARK: Settings (synced by the app)

    /// Minutes of activity between water reminders. 0 turns it off.
    var waterEvery = 60
    /// Minutes of continuous activity before a stretch reminder. 0 turns it off.
    var stretchAfter = 50
    /// 20-20-20 rule: every 20 active minutes, look 6 m away for 20 s.
    var eyeBreaks = false
    /// While `true` nothing fires; due reminders wait until it turns off.
    var quiet = false

    /// Called on the main thread when a reminder should be shown.
    var onRemind: (Reminder) -> Void = { _ in }

    // MARK: Tuning

    private static let tick: TimeInterval = 30
    /// Idle time that counts as "took a break" and resets continuous clocks.
    private static let breakReset: TimeInterval = 5 * 60
    /// Only deliver while she's actually at the computer.
    private static let presentWithin: TimeInterval = 60
    /// Minimum gap between any two reminders.
    private static let minGap: TimeInterval = 10 * 60
    private static let eyeInterval: TimeInterval = 20 * 60

    // MARK: State

    /// Active seconds accumulated per reminder since it last fired.
    private var activeSeconds: [Reminder: TimeInterval] = [:]
    private var snoozedUntil: [Reminder: Date] = [:]
    private var lastFired: Date?
    private var lastTick: Date?
    private var timer: Timer?

    init() {}

    /// Starts the 30 s tick. Safe to call twice.
    func start() {
        guard timer == nil else { return }
        lastTick = Date()
        let timer = Timer(timeInterval: Self.tick, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Stops ticking. Progress is kept for the next `start()`.
    func stop() {
        timer?.invalidate()
        timer = nil
        lastTick = nil
    }

    /// Holds a reminder back for `minutes`; it fires after that if still due.
    func snooze(_ reminder: Reminder, minutes: Int) {
        snoozedUntil[reminder] = Date().addingTimeInterval(TimeInterval(max(1, minutes) * 60))
        // Make sure it comes back after the snooze even if it wasn't due yet.
        if let threshold = threshold(for: reminder) {
            activeSeconds[reminder] = max(activeSeconds[reminder] ?? 0, threshold)
        }
    }

    // MARK: - Tick

    private func step() {
        let now = Date()
        // Cap the delta so a sleeping Mac doesn't count as hours of activity.
        let delta = min(now.timeIntervalSince(lastTick ?? now), Self.tick * 2)
        lastTick = now

        let idle = Self.secondsSinceLastInput()
        if idle >= Self.breakReset {
            // A real break: continuous clocks start over. Water keeps counting.
            activeSeconds[.stretch] = 0
            activeSeconds[.eyes] = 0
        } else {
            for reminder in Reminder.allCases {
                activeSeconds[reminder, default: 0] += delta
            }
        }

        guard !quiet, idle < Self.presentWithin else { return }
        if let lastFired, now.timeIntervalSince(lastFired) < Self.minGap { return }
        guard let due = mostOverdue(at: now) else { return }

        activeSeconds[due] = 0
        snoozedUntil[due] = nil
        lastFired = now
        onRemind(due)
    }

    /// The enabled, unsnoozed reminder furthest past its threshold.
    private func mostOverdue(at now: Date) -> Reminder? {
        Reminder.allCases
            .compactMap { reminder -> (Reminder, Double)? in
                guard let threshold = threshold(for: reminder) else { return nil }
                if let until = snoozedUntil[reminder], until > now { return nil }
                let ratio = (activeSeconds[reminder] ?? 0) / threshold
                return ratio >= 1 ? (reminder, ratio) : nil
            }
            .max { $0.1 < $1.1 }?
            .0
    }

    /// Active seconds before `reminder` is due, or `nil` when it's off.
    private func threshold(for reminder: Reminder) -> TimeInterval? {
        switch reminder {
        case .water: waterEvery > 0 ? TimeInterval(waterEvery * 60) : nil
        case .stretch: stretchAfter > 0 ? TimeInterval(stretchAfter * 60) : nil
        case .eyes: eyeBreaks ? Self.eyeInterval : nil
        }
    }

    private static func secondsSinceLastInput() -> TimeInterval {
        guard let anyInput = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }
}
