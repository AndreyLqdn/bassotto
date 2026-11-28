import AppKit
import Observation

/// What happens when she clicks the dog.
enum ClickAction: String, CaseIterable, Identifiable {
    case greet, focus, dashboard
    var id: String { rawValue }
    var label: String {
        switch self {
        case .greet: "Say hi (he wags his tail)"
        case .focus: "Start / stop a focus session"
        case .dashboard: "Open the dashboard"
        }
    }
}

/// Preferences, saved in UserDefaults. Everything stays on this Mac.
@MainActor
@Observable
final class AppSettings {
    private let defaults = UserDefaults.standard

    var coat: Coat { didSet { defaults.set(coat.rawValue, forKey: "coat") } }
    var clickAction: ClickAction { didSet { defaults.set(clickAction.rawValue, forKey: "clickAction") } }
    var focusMinutes: Int { didSet { defaults.set(focusMinutes, forKey: "focusMinutes") } }
    var soundsOn: Bool { didSet { defaults.set(soundsOn, forKey: "soundsOn") } }
    var breakMinutes: Int { didSet { defaults.set(breakMinutes, forKey: "breakMinutes") } }
    /// When the end-of-day summary appears.
    var eveningHour: Int { didSet { defaults.set(eveningHour, forKey: "eveningHour") } }
    /// How big he is (1 = normal). The drawings stay sharp up to 2×.
    var dogScale: Double { didSet { defaults.set(dogScale, forKey: "dogScale") } }
    /// Where she dragged him (window origin, screen points). nil = his spot on the Dock by the Trash.
    var customOrigin: CGPoint? {
        didSet {
            if let p = customOrigin { defaults.set([p.x, p.y], forKey: "customOrigin") } else { defaults.removeObject(forKey: "customOrigin") }
        }
    }

    init() {
        coat = Coat(rawValue: defaults.string(forKey: "coat") ?? "") ?? .cream
        clickAction = ClickAction(rawValue: defaults.string(forKey: "clickAction") ?? "") ?? .greet
        let minutes = defaults.integer(forKey: "focusMinutes")
        focusMinutes = minutes > 0 ? minutes : 25
        soundsOn = defaults.object(forKey: "soundsOn") as? Bool ?? true
        let brk = defaults.integer(forKey: "breakMinutes")
        breakMinutes = brk > 0 ? brk : 5
        let evening = defaults.integer(forKey: "eveningHour")
        eveningHour = evening > 0 ? evening : 18
        let scale = defaults.double(forKey: "dogScale")
        dogScale = scale > 0 ? scale : 1
        if let xy = defaults.array(forKey: "customOrigin") as? [Double], xy.count == 2 {
            customOrigin = CGPoint(x: xy[0], y: xy[1])
        }
    }
}
