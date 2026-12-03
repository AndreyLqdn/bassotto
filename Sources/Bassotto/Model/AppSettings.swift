import AppKit
import Observation

/// What happens when she clicks the dog. (A double-click always opens the quick menu.)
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

/// How much he moves. Her own choice in Settings, independent of the macOS setting
/// unless she picks "Like macOS".
enum MotionPreference: String, CaseIterable, Identifiable {
    case full, reduced, system
    var id: String { rawValue }
    var label: String {
        switch self {
        case .full: "Full (wags, typing paws, Zzz)"
        case .reduced: "Reduced (calm, no animations)"
        case .system: "Like macOS (Accessibility setting)"
        }
    }
}

/// Things he can wear (overlay drawings in Sprites/acc-<id>).
enum Accessory: String, CaseIterable, Identifiable {
    case none, bandana, partyhat, flowers, bow, beanie
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: "Nothing"
        case .bandana: "Bandana"
        case .partyhat: "Party hat"
        case .flowers: "Daisy crown"
        case .bow: "Bow"
        case .beanie: "Beanie"
        }
    }
    var symbol: String {
        switch self {
        case .none: "circle.slash"
        case .bandana: "triangle.fill"
        case .partyhat: "party.popper.fill"
        case .flowers: "camera.macro"
        case .bow: "gift.fill"
        case .beanie: "snowflake"
        }
    }
}

/// Preferences, saved in UserDefaults. Everything stays on this Mac.
@MainActor
@Observable
final class AppSettings {
    private let defaults = UserDefaults.standard

    var dogName: String { didSet { defaults.set(dogName, forKey: "dogName") } }
    var coat: Coat { didSet { defaults.set(coat.rawValue, forKey: "coat") } }
    var accessory: Accessory { didSet { defaults.set(accessory.rawValue, forKey: "accessory") } }
    var clickAction: ClickAction { didSet { defaults.set(clickAction.rawValue, forKey: "clickAction") } }
    var focusMinutes: Int { didSet { defaults.set(focusMinutes, forKey: "focusMinutes") } }
    var soundsOn: Bool { didSet { defaults.set(soundsOn, forKey: "soundsOn") } }
    var motion: MotionPreference { didSet { defaults.set(motion.rawValue, forKey: "motion") } }
    var breakMinutes: Int { didSet { defaults.set(breakMinutes, forKey: "breakMinutes") } }
    /// Pomodoro sessions: how long a session runs (0 = just one round), the long break and how often.
    var sessionMinutes: Int { didSet { defaults.set(sessionMinutes, forKey: "sessionMinutes") } }
    var longBreakMinutes: Int { didSet { defaults.set(longBreakMinutes, forKey: "longBreakMinutes") } }
    var longBreakEvery: Int { didSet { defaults.set(longBreakEvery, forKey: "longBreakEvery") } }
    /// The full-screen focus screen that opens when a focus round starts (Off = never).
    var focusScreen: FocusScreenStyle { didSet { defaults.set(focusScreen.rawValue, forKey: "focusScreen") } }
    var minimalTint: MinimalTint { didSet { defaults.set(minimalTint.rawValue, forKey: "minimalTint") } }
    var arcTint: ScreenTint { didSet { defaults.set(arcTint.rawValue, forKey: "arcTint") } }
    var bassottoTint: ScreenTint { didSet { defaults.set(bassottoTint.rawValue, forKey: "bassottoTint") } }
    /// When the end-of-day summary appears.
    var eveningHour: Int { didSet { defaults.set(eveningHour, forKey: "eveningHour") } }
    /// When he starts getting tired (winding down an hour before) and goes to bed.
    var bedtimeHour: Int { didSet { defaults.set(bedtimeHour, forKey: "bedtimeHour") } }
    /// Care reminders (0 = off).
    var waterEvery: Int { didSet { defaults.set(waterEvery, forKey: "waterEvery") } }
    var stretchAfter: Int { didSet { defaults.set(stretchAfter, forKey: "stretchAfter") } }
    var eyeBreaks: Bool { didSet { defaults.set(eyeBreaks, forKey: "eyeBreaks") } }
    /// Stay quiet (no sounds, no reminders) while the microphone is in use.
    var quietDuringCalls: Bool { didSet { defaults.set(quietDuringCalls, forKey: "quietDuringCalls") } }
    /// A heads-up a few minutes before calendar events.
    var meetingHeadsUp: Bool { didSet { defaults.set(meetingHeadsUp, forKey: "meetingHeadsUp") } }
    /// Show today's one thing in a little pill under him.
    var showOneThing: Bool { didSet { defaults.set(showOneThing, forKey: "showOneThing") } }
    /// Also write it next to the paw in the menu bar (off by default: on a crowded menu bar
    /// next to the notch, macOS hides items that are too wide).
    var oneThingInMenuBar: Bool { didSet { defaults.set(oneThingInMenuBar, forKey: "oneThingInMenuBar") } }
    var meetingLeadMinutes: Int { didSet { defaults.set(meetingLeadMinutes, forKey: "meetingLeadMinutes") } }
    /// Share an approximate location with her person (for the distance between you).
    var shareLocation: Bool { didSet { defaults.set(shareLocation, forKey: "shareLocation") } }
    /// How big he is (1 = normal). The drawings stay sharp up to 2×.
    var dogScale: Double { didSet { defaults.set(dogScale, forKey: "dogScale") } }
    /// Where she dragged him (window origin, screen points). nil = his spot on the Dock by the Trash.
    var customOrigin: CGPoint? {
        didSet {
            if let p = customOrigin { defaults.set([p.x, p.y], forKey: "customOrigin") } else { defaults.removeObject(forKey: "customOrigin") }
        }
    }

