import Foundation

/// The full-screen "focus screen" she can pick in Settings → Focus. Off by default.
enum FocusScreenStyle: String, CaseIterable, Identifiable {
    case off, arc, bassotto, flip, minimal
    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: "Off"
        case .arc: "Arc"
        case .bassotto: "Bassotto"
        case .flip: "Flip"
        case .minimal: "Minimal"
        }
    }

    /// The templates (everything but Off).
    static var templates: [FocusScreenStyle] { allCases.filter { $0 != .off } }
}

/// What a focus screen shows at a given second. A plain value, so the same views draw the
/// live screen, the Settings thumbnails and the previews.
struct FocusFace: Equatable {
    /// Seconds left in the round.
    var seconds: Int
    /// The round's full length in seconds (for the arc).
    var total: Int
    var isBreak: Bool
    /// "Round 2 of 8", in a session.
    var round: String?
    /// Today's one thing, if she set one and it isn't done yet.
    var oneThing: String? = nil

    /// 0…1, how much of the round is left.
    var fractionLeft: Double { total > 0 ? min(1, max(0, Double(seconds) / Double(total))) : 0 }
    var minutes: Int { seconds / 60 }
    var secs: Int { seconds % 60 }
    var clock: String { String(format: "%02d:%02d", minutes, secs) }

    static let sample = FocusFace(seconds: 20 * 60 + 14, total: 25 * 60, isBreak: false, round: "Round 2 of 8", oneThing: "Finish the moodboard")
    static let sampleBreak = FocusFace(seconds: 4 * 60 + 32, total: 5 * 60, isBreak: true, round: "Round 2 of 8")
}

/// The colour she picks for the Minimal screen: a soft glow in the middle fading to white.
enum MinimalTint: String, CaseIterable, Identifiable {
    case sage, blush, sky, lavender, butter, peach
    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    /// The glow at the centre (kept light: it's a background).
    var core: UInt32 {
        switch self {
        case .sage: 0xCFE6C9
        case .blush: 0xF4D3D8
        case .sky: 0xCFE1F2
        case .lavender: 0xE0D8F1
        case .butter: 0xF4E9C2
        case .peach: 0xF7DACA
        }
    }

    /// Text and buttons: a deep shade of the same colour.
    var ink: UInt32 {
        switch self {
        case .sage: 0x2A4434
        case .blush: 0x5C3039
        case .sky: 0x23405C
        case .lavender: 0x3E3463
        case .butter: 0x524520
        case .peach: 0x5C3627
        }
    }
}

/// The colour she picks for the Arc and Bassotto screens: a three-stop gradient plus a glow.
enum ScreenTint: String, CaseIterable, Identifiable {
    case rose, terracotta, lavender, ocean, sage, sunset, midnight
    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    /// Light to deep.
    var gradient: [UInt32] {
        switch self {
        case .rose: [0xE6B4B1, 0xD49AA1, 0xBC8194]
        case .terracotta: [0xEE9B86, 0xDD7A64, 0xC2604C]
        case .lavender: [0xCDB8E3, 0xB09AD2, 0x8F7BB8]
        case .ocean: [0xA9CBE6, 0x85AED6, 0x6489BC]
        case .sage: [0xB9D3B0, 0x97BA92, 0x739D78]
        case .sunset: [0xF5C08A, 0xEE9C78, 0xD9797A]
        case .midnight: [0x5B5F8C, 0x43466E, 0x2D2F4F]
        }
    }

    /// A deeper glow pooled in one corner.
    var glow: UInt32 {
        switch self {
        case .rose: 0xB57489
        case .terracotta: 0xA94E3E
        case .lavender: 0x7D69A8
        case .ocean: 0x4F73A6
        case .sage: 0x5E8466
        case .sunset: 0xC9606E
        case .midnight: 0x7A7FB8
        }
    }
}
