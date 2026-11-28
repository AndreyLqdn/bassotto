import Foundation

/// Little moments that happen once a day, the first time she's at her Mac after a given hour:
/// - the morning weather (from 6:00),
/// - a note you wrote for today (from 8:00),
/// - an end-of-day summary (from the hour she picks, default 18:00).
/// Each is shown once per day; what's been shown is remembered in UserDefaults.
@MainActor
final class DailyMoments {
    enum Moment: String { case morning, note, evening }

    /// Asks the stage to show a moment; returns false if it couldn't (e.g. nothing to say yet).
    var present: (Moment) -> Bool = { _ in false }
    var eveningHour: () -> Int = { 18 }

    private let defaults = UserDefaults.standard

    /// Called while she's active (just used the keyboard or mouse).
    func check(now: Date = .now) {
        let hour = Calendar.current.component(.hour, from: now)
        if hour >= 6, hour < 12 { fire(.morning, now) }
        if hour >= 8, PersonalContent.shared.noteForToday != nil { fire(.note, now) }
        if hour >= eveningHour() { fire(.evening, now) }
    }

    private func fire(_ moment: Moment, _ now: Date) {
        let key = "moment.\(moment.rawValue)"
        let today = PersonalContent.key(now)
        guard defaults.string(forKey: key) != today else { return }
        if present(moment) { defaults.set(today, forKey: key) }
    }
}
