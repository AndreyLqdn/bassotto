import AppKit
import Observation
import SwiftUI

/// His daily rhythm and the little services around him, wired to the dog on the stage:
/// - keeps quiet during calls (mic or camera in use) and in Focus mode,
/// - care reminders (water, stretch, 20-20-20 eye breaks),
/// - bedtime: tired in the last hour, yawning and sleepy after,
/// - meeting heads-up from her calendar,
/// - One Thing follow-ups and the quick-capture shortcut (⌃⌥Space),
/// - the double-click quick menu,
/// - reactions to the Trash.
@MainActor
@Observable
final class Companion {
    /// Focus mode: he keeps quiet until this time (no sounds, no cards, no reminders).
    private(set) var quietUntil: Date?
    private(set) var inCall = false

    @ObservationIgnored let stage: StageController
    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored let focus: FocusTimer
    @ObservationIgnored let oneThing: OneThingStore
    @ObservationIgnored let calendar = CalendarWatcher()
    @ObservationIgnored private let mic = MicMonitor()
    @ObservationIgnored private let care = CareReminders()
    @ObservationIgnored private let trash = TrashWatcher()
    @ObservationIgnored private let radial = RadialMenu()
    @ObservationIgnored private let capture: QuickCapture
    @ObservationIgnored private var hotKey: HotKey?
    @ObservationIgnored private var timers: [Timer] = []
    @ObservationIgnored private var bedtimePhase: Bedtime.Phase = .awake
    @ObservationIgnored private var cameraOn = false
    @ObservationIgnored private var lastYawn = Date.distantPast
    /// Extra quick-menu entries (e.g. "Send a heart" once paired).
    @ObservationIgnored var extraMenuItems: () -> [RadialMenu.Item] = { [] }

    var focusModeOn: Bool { (quietUntil ?? .distantPast) > .now }

    /// Quiet = a call (if she wants that), Focus mode, or a running focus session (for reminders).
    var isQuiet: Bool { focusModeOn || (settings.quietDuringCalls && inCall) }

    init(stage: StageController, settings: AppSettings, focus: FocusTimer, oneThing: OneThingStore) {
        self.stage = stage
        self.settings = settings
        self.focus = focus
        self.oneThing = oneThing
        self.capture = QuickCapture(store: oneThing)
        if let until = UserDefaults.standard.object(forKey: "quietUntil") as? Date, until > .now { quietUntil = until }
    }

    func start() {
        stage.isQuiet = { [weak self] in self?.isQuiet ?? false }
        stage.onTap = { [weak self] in self?.showQuickMenu() }

        mic.onChange = { [weak self] on in self?.callChanged(mic: on) }
        mic.start()

        care.onRemind = { [weak self] r in self?.remind(r) }
        syncCare()
        care.start()

        calendar.onUpcoming = { [weak self] e in self?.meetingSoon(e) }
        if settings.meetingHeadsUp, calendar.authorized { calendar.start() }

        trash.onTrashed = { [weak self] n in self?.trashed(n) }
        trash.onEmptied = { [weak self] in self?.trashEmptied() }
        trash.start()

        capture.onSaved = { [weak self] asTask, _ in
            self?.stage.dog?.wag(times: 3)
            self?.stage.dog?.say(asTask ? "Your one thing today 🐾" : "Got it! 🐾")
        }
        hotKey = HotKey(keyCode: HotKey.defaultKeyCode, modifiers: HotKey.defaultModifiers) { [weak self] in
            self?.capture.toggle()
        }

        every(15) { $0.checkCamera() }
        every(30) { $0.syncCare() }
        every(60) { $0.checkBedtime() }
        every(300) { $0.checkOneThing() }
        checkBedtime()
    }

    // MARK: Quiet (calls and Focus mode)

    func setFocusMode(minutes: Int?) {
        quietUntil = minutes.map { Date().addingTimeInterval(TimeInterval($0 * 60)) }
        UserDefaults.standard.set(quietUntil, forKey: "quietUntil")
        if minutes != nil {
            stage.dog?.say("Shh… focus mode 🤫")
        } else {
            stage.dog?.say("I'm back! 🐾")
            stage.dog?.wag(times: 2)
        }
        syncCare()
    }

