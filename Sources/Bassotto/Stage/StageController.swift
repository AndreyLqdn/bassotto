import AppKit
import Observation

/// The dog rests on the Dock near the Trash. While you use the Mac he's awake and blinks
/// now and then; after a while without input he falls asleep (Zzz, slow breathing) and
/// wakes on your next input. Tap him for a little greeting.
@MainActor
@Observable
final class StageController: NSObject {
    private(set) var isVisible = true
    var coat: Coat = Coat(rawValue: UserDefaults.standard.string(forKey: "coat") ?? "") ?? .cream {
        didSet {
            UserDefaults.standard.set(coat.rawValue, forKey: "coat")
            dog?.setCoat(coat.color)
        }
    }

    @ObservationIgnored private let sleepAfter: TimeInterval = 600
    @ObservationIgnored private var panel: StagePanel?
    @ObservationIgnored private var dog: SpriteDog?
    @ObservationIgnored private var timers: [Timer] = []
    @ObservationIgnored private var asleep = false
    @ObservationIgnored private var busyUntil = Date.distantPast       // blink/greet in progress

    /// Room above the dog for the Zzz and the hop.
    private static let stageSize = CGSize(width: SpriteDog.size.width + 40, height: SpriteDog.size.height + 44)

    func start() {
        let panel = StagePanel(size: Self.stageSize)
        let dog = SpriteDog(frame: CGRect(origin: .zero, size: Self.stageSize))
        dog.onBoop = { [weak self] in self?.boop() }
        dog.setCoat(coat.color)
        panel.contentView = dog
        self.panel = panel
        self.dog = dog
        place()
        panel.orderFrontRegardless()

        NotificationCenter.default.addObserver(self, selector: #selector(place),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        every(2) { $0.checkIdle() }
        every(3.5) { $0.maybeBlink() }
        every(30) { $0.place() }          // the Dock grows/shrinks as apps open and quit
    }

    // MARK: Position: on the Dock's top edge, just left of the Trash

    @objc private func place() {
        guard let screen = NSScreen.screens.first, let panel else { return }
        let visible = screen.visibleFrame
        let trashX = DockGeometry.trashCenterX(on: screen)
        let x = min(max(trashX - SpriteDog.size.width / 2 - 26, visible.minX), visible.maxX - Self.stageSize.width)
        // The sprite's bottom line sits a few points into the Dock so the paws rest on its edge.
        panel.setFrameOrigin(CGPoint(x: x - 20, y: visible.minY - 4))
    }

    // MARK: Behaviour

    private func checkIdle() {
        guard isVisible, let dog else { return }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        if !asleep, idle >= sleepAfter {
            asleep = true
            dog.show(.asleep); dog.showZzz(true); dog.breathe(true)
        } else if asleep, idle < 3 {
            wake()
        }
    }

    private func wake() {
        asleep = false
        dog?.showZzz(false); dog?.breathe(false)
        dog?.show(.awake)
        dog?.hop()
    }

    private func maybeBlink() {
        guard isVisible, !asleep, Date() >= busyUntil, Bool.random(), let dog else { return }
        dog.show(.blink)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
            guard let self, !self.asleep, Date() >= self.busyUntil else { return }
            self.dog?.show(.awake)
        }
    }

    private func boop() {
        guard let dog else { return }
        if asleep { wake(); return }
        busyUntil = Date().addingTimeInterval(1.2)
        dog.show(.greet)
        dog.hop()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, !self.asleep else { return }
            self.dog?.show(.awake)
        }
    }

    // MARK: Menu actions

    func toggleVisible() {
        isVisible.toggle()
        if isVisible { place(); panel?.orderFrontRegardless() } else { panel?.orderOut(nil) }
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
