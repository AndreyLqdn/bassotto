import Foundation
import Observation
import UserNotifications

/// Focus with the Pomodoro technique. Either a single round, or a **session**: pick how long
/// (say 4 hours) and it runs focus → short break → focus … on its own, with a long break
/// every few rounds, until the time is up. Today's totals are saved, so they survive restarts
/// and updates.
@MainActor
@Observable
final class FocusTimer {
    enum Mode: String, Codable, Equatable { case focus, rest }

    /// A Pomodoro session in progress.
    struct Session: Codable, Equatable {
        var endsAt: Date
        var focusMinutes: Int
        var shortBreak: Int
        var longBreak: Int
        var longEvery: Int
        /// Focus rounds finished so far in this session.
        var roundsDone = 0
        /// Rough total of focus rounds that fit (for "round 2 of 8").
        var plannedRounds: Int
    }

    private(set) var mode: Mode = .focus
    private(set) var endDate: Date?
    private(set) var duration: TimeInterval = 0
    /// Seconds left, refreshed every second while running (for the menu bar and dashboard).
    private(set) var secondsLeft = 0
    private(set) var session: Session?

    // Today (saved).
    private(set) var completedToday = 0
    private(set) var breaksToday = 0
    private var focusedSecondsSaved: TimeInterval = 0

    /// Called when a round starts (focus or break).
    @ObservationIgnored var onStart: (Mode, _ total: TimeInterval, _ remaining: TimeInterval) -> Void = { _, _, _ in }
    /// Called when a round ends. `finished` is false when stopped by hand.
    /// `continuing` is true when a session goes straight on to the next round.
    @ObservationIgnored var onEnd: (Mode, _ finished: Bool, _ continuing: Bool) -> Void = { _, _, _ in }
    /// Called when a whole session is over.
    /// Called when a whole session is over (`finished` false when stopped by hand),
    /// just before the last round's `onEnd`.
    @ObservationIgnored var onSessionEnd: (_ rounds: Int, _ finished: Bool) -> Void = { _, _ in }
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var startedAt: Date?
    @ObservationIgnored private var askedPermission = false
    @ObservationIgnored private let defaults = UserDefaults.standard

    var isRunning: Bool { endDate != nil }
    var remaining: TimeInterval { max(0, (endDate ?? .now).timeIntervalSinceNow) }

    /// Focus time today, including the round in progress.
    var focusedSecondsToday: TimeInterval {
        var total = focusedSecondsSaved
        if mode == .focus, let startedAt, isRunning { total += Date().timeIntervalSince(max(startedAt, Calendar.current.startOfDay(for: .now))) }
        return total
    }

    init() { loadToday() }

    // MARK: Single rounds

    func start(minutes: Int, mode: Mode = .focus) {
        stopRound(notify: false)
        begin(minutes: minutes, mode: mode)
    }

    /// Adds time to the running round (or starts a short one).
    func extend(minutes: Int) {
        guard let end = endDate else { start(minutes: minutes, mode: mode); return }
        endDate = end.addingTimeInterval(TimeInterval(minutes * 60))
        duration += TimeInterval(minutes * 60)
        secondsLeft = Int(remaining)
        if var s = session { s.endsAt = max(s.endsAt, endDate ?? s.endsAt); session = s }
        onStart(mode, duration, remaining)
    }

    /// Stops the round, and the session if there is one.
    func stop(notify: Bool = true) {
        let hadSession = session
        session = nil
        stopRound(notify: notify)
        if let s = hadSession { onSessionEnd(s.roundsDone, false) }
    }

    func toggle(minutes: Int) { isRunning ? stop() : start(minutes: minutes) }

    // MARK: Sessions

    /// Starts a session of `totalMinutes`: focus and breaks follow each other on their own.
    func startSession(totalMinutes: Int, focus: Int, shortBreak: Int, longBreak: Int, longEvery: Int = 4) {
        stopRound(notify: false)
        let cycle = focus + shortBreak
        session = Session(endsAt: Date().addingTimeInterval(TimeInterval(totalMinutes * 60)),
                          focusMinutes: focus, shortBreak: shortBreak, longBreak: longBreak,
                          longEvery: max(2, longEvery), plannedRounds: max(1, (totalMinutes + shortBreak) / max(cycle, 1)))
        begin(minutes: focus, mode: .focus)
    }

