import AppKit
import Observation
import SwiftUI

/// Puts the dog on screen and runs his behaviour. He stays put (on the Dock by the Trash,
/// or wherever she dragged him), blinks and wags now and then, taps his front paws along
/// as she types, falls asleep after a long absence, and does her chosen action when clicked.
@MainActor
@Observable
final class StageController: NSObject {
    private(set) var isVisible = true

    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored let focus: FocusTimer
    @ObservationIgnored let hud = HUD()
    @ObservationIgnored var openDashboard: () -> Void = {}

    @ObservationIgnored private let sleepAfter: TimeInterval = 600
    @ObservationIgnored private var panel: StagePanel?
    @ObservationIgnored private(set) var dog: SpriteDog?
    @ObservationIgnored private var timers: [Timer] = []
    @ObservationIgnored private(set) var asleep = false
    @ObservationIgnored var busyUntil = Date.distantPast
    /// One click on him: the quick menu.
    @ObservationIgnored var onTap: () -> Void = {}
    /// A click on the heart or the polaroid he's holding: open the chat.
    @ObservationIgnored var onBadgeClick: () -> Void = {}
    /// A click on the pill under him: the status popover (timer, one thing, focus mode).
    @ObservationIgnored var onBarClick: (NSView) -> Void = { _ in }
    /// Today's one thing (shown in the pill under him), nil when there's none or it's done.
    @ObservationIgnored var oneThingText: () -> String? = { nil }
    @ObservationIgnored private var shownNote: String?
    @ObservationIgnored private var sessionJustEnded = false
    /// True while he poofs away or back.
    @ObservationIgnored private var transitioning = false
    /// Where he was when put to bed (he comes back there).
    @ObservationIgnored private var bedOrigin: CGPoint?
    /// True while he should keep quiet (a call, focus mode): no sounds, no cards.
    @ObservationIgnored var isQuiet: () -> Bool = { false }
    /// True while the full-screen focus screen is up: only messages get through (evenIfQuiet).
    @ObservationIgnored var onlyMessages: () -> Bool = { false }
    /// Seconds of inactivity before he falls asleep (shorter at bedtime).
    @ObservationIgnored var sleepAfterOverride: TimeInterval?
    @ObservationIgnored private var lastKeyCount: UInt32 = 0
    @ObservationIgnored private var lastTypedAt = Date.distantPast
    @ObservationIgnored private var nextPawIsLeft = true
    @ObservationIgnored private var hiddenForFullScreen = false
    @ObservationIgnored let moments = DailyMoments()
    @ObservationIgnored let chime = Chime()
    @ObservationIgnored var weather: WeatherService?
    @ObservationIgnored var stats: TypingStats?

    /// Respect "Reduce motion" (System Settings → Accessibility → Display).
    private var reduceMotion: Bool { settings.reduceMotion }

    init(settings: AppSettings, focus: FocusTimer) {
        self.settings = settings
        self.focus = focus
    }

