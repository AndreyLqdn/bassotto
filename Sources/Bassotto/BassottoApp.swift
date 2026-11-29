import SwiftUI
import UserNotifications

@main
struct BassottoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent(app: appDelegate)
        } label: {
            MenuBarLabel(focus: appDelegate.focus)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let settings = AppSettings()
    let focus = FocusTimer()
    let weather = WeatherService()
    let stats = TypingStats()
    let oneThing = OneThingStore()
    let messenger = Messenger()
    let location = LocationProvider()
    lazy var stage = StageController(settings: settings, focus: focus)
    lazy var companion = Companion(stage: stage, settings: settings, focus: focus, oneThing: oneThing)
    lazy var dashboard = DashboardWindow { [unowned self] in
        DashboardView(app: self)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        stage.openDashboard = { [unowned self] in dashboard.show() }
        stage.weather = weather
        stage.stats = stats
        stage.oneThingText = { [unowned self] in oneThing.taskDone ? nil : oneThing.task }
        stage.onBadgeClick = { [unowned self] in dashboard.show(section: .messages) }
        stage.start()

        // Open at login is on by default (she can turn it off in Settings).
        if !UserDefaults.standard.bool(forKey: "loginDefaulted") {
            UserDefaults.standard.set(true, forKey: "loginDefaulted")
            _ = LaunchAtLogin.set(true)
        }
        stats.start()
        companion.extraMenuItems = { [unowned self] in
            guard messenger.isPaired else { return [] }
            let name = messenger.partnerName ?? "your person"
            return [.init(symbol: "heart.fill", title: "Send \(name) a heart", tint: .red) { [unowned self] in
                messenger.sendPing()
                stage.dog?.say("Sent ❤️")
                stage.dog?.wag(times: 3)
            }]
        }
        companion.start()

        messenger.onReceive = { [unowned self] message in received(message) }
        messenger.onHello = { [unowned self] name in
            stage.dog?.burstHearts()
            stage.dog?.wag(times: 5)
            stage.dog?.say(name.map { "Connected with \($0)! 🎉" } ?? "Connected! 🎉", seconds: 5)
        }
        messenger.start()

        location.onUpdate = { [unowned self] coordinate in
            if settings.shareLocation { messenger.shareLocation(coordinate) }
            if weather.usesLocation || weather.cityName == nil {
                weather.useLocation(lat: coordinate.latitude, lon: coordinate.longitude, city: location.city)
                Task { await weather.refresh() }
            }
        }
        if location.authorized { location.requestAndStart() }

        if OnboardingWindow.isNeeded { showOnboarding() }
    }

    /// She's seen her messages: the dog puts down the polaroid and the heart.
    func clearMessageBadges() {
        messenger.markAllRead()
        stage.dog?.showHeart(false)
        stage.dog?.showPolaroid(nil)
    }

    /// Distance between the two of you, when both locations are known.
    var distanceKm: Double? { location.coordinate.flatMap { messenger.distanceKm(from: $0) } }

    // MARK: Messages

    private func received(_ message: Message) {
        let from = messenger.partnerName ?? "Your person"
        stage.wakeIfAsleep()
        stage.dog?.wag(times: 5)
        stage.play("Pop")
        switch message.kind {
        case .ping:
            stage.dog?.burstHearts()
            stage.dog?.say("\(from) is thinking of you ❤️", seconds: 5)
        case .photo:
            // He holds it in his mouth as a little polaroid until she clicks it.
            if let url = message.photoURL, let image = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                stage.dog?.showPolaroid(image)
            } else {
                stage.dog?.showHeart(true)
            }
            stage.dog?.say("Look what \(from) sent! 📸", seconds: 4)
        case .text:
            stage.dog?.showHeart(true)
            stage.card(icon: HUD.pawsIcon, tint: [.pink], title: from, message: message.text ?? "",
                       buttons: [.init(title: "Reply", prominent: true) { [unowned self] in dashboard.show(section: .messages) },
                                 .init(title: "❤️") { [unowned self] in messenger.sendPing() }],
                       dismissAfter: 20)
        default:
            break
        }
    }

    // MARK: Onboarding

    private var onboarding: OnboardingWindow?

    func showOnboarding() {
        let window = OnboardingWindow(callbacks: .init(
            requestNotifications: {
                (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
            },
            requestCalendar: { [unowned self] in
                let ok = await companion.enableMeetings()
                settings.meetingHeadsUp = ok
                return ok
            },
            requestLocation: { [unowned self] in
                location.requestAndStart()
                return true
            },
            setOpenAtLogin: { on in _ = LaunchAtLogin.set(on) },
            finish: { [unowned self] name, coatIndex in
                settings.dogName = name
                settings.coat = Coat.allCases[min(max(coatIndex, 0), Coat.allCases.count - 1)]
                stage.applyCoat()
                stage.dog?.wag(times: 5)
                stage.dog?.say(name.isEmpty ? "Hi! 🐾" : "Hi, I'm \(name)! 🐾", seconds: 5)
                onboarding = nil
            }))
        onboarding = window
        window.show()
    }
}

/// The menu bar icon; while a session runs it also shows the minutes left ("20m").
private struct MenuBarLabel: View {
    let focus: FocusTimer
    var body: some View {
        if focus.isRunning {
            let s = focus.secondsLeft
            HStack(spacing: 4) {
                Image(systemName: focus.mode == .focus ? "pawprint.fill" : "cup.and.saucer.fill")
                Text(s >= 60 ? "\((s + 59) / 60)m" : "\(s)s").monospacedDigit()
            }
        } else {
            Image(systemName: "pawprint.fill")
        }
    }
}

private struct MenuContent: View {
    let app: AppDelegate
    @State private var opensAtLogin = LaunchAtLogin.isEnabled

    var body: some View {
        Button("Open Dashboard…") { app.dashboard.show() }
            .keyboardShortcut(",")
        Button(app.focus.isRunning ? "Stop focus session" : "Start focus (\(app.settings.focusMinutes) min)") {
            app.focus.toggle(minutes: app.settings.focusMinutes)
        }
        Button(app.companion.focusModeOn ? "End focus mode" : "Focus mode: quiet for 1 hour") {
            app.companion.setFocusMode(minutes: app.companion.focusModeOn ? nil : 60)
        }
        Button("Quick thought… (⌃⌥Space)") { app.companion.showCapture() }
        Button(app.messenger.unreadCount > 0 ? "Messages (\(app.messenger.unreadCount) new)…" : "Messages…") {
            app.dashboard.show(section: .messages)
        }
        Divider()
        Button(app.stage.isVisible ? "Put to bed" : "Wake up") { app.stage.toggleVisible() }
        Toggle("Open at login", isOn: $opensAtLogin)
            .onChange(of: opensAtLogin) { _, enabled in
                opensAtLogin = LaunchAtLogin.set(enabled)
            }
        Divider()
        Button("Quit") { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q")
    }
}