    private func callChanged(mic on: Bool) {
        inCall = on || cameraOn
        stage.setCaptureHidden(inCall)
        syncCare()
    }

    private func checkCamera() {
        // Our own camera sheet lights the camera too; that isn't a call, so keep the last reading.
        let cam = OwnCamera.isActive ? cameraOn : MicMonitor.cameraInUse()
        if cam != cameraOn { cameraOn = cam; inCall = mic.inCall || cam; stage.setCaptureHidden(inCall); syncCare() }
        if let until = quietUntil, until <= .now {
            quietUntil = nil
            UserDefaults.standard.removeObject(forKey: "quietUntil")
            stage.dog?.say("Focus mode's over 🐾")
            syncCare()
        }
    }

    // MARK: Care reminders

    private func syncCare() {
        care.waterEvery = settings.waterEvery
        care.stretchAfter = settings.stretchAfter
        care.eyeBreaks = settings.eyeBreaks
        care.quiet = isQuiet || (focus.isRunning && focus.mode == .focus) || stage.asleep || !stage.isVisible
    }

    private func remind(_ r: Reminder) {
        stage.wakeIfAsleep()
        stage.dog?.wag(times: 3)
        stage.play("Pop")
        stage.card(icon: r.symbol, tint: [r == .water ? .cyan : r == .eyes ? .teal : .green],
                   title: r.title, message: r.message,
                   buttons: [.init(title: "Done", prominent: true) {},
                             .init(title: "In 10 min") { [weak self] in self?.care.snooze(r, minutes: 10) }],
                   dismissAfter: r == .eyes ? 20 : 12)
    }

    // MARK: Bedtime

    private func checkBedtime() {
        let bedtime = Bedtime(bedtimeHour: settings.bedtimeHour)
        let phase = bedtime.phase()
        guard let dog = stage.dog else { return }
        if phase != bedtimePhase {
            let line = bedtime.transitionLine(from: bedtimePhase)
            bedtimePhase = phase
            dog.mood = phase == .awake ? .normal : .tired
            stage.sleepAfterOverride = phase == .bedtime ? 120 : nil
            if phase != .awake, let line, !isQuiet { yawn(); dog.say(line, seconds: 4) }
        } else if phase != .awake, !stage.asleep, Date().timeIntervalSince(lastYawn) > nextYawnIn {
            yawn()
        }
    }

    /// Seconds until the next little yawn (random, more often after bedtime).
    @ObservationIgnored private var nextYawnIn: TimeInterval = 240

