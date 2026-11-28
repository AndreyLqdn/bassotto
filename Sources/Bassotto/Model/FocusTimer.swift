import Foundation
import Observation
import UserNotifications

/// A Pomodoro-style focus session. The dog shows the progress bar; when time's up he
/// tells her (hop + bubble), plus a system notification and a soft sound.
@MainActor
@Observable
final class FocusTimer {
    private(set) var endDate: Date?
    private(set) var duration: TimeInterval = 0
    private(set) var completedToday = 0
    private var finishTask: Task<Void, Never>?
    private var day = Calendar.current.startOfDay(for: .now)

    /// Called when a session starts (with its length) and when it ends (finished or stopped).
    @ObservationIgnored var onStart: (TimeInterval) -> Void = { _ in }
    @ObservationIgnored var onEnd: (_ finished: Bool) -> Void = { _ in }

    var isRunning: Bool { endDate != nil }
    var remaining: TimeInterval { max(0, (endDate ?? .now).timeIntervalSinceNow) }

    func start(minutes: Int) {
        stop(notify: false)
        duration = TimeInterval(minutes * 60)
        endDate = Date().addingTimeInterval(duration)
        requestNotificationPermissionOnce()
        onStart(duration)
        finishTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(self?.duration ?? 0))
            guard !Task.isCancelled else { return }
            self?.finish()
        }
    }

    func stop(notify: Bool = true) {
        finishTask?.cancel()
        finishTask = nil
        guard endDate != nil else { return }
        endDate = nil
        if notify { onEnd(false) }
    }

    func toggle(minutes: Int) { isRunning ? stop() : start(minutes: minutes) }

    private func finish() {
        endDate = nil
        let today = Calendar.current.startOfDay(for: .now)
        if today != day { day = today; completedToday = 0 }
        completedToday += 1
        onEnd(true)
        let content = UNMutableNotificationContent()
        content.title = "Focus session done 🐾"
        content.body = "Nice work! Time for a little break."
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    private var askedPermission = false
    private func requestNotificationPermissionOnce() {
        guard !askedPermission else { return }
        askedPermission = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }
}
