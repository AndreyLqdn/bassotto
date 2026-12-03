import SwiftUI
import UserNotifications

@main
struct BassottoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent(app: appDelegate)
        } label: {
            MenuBarLabel(focus: appDelegate.focus, oneThing: appDelegate.oneThing, settings: appDelegate.settings)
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
    let personal = PersonalStore()
    let updater = Updater()
    let location = LocationProvider()
    lazy var stage = StageController(settings: settings, focus: focus)
    lazy var companion = Companion(stage: stage, settings: settings, focus: focus, oneThing: oneThing)
    lazy var status = StatusPopover(app: self)
    let quickMessage = QuickMessage()

    /// Her person's name: what their Mac sends with each message, else what they signed the
    /// personal notes with.
    var partnerDisplayName: String {
        if let name = messenger.partnerName, !name.isEmpty { return name }
        return PersonalContent.shared.partner ?? "your person"
    }
    lazy var focusScreen = FocusScreenController(settings: settings, focus: focus)
    lazy var dashboard = DashboardWindow { [unowned self] in
        DashboardView(app: self)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        SystemNotifications.shared.start()
        messenger.onAllRead = { [unowned self] in
            stage.dog?.showHeart(false)
            stage.dog?.showPolaroid(nil)
            focusScreen.liveDog?.showHeart(false)
            focusScreen.liveDog?.showPolaroid(nil)
        }
        stage.openDashboard = { [unowned self] in dashboard.show() }
        stage.weather = weather
        stage.stats = stats
        stage.oneThingText = { [unowned self] in oneThing.taskDone ? nil : oneThing.task }
        stage.onBadgeClick = { [unowned self] in dashboard.show(section: .messages) }
        stage.onBarClick = { [unowned self] anchor in status.toggle(from: anchor) }
        stage.start()
        hookFocusScreen()

        // Open at login is on by default (she can turn it off in Settings).
        if !UserDefaults.standard.bool(forKey: "loginDefaulted") {
            UserDefaults.standard.set(true, forKey: "loginDefaulted")
            _ = LaunchAtLogin.set(true)
        }
        stats.start()
        companion.extraMenuItems = { [unowned self] in
            // Not paired yet: "Message" opens the Messages pane (where pairing starts).
            guard messenger.isPaired else {
                return [.init(symbol: "message.fill", title: "Message", tint: .blue) { [unowned self] in
                    dashboard.show(section: .messages)
                }]
            }
            let name = partnerDisplayName
            return [.init(symbol: "heart.fill", title: "Send \(name) a heart", tint: .red) { [unowned self] in
                        messenger.sendPing()
                        stage.dog?.say("Sent ❤️")
                        stage.dog?.wag(times: 3)
                    },
                    .init(symbol: "message.fill", title: "Message \(name)", tint: .blue) { [unowned self] in
                        quickMessage.show(to: partnerDisplayName, near: stage.dog?.headOnScreen)
                    }]
        }
        quickMessage.send = { [unowned self] text in try await messenger.send(text: text) }
        quickMessage.onSent = { [unowned self] _ in
            stage.dog?.wag(times: 4)
            stage.dog?.say("Sent to \(partnerDisplayName) 💌")
        }
        companion.start()

        // Updates: a quiet banner when a new version is out; one click installs it.
        updater.onAvailable = { [unowned self] release in
            stage.card(icon: "arrow.down.circle.fill", tint: [.blue], title: "A new Bassotto is here",
                       message: "Version \(release.version) is ready. It takes a few seconds.",
                       buttons: [.init(title: "Update", prominent: true) { [unowned self] in Task { await updater.install() } },
                                 .init(title: "Later") {}],
                       dismissAfter: 30)
        }
        updater.start()

        messenger.onReceive = { [unowned self] message in received(message) }
        startPresence()
        personal.send = { [unowned self] data in try messenger.sendPersonal(data) }
        messenger.onPersonal = { [unowned self] json in personal.received(json) }
        messenger.onHello = { [unowned self] name in
            // Just paired: send what you wrote for them, your photo and a first "I'm here",
            // and share the approximate location.
            personal.resend()
            messenger.sendAvatar()
            sendPresence(force: true)
            if settings.shareLocation { location.requestAndStart() }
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
        if location.authorized || (settings.shareLocation && messenger.isPaired) { location.requestAndStart() }

        if OnboardingWindow.isNeeded { showOnboarding() }
    }

    /// The focus screen follows the timer: it opens when a focus round starts and closes
    /// when the session ends. Chained after the stage's own handlers (set in `stage.start()`).
    private func hookFocusScreen() {
        focusScreen.oneThing = { [unowned self] in oneThing.taskDone ? nil : oneThing.task }
        focusScreen.makeDog = { [unowned self] scale in
            let dog = SpriteDog(scale: scale)
            dog.setCoat(settings.coat)
            dog.setAccessory(settings.accessory == .none ? nil : settings.accessory.rawValue)
            dog.reduceMotion = settings.reduceMotion
            dog.onBadgeClick = { [unowned self] in
                focusScreen.minimize()
                dashboard.show(section: .messages)
            }
            if messenger.unreadCount > 0 { dog.showHeart(true) }
            return dog
        }
        stage.onlyMessages = { [unowned self] in focusScreen.isShown }
        let started = focus.onStart, ended = focus.onEnd
        focus.onStart = { [unowned self] mode, total, remaining in
            started(mode, total, remaining)
            focusScreen.roundStarted(mode, total: total, remaining: remaining)
        }
        focus.onEnd = { [unowned self] mode, finished, continuing in
            ended(mode, finished, continuing)
            focusScreen.roundEnded(continuing: continuing)
        }
    }

    /// When he's put to bed or she's away from the Mac, messages also become real macOS
    /// notifications, so they wait in Notification Center until she's back.
    private func notifyIfAway(_ message: Message, from: String) {
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        guard !stage.isVisible || idle > 120 else { return }
        let content = UNMutableNotificationContent()
        content.title = from
        // Texts, voice messages and files already get their own notification (with Reply).
        switch message.kind {
        case .photo: content.body = "📸 Sent you a photo"
        case .ping: content.body = "❤️ Thinking of you"
        default: return
        }
        // Silent: the dog's woof already plays for every message (one sound per message).
        content.sound = nil
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: message.id, content: content, trigger: nil))
    }

    // MARK: Presence ("I'm here", with today's keys and focus time)

    private var presenceTimer: Timer?

    private func startPresence() {
        presenceTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sendPresence() }
        }
        presenceTimer?.tolerance = 10
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(macWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
        ws.addObserver(self, selector: #selector(macDidWake), name: NSWorkspace.didWakeNotification, object: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.sendPresence(force: true) }
    }

    /// Online while she's using the Mac (input in the last 5 minutes), away otherwise.
    private func sendPresence(state: String? = nil, force: Bool = false) {
        stats.sample()
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        messenger.sendPresence(state: state ?? (idle < 300 ? "online" : "away"), keys: stats.todayTotal,
                               focusSeconds: Int(focus.focusedSecondsToday), force: force)
    }

    @objc private func macWillSleep() { sendPresence(state: "offline", force: true) }
    @objc private func macDidWake() { DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.sendPresence(force: true) } }

    func applicationWillTerminate(_ notification: Notification) {
        sendPresence(state: "offline", force: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))      // let it go out
    }

    /// She's seen her messages: the dog puts down the polaroid and the heart.
    func clearMessageBadges() {
        messenger.markAllRead()          // → onAllRead hides the heart and the polaroid
    }

    /// The dog on the full-screen focus screen reacts too (hearts, the polaroid, a word).
    private func echoOnFocusScreen(_ message: Message, from: String) {
        guard let dog = focusScreen.liveDog else { return }
        dog.wag(times: 5)
        switch message.kind {
        case .ping:
            dog.burstHearts()
            dog.say("\(from) is thinking of you ❤️", seconds: 5)
        case .photo:
            if messenger.unreadCount > 0, let url = message.photoURL,
               let image = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                dog.showPolaroid(image)
            }
            dog.say("Look what \(from) sent! 📸", seconds: 4)
        default:
            if messenger.unreadCount > 0 { dog.showHeart(true) }
            dog.say("\(from) wrote to you 💌", seconds: 4)
        }
    }

    /// The heart only while something is actually unread (she may already be reading the chat).
    private func showHeartIfUnread() {
        if messenger.unreadCount > 0 { stage.dog?.showHeart(true) }
    }

    /// Distance between the two of you, when both locations are known.
    var distanceKm: Double? { location.coordinate.flatMap { messenger.distanceKm(from: $0) } }

    // MARK: Messages

    private func received(_ message: Message) {
        let from = messenger.partnerName ?? "Your person"
        defer { echoOnFocusScreen(message, from: from) }
        notifyIfAway(message, from: from)
        stage.wakeIfAsleep()
        stage.dog?.wag(times: 5)
        stage.play("Woof")
        switch message.kind {
        case .ping:
            stage.dog?.burstHearts()
            stage.dog?.say("\(from) is thinking of you ❤️", seconds: 5)
        case .photo:
            // He holds it in his mouth as a little polaroid until she clicks it.
            if messenger.unreadCount > 0, let url = message.photoURL, let image = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                stage.dog?.showPolaroid(image)
            } else {
                showHeartIfUnread()
            }
            stage.dog?.say("Look what \(from) sent! 📸", seconds: 4)
        case .voice:
            showHeartIfUnread()
            stage.dog?.say("A voice message from \(from)! 🎙️", seconds: 4)
            stage.card(icon: HUD.pawsIcon, tint: [.pink], title: from, message: "🎙️ Voice message",
                       buttons: [.init(title: "Play", prominent: true) { [unowned self] in
                                     if let path = message.filePath { VoicePlayer.shared.toggle(path) }
                                     clearMessageBadges() },
                                 .init(title: "Reply") { [unowned self] in dashboard.show(section: .messages) }],
                       dismissAfter: 20, evenIfQuiet: true)
        case .file:
            showHeartIfUnread()
            stage.card(icon: HUD.pawsIcon, tint: [.pink], title: from, message: "📎 \(message.fileName ?? "A file")",
                       buttons: [.init(title: "Show", prominent: true) { [unowned self] in
                                     if let url = message.fileURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                                     clearMessageBadges() },
                                 .init(title: "Reply") { [unowned self] in dashboard.show(section: .messages) }],
                       dismissAfter: 20, evenIfQuiet: true)
        case .text:
            showHeartIfUnread()
            stage.card(icon: HUD.pawsIcon, tint: [.pink], title: from, message: message.text ?? "",
                       buttons: [.init(title: "Reply", prominent: true) { [unowned self] in dashboard.show(section: .messages) },
                                 .init(title: "🤍") { [unowned self] in messenger.sendPing() }],
                       dismissAfter: 20, evenIfQuiet: true)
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

/// The menu bar item: the paw, the minutes left while a session runs, and today's one thing.
private struct MenuBarLabel: View {
    let focus: FocusTimer
    let oneThing: OneThingStore
    let settings: AppSettings

    var body: some View {
        let task = settings.oneThingInMenuBar && !oneThing.taskDone ? oneThing.task.map(Self.short) : nil
        HStack(spacing: 4) {
            Image(systemName: focus.isRunning && focus.mode == .rest ? "cup.and.saucer.fill" : "pawprint.fill")
            if focus.isRunning {
                let s = focus.secondsLeft
                Text(s >= 60 ? "\((s + 59) / 60)m" : "\(s)s").monospacedDigit()
            }
            if let task {
                Text(focus.isRunning ? "· \(task)" : task)
            }
        }
    }

    /// Keeps the menu bar tidy: at most ~16 characters.
    static func short(_ text: String) -> String {
        text.count <= 16 ? text : String(text.prefix(14)).trimmingCharacters(in: .whitespaces) + "…"
    }
}

private struct MenuContent: View {
    let app: AppDelegate
    @State private var opensAtLogin = LaunchAtLogin.isEnabled

    var body: some View {
        if let task = app.oneThing.task, !app.oneThing.taskDone {
            Button("★ \(task)") { app.dashboard.show(section: .onething) }
            Divider()
        }
        Button("Open Dashboard…") { app.dashboard.show() }
            .keyboardShortcut(",")
        if app.focus.isRunning {
            if app.settings.focusScreen != .off {
                Button("Show focus screen") { app.focusScreen.show() }
            }
            Button(app.focus.session != nil ? "End focus session" : "Stop focus") { app.focus.stop() }
        } else {
            Menu("Start focus") {
                Button("One round (\(app.settings.focusMinutes) min)") { app.settings.startFocus(on: app.focus, sessionMinutes: 0) }
                ForEach([60, 120, 180, 240], id: \.self) { m in
                    Button("Session · \(Companion.hours(m))") { app.settings.startFocus(on: app.focus, sessionMinutes: m) }
                }
            }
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
