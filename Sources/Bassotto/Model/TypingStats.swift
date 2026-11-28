import CoreGraphics
import Foundation
import Observation

/// Counts keystrokes per hour using the system's input counter: no permission is needed and
/// it never sees which keys are pressed, only how many. Saved as JSON in Application Support.
@MainActor
@Observable
final class TypingStats {
    /// day ("yyyy-MM-dd") → 24 hourly counts
    private(set) var days: [String: [Int]] = [:]

    @ObservationIgnored private var lastCounter: UInt32
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let file: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Bassotto", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("typing.json")
    }()

    init() {
        lastCounter = Self.counter()
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([String: [Int]].self, from: data) {
            days = saved
        }
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        timer?.tolerance = 10
    }

    /// Adds the keystrokes since the last sample to the current hour.
    func sample() {
        let now = Self.counter()
        // The counter restarts at login; then everything since is new.
        let delta = now >= lastCounter ? Int(now - lastCounter) : Int(now)
        lastCounter = now
        guard delta > 0 else { return }
        let key = Self.key(for: .now)
        var hours = days[key] ?? Array(repeating: 0, count: 24)
        hours[Calendar.current.component(.hour, from: .now)] += delta
        days[key] = hours
        if let data = try? JSONEncoder().encode(days) { try? data.write(to: file, options: .atomic) }
    }

    // MARK: Reading

    var today: [Int] { days[Self.key(for: .now)] ?? Array(repeating: 0, count: 24) }
    var todayTotal: Int { today.reduce(0, +) }

    /// The last 7 days, oldest first.
    var lastWeek: [(date: Date, total: Int)] {
        (0..<7).reversed().map { offset in
            let date = Calendar.current.date(byAdding: .day, value: -offset, to: Calendar.current.startOfDay(for: .now))!
            return (date, (days[Self.key(for: date)] ?? []).reduce(0, +))
        }
    }

    var bestDay: (date: Date, total: Int)? {
        days.compactMap { key, hours -> (Date, Int)? in
            guard let d = Self.formatter.date(from: key) else { return nil }
            return (d, hours.reduce(0, +))
        }.max { $0.1 < $1.1 }
    }

    var allTime: Int { days.values.reduce(0) { $0 + $1.reduce(0, +) } }

    private static let formatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()
    private static func key(for date: Date) -> String { formatter.string(from: date) }
    private static func counter() -> UInt32 {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
    }
}
