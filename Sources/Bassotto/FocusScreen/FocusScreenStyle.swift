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