    func start() {
        let panel = StagePanel(size: SpriteDog.canvas(scale: settings.dogScale))
        self.panel = panel
        buildDog()
        place()
        panel.orderFrontRegardless()

        hud.onAnyButton = { [weak self] in self?.chime.stop() }
        SystemNotifications.shared.onAnyAction = { [weak self] in self?.chime.stop() }
        focus.onStart = { [weak self] mode, total, remaining in self?.sessionStarted(mode, total: total, remaining: remaining) }
        focus.onEnd = { [weak self] mode, finished, continuing in self?.roundEnded(mode, finished: finished, continuing: continuing) }
        focus.onSessionEnd = { [weak self] rounds, finished in self?.sessionOver(rounds: rounds, finished: finished) }

        moments.eveningHour = { [weak self] in self?.settings.eveningHour ?? 18 }
        moments.present = { [weak self] moment in self?.present(moment) ?? false }
        Task { await weather?.refresh() }
        lastKeyCount = Self.keyCount()
        NotificationCenter.default.addObserver(self, selector: #selector(place),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        // Typing paws: the keyboard is checked 12×/s only while she's typing, once a second
        // otherwise (a constant 12 Hz timer kept waking the Mac: macOS calls that "significant energy").
        setTypingRate(fast: false)
        every(1) { $0.updateFocusText() }
        every(5) { $0.checkIdle() }
        // Full-screen apps: check when she switches app or Space, not on a timer.
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(frontChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        ws.addObserver(self, selector: #selector(frontChanged), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        every(30) { $0.hideDuringFullScreen() }
        every(3.5) { $0.maybeBlink() }
        every(9) { $0.maybeWag() }
        every(30) { $0.place() }          // the Dock grows/shrinks as apps open and quit
    }

    /// (Re)creates the dog view at the current size.
    private func buildDog() {
        guard let panel else { return }
        let dog = SpriteDog(scale: settings.dogScale)
        dog.onClick = { [weak self] in self?.click() }
        dog.onDrag = { [weak self] d in self?.drag(by: d) }
        // Two (or more) quick clicks: start or stop a focus session.
        dog.onDoubleClick = { [weak self] in
            guard let self else { return }
            self.chime.stop()
            self.wakeIfAsleep()
            if self.focus.isRunning { self.focus.stop() } else { self.settings.startFocus(on: self.focus) }
        }
        dog.onBadgeClick = { [weak self] in self?.onBadgeClick() }
        dog.onBarClick = { [weak self, weak dog] in if let dog { self?.onBarClick(dog.barAnchor) } }
        dog.reduceMotion = settings.reduceMotion
        dog.setAccessory(settings.accessory == .none ? nil : settings.accessory.rawValue)
        if let old = self.dog { dog.mood = old.mood }
        shownNote = nil
        dog.onDragEnd = { [weak self] in self?.settings.customOrigin = self?.panel?.frame.origin }
        dog.setCoat(settings.coat)
        let bottomLeft = panel.frame.origin
        panel.setContentSize(dog.frame.size)
        panel.setFrameOrigin(bottomLeft)
        panel.contentView = dog
        self.dog = dog
        if focus.isRunning { dog.showFocusBar(total: focus.duration, remaining: focus.remaining); updateFocusText() }
    }

    func applyScale() {
        buildDog()
        place()
    }

    // MARK: Focus sessions

    private func sessionStarted(_ mode: FocusTimer.Mode, total: TimeInterval, remaining: TimeInterval) {
        dog?.showFocusBar(total: total, remaining: remaining)
        updateFocusText()
        let minutes = Int((remaining / 60).rounded())
        let round = focus.session.map { " · round \($0.roundsDone + 1) of ~\($0.plannedRounds)" } ?? ""
        if mode == .focus {
            dog?.say("Focus: \(minutes) min")
            // In a session the first round gets the card; later rounds just a chime and a word.
            if focus.session == nil || focus.session?.roundsDone == 0 {
                let until = focus.session.map { " until \($0.endsAt.formatted(date: .omitted, time: .shortened))" } ?? ""
                hud.show(icon: "timer", tint: [.orange, .pink], title: "Focus · \(minutes) min\(round)",
                         message: (oneThingText().map { "On: \($0)" } ?? "I'll keep watch. You've got this.")
                            + (focus.session != nil ? " Session\(until)." : ""),
                         buttons: [.init(title: focus.session != nil ? "End session" : "Stop") { [weak self] in self?.focus.stop() },
                                   .init(title: "+5m") { [weak self] in self?.focus.extend(minutes: 5) }],
                         dismissAfter: 5)
            }
        } else {
            dog?.say(minutes >= 10 ? "Long break: \(minutes) min ☕️" : "Break: \(minutes) min ☕️")
        }
        play("Tink")
    }

    /// The end of a whole session: the gentle alarm and a little celebration.
    private func sessionOver(rounds: Int, finished: Bool) {
        sessionJustEnded = finished
        guard finished else { return }
        wakeIfAsleep()
        dog?.wag(times: 6)
        dog?.burstHearts()
        play("Glass")
        dog?.say("Session done! 🎉", seconds: 5)
        hud.show(icon: "checkmark.seal.fill", tint: [.green], title: "Session done 🎉",
                 message: "\(rounds) focus round\(rounds == 1 ? "" : "s"). Go stretch, you earned it.",
                 buttons: [.init(title: "Thanks!") {}], dismissAfter: 20)
    }

    /// The end of one round. Inside a session the next round starts on its own.
    private func roundEnded(_ mode: FocusTimer.Mode, finished: Bool, continuing: Bool) {
        if continuing {
            wakeIfAsleep()
            dog?.wag(times: 3)
            if mode == .focus {
                let next = focus.session.map { $0.roundsDone % $0.longEvery == 0 ? $0.longBreak : $0.shortBreak } ?? settings.breakMinutes
                hud.show(icon: "cup.and.saucer.fill", tint: [.pink], title: "Break · \(next) min",
                         message: "Round done. Look away from the screen, I'll call you back.",
                         buttons: [.init(title: "Skip break") { [weak self] in self?.focus.skipBreak() },
                                   .init(title: "End session") { [weak self] in self?.focus.stop() }],
                         dismissAfter: 8)
            } else {
                hud.show(icon: "timer", tint: [.orange], title: "Back to focus 🐾",
                         message: oneThingText().map { "On: \($0)" } ?? "Next round, here we go.",
                         buttons: [.init(title: "End session") { [weak self] in self?.focus.stop() }],
                         dismissAfter: 6)
            }
            return
        }
        if sessionJustEnded { sessionJustEnded = false; dog?.hideFocusBar(); shownNote = nil; return }
        sessionEnded(mode, finished: finished)
    }

    private func sessionEnded(_ mode: FocusTimer.Mode, finished: Bool) {
        dog?.hideFocusBar()
        shownNote = nil
        guard finished else { dog?.say("Stopped"); return }
        wakeIfAsleep()
        dog?.wag(times: 5)
        play("Glass")
        if mode == .focus {
            dog?.say("Done! Break time 🐾", seconds: 5)
            hud.show(icon: "cup.and.saucer.fill", tint: [.pink, .purple], title: "Nice work!",
                     message: "Time for a break. Your eyes will appreciate it.",
                     buttons: [.init(title: "Start \(settings.breakMinutes)-min break", prominent: true) { [weak self] in
                                   guard let self else { return }
                                   self.focus.start(minutes: self.settings.breakMinutes, mode: .rest) },
                               .init(title: "+1m") { [weak self] in self?.focus.start(minutes: 1) },
                               .init(title: "+5m") { [weak self] in self?.focus.start(minutes: 5) },
                               .init(title: "+15m") { [weak self] in self?.focus.start(minutes: 15) }],
                     dismissAfter: 20)
        } else {
            dog?.say("Back to it? 🐾", seconds: 4)
            hud.show(icon: "sparkles", tint: [.blue, .purple], title: "Break's over",
                     message: "Ready for another round?",
                     buttons: [.init(title: "Start focus", prominent: true) { [weak self] in
                                   guard let self else { return }
                                   self.settings.startFocus(on: self.focus) },
                               .init(title: "Not now") {}],
                     dismissAfter: 15)
        }
    }

    // MARK: Daily moments

    private func present(_ moment: DailyMoments.Moment) -> Bool {
        guard isVisible, !focus.isRunning, !isQuiet() else { return false }
        switch moment {
        case .morning:
            guard let weather else { return false }
            guard let f = weather.today, let line = weather.morningLine else {
                if weather.cityName != nil { Task { await weather.refresh() } }
                return false                       // try again once the forecast is in
            }
            dog?.wag(times: 3)
            hud.show(icon: f.symbol, tint: [.orange, .yellow], title: OverviewPane.greeting(),
                     message: line, buttons: [.init(title: "Thanks!") {}], dismissAfter: 10)
        case .birthday:
            dog?.wag(times: 8)
            play("Pop")
            let name = PersonalContent.shared.name.map { ", \($0)" } ?? ""
            hud.show(icon: "birthday.cake.fill", tint: [.pink, .orange], title: "Happy birthday\(name)! 🎂",
                     message: "Today is all about you. Extra treats for everyone 🐾",
                     buttons: [.init(title: "🥳", prominent: true) {}], dismissAfter: 30)
        case .anniversary:
            guard let line = PersonalContent.shared.anniversaryToday else { return false }
            dog?.wag(times: 6)
            play("Pop")
            let from = PersonalContent.shared.partner.map { "From \($0), with love." } ?? "Lots of love today."
            hud.show(icon: "heart.fill", tint: [.pink, .red], title: line, message: from,
                     buttons: [.init(title: "❤️", prominent: true) {}], dismissAfter: 30)
        case .note:
            guard let note = PersonalContent.shared.noteForToday else { return false }
            dog?.wag(times: 5)
            play("Pop")
            hud.show(icon: "envelope.open.fill", tint: [.pink, .red], title: "A note for you 💌",
                     message: note, buttons: [.init(title: "❤️", prominent: true) {}], dismissAfter: 30)
        case .evening:
            stats?.sample()
            let keys = stats?.todayTotal ?? 0
            guard keys > 200 || focus.completedToday > 0 else { return false }   // she wasn't working today
            var parts: [String] = []
            if focus.completedToday > 0 { parts.append("\(focus.completedToday) focus session\(focus.completedToday == 1 ? "" : "s")") }
            if focus.breaksToday > 0 { parts.append("\(focus.breaksToday) break\(focus.breaksToday == 1 ? "" : "s")") }
            parts.append("\(keys.formatted()) keys")
            dog?.wag(times: 4)
            hud.show(icon: "moon.stars.fill", tint: [.indigo, .purple], title: "That's a wrap for today 🐾",
                     message: parts.joined(separator: " · ") + ". Proud of you!",
                     buttons: [.init(title: "Open dashboard") { [weak self] in self?.openDashboard() },
                               .init(title: "Good night") {}],
                     dismissAfter: 20)
        }
        return true
    }

    // MARK: Position

    /// Her spot if she dragged him, otherwise on the Dock's top edge just left of the Trash.
    @objc func place() {
        guard !transitioning, isVisible, let panel, let origin = restingOrigin() else { return }
        panel.setFrameOrigin(origin)
    }

    /// Where he lies: her spot if she dragged him, otherwise on the Dock just left of the Trash.
    private func restingOrigin() -> CGPoint? {
        guard let screen = NSScreen.screens.first, let panel else { return nil }
        if let custom = settings.customOrigin, NSScreen.screens.contains(where: { $0.frame.insetBy(dx: -20, dy: -20).contains(custom) }) {
            return custom
        }
        let visible = screen.visibleFrame
        let trashX = DockGeometry.trashCenterX(on: screen)
        let size = dog?.size ?? SpriteDog.baseSize
        let canvas = panel.frame.size
        let x = min(max(trashX - size.width / 2 - 26, visible.minX), visible.maxX - canvas.width)
        return CGPoint(x: x - 20, y: visible.minY - (dog?.barArea ?? 26) - 4)
    }

    func resetPosition() {
        settings.customOrigin = nil
        place()
    }

    private func drag(by delta: CGSize) {
        guard let panel else { return }
        panel.setFrameOrigin(CGPoint(x: panel.frame.minX + delta.width, y: panel.frame.minY + delta.height))
    }

    // MARK: Behaviour

    private func click() {
        chime.stop()
        guard let dog else { return }
        // A click on him while he dozes wakes him and still opens the menu (it used to only wake
        // him, so after a while of reading or watching in another app the first click did nothing).
        wakeIfAsleep()
        busyUntil = Date().addingTimeInterval(0.8)
        dog.wag(times: 1)
        onTap()
    }

    /// Front paws tap along as she types: one paw per key, alternating, back down when she stops.
    /// Reads the system keystroke counter (how many, never which): no permission needed.
    private func followTyping() {
        guard isVisible, !transitioning, !asleep, !reduceMotion, let dog else { return }
        let now = Self.keyCount()
        defer { lastKeyCount = now }
        if now > lastKeyCount {
            lastTypedAt = Date()
            dog.show(nextPawIsLeft ? .typeLeft : .typeRight)
            nextPawIsLeft.toggle()
            if !typingFast { setTypingRate(fast: true) }
        } else if dog.pose == .typeLeft || dog.pose == .typeRight, Date().timeIntervalSince(lastTypedAt) > 0.25 {
            dog.show(dog.restPose)
        } else if typingFast, Date().timeIntervalSince(lastTypedAt) > 3 {
            setTypingRate(fast: false)
        }
    }

    @ObservationIgnored private var typingTimer: Timer?
    @ObservationIgnored private var typingFast = false

    /// 12 checks a second while she types, 1 a second when she doesn't.
    private func setTypingRate(fast: Bool) {
        typingFast = fast
        typingTimer?.invalidate()
        let interval = fast ? 1.0 / 12 : 1.0
        let t = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.followTyping() }
        }
        t.tolerance = fast ? 0.02 : 0.3
        typingTimer = t
    }

    @objc private func frontChanged() {
        // Give the app a moment to finish entering or leaving full screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.hideDuringFullScreen() }
    }

    /// The pill under him: the timer (and her one thing) while a session runs, otherwise
    /// just her one thing for today, if she set one.
    func updateFocusText() {
        guard let dog, !transitioning, isVisible else { return }
        dog.reduceMotion = reduceMotion
        let task = oneThingText()
        if focus.isRunning {
            shownNote = nil
            let s = Int(focus.remaining.rounded(.up))
            let time = String(format: "%d:%02d", s / 60, s % 60)
            dog.setFocusText(task.map { "\(time) · \($0)" } ?? time)
        } else if let task, settings.showOneThing {
            if shownNote != task { shownNote = task; dog.showNotePill(task) }
        } else if shownNote != nil {
            shownNote = nil
            dog.hideFocusBar()
        }
    }

    private func checkIdle() {
        guard isVisible, let dog else { return }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        if !asleep, idle >= (sleepAfterOverride ?? sleepAfter), !focus.isRunning {
            asleep = true
            dog.show(.asleep)
            if !reduceMotion { dog.showZzz(true); dog.breathe(true) }
        } else if asleep, idle < 3 {
            wakeIfAsleep()
        }
        if idle < 5 { moments.check() }
    }

    @discardableResult
    func wakeIfAsleep() -> Bool {
        guard asleep else { return false }
        asleep = false
        dog?.showZzz(false); dog?.breathe(false)
        if let dog { dog.show(dog.restPose) }
        return true
    }

    private var isTyping: Bool { Date().timeIntervalSince(lastTypedAt) < 1.5 }

    private func maybeBlink() {
        guard isVisible, !asleep, !isTyping, Date() >= busyUntil, Bool.random(), let dog, dog.pose == .awake, dog.mood == .normal else { return }
        dog.show(.blink)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self, !self.asleep, self.dog?.pose == .blink else { return }
            if let dog = self.dog { dog.show(dog.restPose) }
        }
    }

