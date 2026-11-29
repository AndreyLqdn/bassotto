import Foundation

/// Pure bedtime logic: which part of the evening it is, and what the dog says.
struct Bedtime: Sendable {
    /// Part of the day relative to bedtime.
    enum Phase: Sendable, Equatable {
        /// Normal day.
        case awake
        /// The last 60 minutes before bedtime.
        case windingDown
        /// From bedtime until `wakeHour` (5:00).
        case bedtime
    }

    /// Hour (0–23) she should be in bed. Values outside the range are clamped.
    var bedtimeHour: Int = 23
    /// Hour the night ends and the dog wakes up again.
    var wakeHour: Int = 5

    init(bedtimeHour: Int = 23, wakeHour: Int = 5) {
        self.bedtimeHour = bedtimeHour
        self.wakeHour = wakeHour
    }

    /// The phase at `now`. Handles bedtimes after midnight (e.g. 1:00).
    func phase(at now: Date = Date(), calendar: Calendar = .current) -> Phase {
        let parts = calendar.dateComponents([.hour, .minute], from: now)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)

        let bed = Self.clampHour(bedtimeHour) * 60
        let wake = Self.clampHour(wakeHour) * 60
        let windDown = (bed - 60 + Self.day) % Self.day

        if Self.minute(minute, isIn: bed, wake) { return .bedtime }
        if Self.minute(minute, isIn: windDown, bed) { return .windingDown }
        return .awake
    }

    /// A friendly line for entering `phase`.
    static func line(for phase: Phase) -> String {
        switch phase {
        case .awake: "Good morning, sunshine! ☀️"
        case .windingDown: "It's getting late… 🥱"
        case .bedtime: "Bedtime! I'm going to sleep, you should too 🌙"
        }
    }

    /// The line to say if the phase changed from `old` to the one at `now`, else `nil`.
    func transitionLine(from old: Phase, at now: Date = Date(), calendar: Calendar = .current) -> String? {
        let new = phase(at: now, calendar: calendar)
        return new == old ? nil : Self.line(for: new)
    }

    // MARK: - Private

    private static let day = 24 * 60

    private static func clampHour(_ hour: Int) -> Int { min(max(hour, 0), 23) }

    /// Whether `minute` is in the half-open window [start, end), wrapping past midnight.
    private static func minute(_ minute: Int, isIn start: Int, _ end: Int) -> Bool {
        if start == end { return false }
        return start < end
            ? (start..<end).contains(minute)
            : minute >= start || minute < end
    }
}
