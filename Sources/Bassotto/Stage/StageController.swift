import AppKit
import Observation

/// Puts the dog on screen and runs his behaviour. He stays put (on the Dock by the Trash,
/// or wherever she dragged him), blinks and wags now and then, falls asleep after a long
/// absence, and does her chosen action when clicked.
@MainActor
@Observable
final class StageController: NSObject {
    private(set) var isVisible = true

    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored let focus: FocusTimer
    @ObservationIgnored var openDashboard: () -> Void = {}

    @ObservationIgnored private let sleepAfter: TimeInterval = 600
    @ObservationIgnored private var panel: StagePanel?
    @ObservationIgnored private var dog: SpriteDog?
    @ObservationIgnored private var timers: [Timer] = []
    @ObservationIgnored private var asleep = false
    @ObservationIgnored private var busyUntil = Date.distantPast

    init(settings: AppSettings, focus: FocusTimer) {
        self.settings = settings
        self.focus = focus
    }

    func start() {
        let panel = StagePanel(size: SpriteDog.canvas)
        let dog = SpriteDog(frame: CGRect(origin: .zero, size: SpriteDog.canvas))
        dog.onClick = { [weak self] in self?.click() }
        dog.onDrag = { [weak self] d in self?.drag(by: d) }
        dog.onDragEnd = { [weak self] in self?.settings.customOrigin = self?.panel?.frame.origin }
        dog.setCoat(settings.coat.color)
        panel.contentView = dog
        self.panel = panel
        self.dog = dog
        place()
        panel.orderFrontRegardless()

        focus.onStart = { [weak self] total in
            self?.dog?.showFocusBar(total: total, remaining: total)
            self?.dog?.say("Focus: \(Int(total / 60)) min")
        }
        focus.onEnd = { [weak self] finished in
            self?.dog?.hideFocusBar()
            guard finished else { self?.dog?.say("Stopped"); return }
            self?.wakeIfAsleep()
            self?.dog?.show(.greet); self?.dog?.hop()
            self?.dog?.say("Done! Break time 🐾", seconds: 5)
            NSSound(named: "Glass")?.play()
            self?.busyUntil = Date().addingTimeInterval(2)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.dog?.show(.awake) }
        }

        NotificationCenter.default.addObserver(self, selector: #selector(place),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        every(2) { $0.checkIdle() }
        every(3.5) { $0.maybeBlink() }
        every(9) { $0.maybeWag() }
        every(30) { $0.place() }          // the Dock grows/shrinks as apps open and quit
    }

    // MARK: Position

    /// Her spot if she dragged him, otherwise on the Dock's top edge just left of the Trash.
    @objc func place() {
        guard let screen = NSScreen.screens.first, let panel else { return }
        if let custom = settings.customOrigin, NSScreen.screens.contains(where: { $0.frame.insetBy(dx: -20, dy: -20).contains(custom) }) {
            panel.setFrameOrigin(custom)
            return
        }
        let visible = screen.visibleFrame
        let trashX = DockGeometry.trashCenterX(on: screen)
        let x = min(max(trashX - SpriteDog.size.width / 2 - 26, visible.minX), visible.maxX - SpriteDog.canvas.width)
        panel.setFrameOrigin(CGPoint(x: x - 20, y: visible.minY - SpriteDog.barArea - 4))
    }

    func resetPosition() {
        settings.customOrigin = nil
        place()
        dog?.hop()
    }

    private func drag(by delta: CGSize) {
        guard let panel else { return }
        panel.setFrameOrigin(CGPoint(x: panel.frame.minX + delta.width, y: panel.frame.minY + delta.height))
    }

    // MARK: Behaviour

    private func click() {
        guard let dog else { return }
        if wakeIfAsleep() { return }
        switch settings.clickAction {
        case .greet:
            busyUntil = Date().addingTimeInterval(1.2)
            dog.show(.greet); dog.hop()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                guard let self, !self.asleep else { return }
                self.dog?.show(.awake)
            }
        case .focus:
            focus.toggle(minutes: settings.focusMinutes)
            dog.hop()
        case .dashboard:
            dog.hop()
            openDashboard()
        }
    }

    private func checkIdle() {
        guard isVisible, let dog else { return }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        if !asleep, idle >= sleepAfter, !focus.isRunning {
            asleep = true
            dog.show(.asleep); dog.showZzz(true); dog.breathe(true)
        } else if asleep, idle < 3 {
            wakeIfAsleep()
        }
    }

    @discardableResult
    private func wakeIfAsleep() -> Bool {
        guard asleep else { return false }
        asleep = false
        dog?.showZzz(false); dog?.breathe(false)
        dog?.show(.awake)
        dog?.hop()
        return true
    }

    private func maybeBlink() {
        guard isVisible, !asleep, Date() >= busyUntil, Bool.random(), let dog, dog.pose == .awake else { return }
        dog.show(.blink)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self, !self.asleep, self.dog?.pose == .blink else { return }
            self.dog?.show(.awake)
        }
    }

    private func maybeWag() {
        guard isVisible, !asleep, Date() >= busyUntil, Double.random(in: 0..<1) < 0.35, let dog, dog.pose == .awake else { return }
        dog.wag()
    }

    // MARK: Menu actions

    func toggleVisible() {
        isVisible.toggle()
        if isVisible { place(); panel?.orderFrontRegardless() } else { panel?.orderOut(nil) }
    }

    func applyCoat() { dog?.setCoat(settings.coat.color) }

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