    private func maybeWag() {
        guard isVisible, !asleep, !isTyping, !reduceMotion, Date() >= busyUntil, Double.random(in: 0..<1) < 0.35, let dog, dog.pose == dog.restPose else { return }
        dog.wag()
    }

    /// Our own synthesized sounds: "Pop" = hi, "Tink" = session starts, "Glass" = gentle ~8 s alarm.
    func play(_ name: String) {
        guard settings.soundsOn, !isQuiet() || name == "Glass" else { return }
        switch name {
        case "Pop": chime.softPop()
        case "Tink": chime.start()
        case "Glass": chime.alarm()
        case "Woof": chime.woof()
        case "Goodnight": chime.sleepyBark()
        case "Poof": chime.poof()
        case "Bark": chime.happyBarks()
        default: NSSound(named: NSSound.Name(name))?.play()
        }
    }

    private static func keyCount() -> UInt32 {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
    }

    /// Steps aside while a full-screen app (a video, a presentation) is in front.
    private func hideDuringFullScreen() {
        guard isVisible, let panel else { return }
        let full = Self.frontAppIsFullScreen()
        if full, !hiddenForFullScreen {
            hiddenForFullScreen = true
            panel.orderOut(nil)
        } else if !full, hiddenForFullScreen {
            hiddenForFullScreen = false
            panel.orderFrontRegardless()
        }
    }

