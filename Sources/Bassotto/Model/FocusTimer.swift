import Foundation
import Observation
import UserNotifications

/// Focus sessions (Pomodoro) and the breaks after them. The dog shows the bar, the menu bar
/// shows the minutes left, and a card at the top of the screen announces start and end.
@MainActor
@Observable
final class FocusTimer {
    enum Mode: Equatable { case focus, rest }

    private(set) var mode: Mode = .focus
    private(set) var endDate: Date?
    private(set) var duration: TimeInterval = 0
    /// Seconds left, refreshed every second while running (for the menu bar and dashboard).
    private(set) var secondsLeft = 0
    private(set) var completedToday = 0
    private(set) var breaksToday = 0

    @ObservationIgnored var onStart: (Mode, _ total: TimeInterval, _ remaining: TimeInterval) -> Void = { _, _, _ in }
    @ObservationIgnored var onEnd: (Mode, _ finished: Bool) -> Void = { _, _ in }
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var day = Calendar.current.startOfDay(for: .now)
    @ObservationIgnored private var askedPermission = false

    var isRunning: Bool { endDate != nil }
    var remaining: TimeInterval { max(0, (endDate ?? .now).timeIntervalSinceNow) }

    func start(minutes: Int, mode: Mode = .focus) {
        stop(notify: false)
        self.mode = mode
        duration = TimeInterval(minutes * 60)
        endDate = Date().addingTimeInterval(duration)
        secondsLeft = Int(duration)
        requestNotificationPermissionOnce()
        startTicking()
        onStart(mode, duration, duration)
    }

    /// Adds time to the running session (or starts a short one).
    func extend(minutes: Int) {
        guard let end = endDate else { start(minutes: minutes, mode: mode); return }
        endDate = end.addingTimeInterval(TimeInterval(minutes * 60))
        duration += TimeInterval(minutes * 60)
        secondsLeft = Int(remaining)
        onStart(mode, duration, remaining)
    }

    func stop(notify: Bool = true) {
        ticker?.invalidate(); ticker = nil
        guard endDate != nil else { return }
        endDate = nil
        secondsLeft = 0
        if notify { onEnd(mode, false) }
    }

    func toggle(minutes: Int) { isRunning ? stop() : start(minutes: minutes) }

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
        endDate = nil
        secondsLeft = 0
        let today = Calendar.current.startOfDay(for: .now)
        if today != day { day = today; completedToday = 0; breaksToday = 0 }
        if mode == .focus { completedToday += 1 } else { breaksToday += 1 }
        onEnd(mode, true)
        let content = UNMutableNotificationContent()
        content.title = mode == .focus ? "Focus session done 🐾" : "Break's over 🐾"
        content.body = mode == .focus ? "Nice work! Time for a little break." : "Ready for the next one?"
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    private func requestNotificationPermissionOnce() {
        guard !askedPermission else { return }
        askedPermission = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }
}