    private func yawn() {
        guard let dog = stage.dog, !stage.asleep, !settings.reduceMotion, !(stage.dog?.pose == .typeLeft || stage.dog?.pose == .typeRight) else { return }
        lastYawn = .now
        nextYawnIn = bedtimePhase == .bedtime ? .random(in: 100...220) : .random(in: 150...360)
        stage.busyUntil = Date().addingTimeInterval(1.6)
        dog.show(.yawn)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            guard let dog = self?.stage.dog, dog.pose == .yawn else { return }
            dog.show(dog.restPose)
        }
    }

    // MARK: Meetings

    /// Asks for calendar access (when she turns the heads-up on) and starts watching.
    func enableMeetings() async -> Bool {
        let ok = calendar.authorized ? true : await calendar.requestAccess()
        if ok { calendar.leadMinutes = settings.meetingLeadMinutes; calendar.start() }
        return ok
    }

    func disableMeetings() { calendar.stop() }

    private func meetingSoon(_ e: CalendarWatcher.Upcoming) {
        guard settings.meetingHeadsUp else { return }
        stage.wakeIfAsleep()
        stage.dog?.wag(times: 3)
        stage.play("Tink")
        let when = e.minutesAway <= 0 ? "Starting now" : "In \(e.minutesAway) min"
        var buttons: [HUD.Button] = []
        if let url = e.joinURL { buttons.append(.init(title: "Join", prominent: true) { NSWorkspace.shared.open(url) }) }
        buttons.append(.init(title: "OK") {})
        // Meetings come through even in Focus mode; that's the point of a heads-up.
        stage.card(icon: "calendar", tint: [.red], title: "\(when): \(e.title)",
                   message: e.joinURL != nil ? "Your call link is ready." : "Time to wrap up what you're doing.",
                   buttons: buttons, dismissAfter: 20, evenIfQuiet: !inCall)
    }

    // MARK: One Thing

    private func checkOneThing() {
        oneThing.refreshDay()
        guard !isQuiet, !(focus.isRunning && focus.mode == .focus), !stage.asleep, stage.isVisible else { return }
        // Only while she's around.
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        guard idle < 60, let f = oneThing.followUpDue() else { return }
        stage.dog?.wag(times: 2)
        switch f {
        case .morningAsk:
            stage.card(icon: "1.circle.fill", tint: [.orange], title: "One thing", message: f.text,
                       buttons: [.init(title: "Set it", prominent: true) { [weak self] in self?.capture.show() },
                                 .init(title: "Later") {}], dismissAfter: 15)
        case .checkIn, .lastCall:
            stage.card(icon: "1.circle.fill", tint: [.orange], title: "One thing", message: f.text,
                       buttons: [.init(title: "Done ✓", prominent: true) { [weak self] in
                                     self?.oneThing.completeTask()
                                     self?.stage.dog?.wag(times: 5)
                                     self?.stage.dog?.say("Yay! Proud of you 🎉")
                                 },
                                 .init(title: "Still on it") {}], dismissAfter: 15)
        }
    }

    func showCapture() { capture.show() }

    // MARK: Quick menu (double-click)

    func showQuickMenu() {
        guard let dog = stage.dog, let point = dog.headOnScreen else { return }
        if radial.isShown { radial.hide(); return }
        let focusRunning = focus.isRunning
        var items: [RadialMenu.Item] = [
            .init(symbol: focusRunning ? "stop.fill" : "timer",
                  title: focusRunning ? (focus.session != nil ? "End session" : "Stop focus")
                      : (settings.sessionMinutes > settings.focusMinutes ? "Focus session · \(Self.hours(settings.sessionMinutes))" : "Focus \(settings.focusMinutes) min"),
                  tint: .orange) { [weak self] in
                guard let self else { return }
                if self.focus.isRunning { self.focus.stop() } else { self.settings.startFocus(on: self.focus) }
            },
            .init(symbol: "square.and.pencil", title: "Thought or one thing", tint: .yellow) { [weak self] in self?.capture.show() },
            .init(symbol: focusModeOn ? "bell.fill" : "moon.fill", title: focusModeOn ? "End focus mode" : "Quiet for 1 hour",
                  tint: .indigo) { [weak self] in
                guard let self else { return }
                self.setFocusMode(minutes: self.focusModeOn ? nil : 60)
            },
        ]
        items += extraMenuItems()
        items.append(.init(symbol: "pawprint.fill", title: "Dashboard", tint: .pink) { [weak self] in self?.stage.openDashboard() })
        radial.show(items: items, around: point)
    }

    // MARK: Trash

    private func trashed(_ count: Int) {
        guard stage.isVisible, !stage.asleep, !isQuiet else { return }
        let lines = count > 3 ? ["Spring cleaning? 🧹", "So much to munch! 😋"] : ["Nom nom 🗑️", "Crunchy! 😋", "Into the bin it goes!", "Tidy! ✨"]
        stage.dog?.say(lines.randomElement()!)
        stage.dog?.wag(times: 2)
    }

    private func trashEmptied() {
        guard stage.isVisible, !isQuiet else { return }
        stage.wakeIfAsleep()
        stage.dog?.say("All gone! So fresh ✨")
        stage.dog?.wag(times: 4)
        stage.play("Pop")
    }

    static func hours(_ minutes: Int) -> String {
        minutes % 60 == 0 ? "\(minutes / 60)h" : minutes > 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes) min"
    }

    private func every(_ seconds: TimeInterval, _ body: @escaping @MainActor (Companion) -> Void) {
        let t = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self { body(self) } }
        }
        t.tolerance = seconds * 0.2
        timers.append(t)
    }
}