    /// True when the frontmost app has a normal-level window covering a whole screen.
    /// Reads window bounds only (no window contents, no permission needed).
    private static func frontAppIsFullScreen() -> Bool {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        let screens = NSScreen.screens.map(\.frame.size)
        return list.contains { w in
            guard (w[kCGWindowOwnerPID as String] as? Int32) == pid,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
            return screens.contains { $0.width == b["Width"] && $0.height == b["Height"] }
        }
    }

    // MARK: Menu actions

    /// Put to bed: a slightly sad face (he knows it's time), then POOF, a cartoon cloud,
    /// and he's gone. Wake up: POOF, right where he was, and out he comes, happy.
    func toggleVisible() {
        guard !transitioning else { return }
        isVisible ? putToBed() : wakeUp()
    }

    private func putToBed() {
        guard let panel, let dog else { return }
        isVisible = false
        wakeIfAsleep()
        bedOrigin = panel.frame.origin
        play("Goodnight")
        guard !reduceMotion else { panel.orderOut(nil); return }
        transitioning = true
        hud.hide()
        dog.hideFocusBar()
        shownNote = nil
        dog.show(.sad)
        dog.say("Okay… night night 🌙", seconds: 1.5)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
            self?.play("Poof")
            dog.poof(appearing: false) {
                panel.orderOut(nil)
                dog.show(.awake)
                dog.setTucked(false)
                self?.transitioning = false
            }
        }
    }

    private func wakeUp() {
        guard let panel, let dog else { return }
        isVisible = true
        // Back exactly where he was put to bed (if that spot is still on a screen).
        let frameAt: (CGPoint) -> CGRect = { CGRect(origin: $0, size: panel.frame.size) }
        if let spot = bedOrigin, NSScreen.screens.contains(where: { $0.frame.intersects(frameAt(spot)) }) {
            panel.setFrameOrigin(spot)
        } else if let home = restingOrigin() {
            panel.setFrameOrigin(home)
        }
        dog.show(.awake)
        guard !reduceMotion else { panel.orderFrontRegardless(); play("Bark"); return }
        transitioning = true
        dog.setTucked(true)
        panel.orderFrontRegardless()
        play("Poof")
        dog.poof(appearing: true) { [weak self] in
            self?.play("Bark")
            dog.wag(times: 6)
            dog.burstHearts()
            dog.say("I'm back! 🐾", seconds: 2)
            self?.transitioning = false
            self?.shownNote = nil
            self?.updateFocusText()
        }
    }

    func applyCoat() { dog?.setCoat(settings.coat) }

    /// During calls he (and his banners) are left out of screen sharing and recordings;
    /// the rest of the time he shows up in screenshots like any window.
    func setCaptureHidden(_ hidden: Bool) {
        panel?.sharingType = hidden ? .none : .readOnly
        hud.captureHidden = hidden
    }

    func applyAccessory() { dog?.setAccessory(settings.accessory == .none ? nil : settings.accessory.rawValue) }

    /// Shows a card unless he's keeping quiet (calls, focus mode). Returns whether it showed.
    @discardableResult
    func card(icon: String, tint: [Color], title: String, message: String,
              buttons: [HUD.Button], dismissAfter: TimeInterval = 10, evenIfQuiet: Bool = false) -> Bool {
        guard evenIfQuiet || (!isQuiet() && !onlyMessages()) else { return false }
        hud.show(icon: icon, tint: tint, title: title, message: message, buttons: buttons, dismissAfter: dismissAfter)
        return true
    }

    private func every(_ seconds: TimeInterval, _ body: @escaping @MainActor (StageController) -> Void) {
        let t = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self { body(self) } }
        }
        t.tolerance = seconds * 0.25
        timers.append(t)
    }
}