    /// The effective motion setting.
    var reduceMotion: Bool {
        switch motion {
        case .full: false
        case .reduced: true
        case .system: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }
    }

    init() {
        dogName = defaults.string(forKey: "dogName") ?? ""
        coat = Coat(rawValue: defaults.string(forKey: "coat") ?? "") ?? .cream
        accessory = Accessory(rawValue: defaults.string(forKey: "accessory") ?? "") ?? .none
        clickAction = ClickAction(rawValue: defaults.string(forKey: "clickAction") ?? "") ?? .greet
        focusMinutes = Self.int(defaults, "focusMinutes", 25)
        soundsOn = defaults.object(forKey: "soundsOn") as? Bool ?? true
        motion = MotionPreference(rawValue: defaults.string(forKey: "motion") ?? "") ?? .full
        breakMinutes = Self.int(defaults, "breakMinutes", 5)
        sessionMinutes = defaults.object(forKey: "sessionMinutes") as? Int ?? 120
        longBreakMinutes = Self.int(defaults, "longBreakMinutes", 15)
        longBreakEvery = Self.int(defaults, "longBreakEvery", 4)
        focusScreen = FocusScreenStyle(rawValue: defaults.string(forKey: "focusScreen") ?? "") ?? .off
        minimalTint = MinimalTint(rawValue: defaults.string(forKey: "minimalTint") ?? "") ?? .sage
        arcTint = ScreenTint(rawValue: defaults.string(forKey: "arcTint") ?? "") ?? .rose
        bassottoTint = ScreenTint(rawValue: defaults.string(forKey: "bassottoTint") ?? "") ?? .terracotta
        eveningHour = Self.int(defaults, "eveningHour", 18)
        bedtimeHour = Self.int(defaults, "bedtimeHour", 23)
        waterEvery = defaults.object(forKey: "waterEvery") as? Int ?? 60
        stretchAfter = defaults.object(forKey: "stretchAfter") as? Int ?? 50
        eyeBreaks = defaults.object(forKey: "eyeBreaks") as? Bool ?? false
        quietDuringCalls = defaults.object(forKey: "quietDuringCalls") as? Bool ?? true
        meetingHeadsUp = defaults.object(forKey: "meetingHeadsUp") as? Bool ?? false
        showOneThing = defaults.object(forKey: "showOneThing") as? Bool ?? true
        oneThingInMenuBar = defaults.object(forKey: "oneThingInMenuBar") as? Bool ?? false
        meetingLeadMinutes = Self.int(defaults, "meetingLeadMinutes", 5)
        shareLocation = defaults.object(forKey: "shareLocation") as? Bool ?? true
        let scale = defaults.double(forKey: "dogScale")
        dogScale = scale > 0 ? scale : 1
        if let xy = defaults.array(forKey: "customOrigin") as? [Double], xy.count == 2 {
            customOrigin = CGPoint(x: xy[0], y: xy[1])
        }
    }

    /// Starts focus the way she likes it: a session of `sessionMinutes`, or a single round.
    @MainActor
    func startFocus(on focus: FocusTimer, sessionMinutes override: Int? = nil) {
        let total = override ?? sessionMinutes
        if total > focusMinutes {
            focus.startSession(totalMinutes: total, focus: focusMinutes, shortBreak: breakMinutes,
                               longBreak: longBreakMinutes, longEvery: longBreakEvery)
        } else {
            focus.start(minutes: focusMinutes)
        }
    }

    private static func int(_ d: UserDefaults, _ key: String, _ fallback: Int) -> Int {
        let v = d.integer(forKey: key)
        return v > 0 ? v : fallback
    }
}
