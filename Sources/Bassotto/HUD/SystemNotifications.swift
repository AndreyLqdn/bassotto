import AppKit
import UserNotifications

/// Bassotto's banners as real macOS notifications: the system draws them (icon, material,
/// shadow), puts the buttons in the notification's own actions, keeps them in Notification
/// Center and respects Focus / Do Not Disturb. Clicking the notification runs its first action.
@MainActor
final class SystemNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = SystemNotifications()

    /// True once she has allowed notifications for Bassotto.
    private(set) var allowed = false
    /// Called before any action runs (e.g. to silence the alarm).
    var onAnyAction: () -> Void = {}

    private let center = UNUserNotificationCenter.current()
    private var handlers: [String: [() -> Void]] = [:]
    private var categories: [String: UNNotificationCategory] = [:]
    private var lastID: String?

    /// Call once at launch.
    func start() {
        center.delegate = self
        refresh()
    }

    /// Asks once (the first time), then remembers the answer.
    func refresh() {
        center.getNotificationSettings { settings in
            let status = settings.authorizationStatus
            Task { @MainActor in
                switch status {
                case .authorized, .provisional:
                    self.allowed = true
                case .notDetermined:
                    let ok = (try? await self.center.requestAuthorization(options: [.alert, .sound])) ?? false
                    self.allowed = ok
                default:
                    self.allowed = false
                }
            }
        }
    }

    /// Posts a notification. `buttons` become its actions (shown on hover, like Apple's);
    /// `keep` leaves it in Notification Center, otherwise it's cleared after `linger` seconds.
    func post(title: String, message: String, buttons: [HUD.Button], keep: Bool, linger: TimeInterval) {
        let id = UUID().uuidString
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = message
        content.sound = nil                       // Bassotto plays his own sounds
        content.interruptionLevel = .active
        if !buttons.isEmpty {
            let categoryID = "bassotto." + buttons.map(\.title).joined(separator: "|")
            if categories[categoryID] == nil {
                let actions = buttons.enumerated().map { i, b in
                    UNNotificationAction(identifier: "b\(i)", title: b.title, options: [.foreground])
                }
                categories[categoryID] = UNNotificationCategory(identifier: categoryID, actions: actions,
                                                                intentIdentifiers: [], options: [])
                center.setNotificationCategories(Set(categories.values))
            }
            content.categoryIdentifier = categoryID
            handlers[id] = buttons.map(\.action)
        }
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        lastID = id
        if !keep {
            DispatchQueue.main.asyncAfter(deadline: .now() + linger) { [weak self] in
                self?.center.removeDeliveredNotifications(withIdentifiers: [id])
                self?.handlers[id] = nil
            }
        }
        if handlers.count > 40 { handlers.removeAll() }
    }

    /// Takes the latest one away (e.g. when he goes to bed).
    func removeLatest() {
        guard let lastID else { return }
        center.removeDeliveredNotifications(withIdentifiers: [lastID])
    }

    // MARK: UNUserNotificationCenterDelegate

    /// Show banners even though Bassotto is the app "in front" (it's a menu bar app).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    /// A click on the notification (runs its first action) or on one of its actions.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.identifier
        let action = response.actionIdentifier
        await MainActor.run { self.handle(id: id, action: action) }
    }

    private func handle(id: String, action: String) {
        guard let list = handlers[id], !list.isEmpty else { return }
        let index: Int? = action == UNNotificationDefaultActionIdentifier ? 0
            : action.hasPrefix("b") ? Int(action.dropFirst()) : nil
        guard let index, list.indices.contains(index) else { return }
        onAnyAction()
        list[index]()
        handlers[id] = nil
    }
}