/// Estimates where the Trash is. macOS doesn't expose the Dock's frame without the
/// Accessibility permission, so this counts the Dock's icons from its own settings
/// (pinned apps, running apps that aren't pinned, recent apps, folders, Trash).
enum DockGeometry {
    @MainActor
    static func trashCenterX(on screen: NSScreen) -> CGFloat {
        let dock = UserDefaults(suiteName: "com.apple.dock")
        let tile = CGFloat(dock?.double(forKey: "tilesize") ?? 0) > 0 ? CGFloat(dock!.double(forKey: "tilesize")) : 48
        let pinned = (dock?.array(forKey: "persistent-apps") as? [[String: Any]]) ?? []
        let pinnedIDs = Set(pinned.compactMap { (($0["tile-data"] as? [String: Any])?["bundle-identifier"] as? String) })
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !pinnedIDs.contains($0.bundleIdentifier ?? "")
        }.count
        let showsRecents = dock?.object(forKey: "show-recents") as? Bool ?? true
        let recents = showsRecents ? min((dock?.array(forKey: "recent-apps") ?? []).count, 3) : 0
        let others = (dock?.array(forKey: "persistent-others") ?? []).count
        let icons = CGFloat(pinned.count + running + recents + others + 1)          // + Trash
        let separators: CGFloat = (recents > 0 || running > 0 ? 1 : 0) + 1
        let width = icons * (tile + 4) + separators * 12 + 16
        let mid = screen.frame.midX
        return min(mid + width / 2 - 8 - tile / 2 - 2, screen.visibleFrame.maxX - tile)
    }
}