    /// Ends the current break early and goes back to focus (sessions only).
    func skipBreak() {
        guard mode == .rest, let s = session else { return }
        stopRound(notify: false)
        begin(minutes: s.focusMinutes, mode: .focus)
    }

    // MARK: Internals

    private func begin(minutes: Int, mode: Mode) {
        rollDay()
        self.mode = mode
        duration = TimeInterval(minutes * 60)
        startedAt = .now
        endDate = Date().addingTimeInterval(duration)
        secondsLeft = Int(duration)
        requestNotificationPermissionOnce()
        startTicking()
        onStart(mode, duration, duration)
    }

    private func stopRound(notify: Bool) {
        ticker?.invalidate(); ticker = nil
        guard endDate != nil else { return }
        bankFocusTime()
        endDate = nil
        secondsLeft = 0
        if notify { onEnd(mode, false, false) }
    }

    private func startTicking() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        ticker?.tolerance = 0.2
    }

    private func tick() {
        guard endDate != nil else { return }
        secondsLeft = Int(remaining.rounded(.up))
        if remaining <= 0 { finish() }
    }

    private func finish() {
        ticker?.invalidate(); ticker = nil
        bankFocusTime()
        endDate = nil
        secondsLeft = 0
        rollDay()
        if mode == .focus { completedToday += 1 } else { breaksToday += 1 }
        saveToday()

        // In a session: go straight on to the next round while there's time left.
        if var s = session {
            if mode == .focus { s.roundsDone += 1 }
            let nextIsFocus = mode == .rest
            let nextMinutes = nextIsFocus ? s.focusMinutes
                : (s.roundsDone % s.longEvery == 0 ? s.longBreak : s.shortBreak)
            let fitsNext = Date().addingTimeInterval(TimeInterval((nextIsFocus ? s.focusMinutes : nextMinutes + s.focusMinutes) * 60))
                <= s.endsAt.addingTimeInterval(120)
            if fitsNext {
                session = s
                onEnd(mode, true, true)
                notify(mode == .focus ? "Break time ☕️" : "Back to focus 🐾",
                       mode == .focus ? "\(nextMinutes) minutes. Round \(s.roundsDone) done." : "Round \(s.roundsDone + 1) starts now.")
                begin(minutes: nextMinutes, mode: nextIsFocus ? .focus : .rest)
                return
            }
            session = nil
            onSessionEnd(s.roundsDone, true)
            onEnd(mode, true, false)
            notify("Session done 🎉", "\(s.roundsDone) focus rounds. Well done!")
            return
        }
        onEnd(mode, true, false)
        notify(mode == .focus ? "Focus session done 🐾" : "Break's over 🐾",
               mode == .focus ? "Nice work! Time for a little break." : "Ready for the next one?")
    }

    /// Adds the focus time of the round that just stopped to today's total.
    private func bankFocusTime() {
        guard mode == .focus, let startedAt else { return }
        let from = max(startedAt, Calendar.current.startOfDay(for: .now))
        focusedSecondsSaved += max(0, min(Date(), endDate ?? .now).timeIntervalSince(from))
        self.startedAt = nil
        saveToday()
    }

    private func notify(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    private func requestNotificationPermissionOnce() {
        guard !askedPermission else { return }
        askedPermission = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    // MARK: Today's totals (saved)

    private var todayKey: String { PersonalContent.key(.now) }

    private func rollDay() {
        if defaults.string(forKey: "focus.day") != todayKey {
            completedToday = 0
            breaksToday = 0
            focusedSecondsSaved = 0
            saveToday()
        }
    }

    private func loadToday() {
        guard defaults.string(forKey: "focus.day") == todayKey else { rollDay(); return }
        completedToday = defaults.integer(forKey: "focus.completed")
        breaksToday = defaults.integer(forKey: "focus.breaks")
        focusedSecondsSaved = defaults.double(forKey: "focus.seconds")
    }

    private func saveToday() {
        defaults.set(todayKey, forKey: "focus.day")
        defaults.set(completedToday, forKey: "focus.completed")
        defaults.set(breaksToday, forKey: "focus.breaks")
        defaults.set(focusedSecondsSaved, forKey: "focus.seconds")
    }
}
