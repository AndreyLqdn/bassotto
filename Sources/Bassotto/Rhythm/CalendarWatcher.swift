import EventKit
import Foundation

/// Watches the calendar and announces meetings a few minutes before they start,
/// with a join link when one can be found.
@MainActor
final class CalendarWatcher {
    /// A meeting that is about to start (or is on today's list).
    struct Upcoming: Sendable {
        /// Stable event identifier from EventKit.
        let id: String
        let title: String
        let start: Date
        /// Whole minutes until `start`, never negative.
        let minutesAway: Int
        /// Zoom / Meet / Teams / Webex / FaceTime link, if one was found.
        let joinURL: URL?
    }

    /// How many minutes ahead of a meeting `onUpcoming` fires.
    var leadMinutes = 5

    /// Called once per meeting (per start time, per day) when it's close.
    var onUpcoming: (Upcoming) -> Void = { _ in }

    /// `true` when the app has full calendar access.
    var authorized: Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    private let store = EKEventStore()
    private var timer: Timer?
    private var storeObserver: NSObjectProtocol?
    private var announced: Set<String> = []
    private var announcedDay: Date?
    private lazy var linkDetector = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue
    )

    init() {}

    /// Asks for full calendar access (macOS 14 API). Returns whether it was granted.
    func requestAccess() async -> Bool {
        if authorized { return true }
        let granted = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            store.requestFullAccessToEvents { granted, _ in
                continuation.resume(returning: granted)
            }
        }
        if granted { store.reset() }
        return granted
    }

    /// Starts the 30 s scan and listens for calendar edits. Safe to call twice.
    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.scan() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        storeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: store, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.scan() }
        }
        scan()
    }

    /// Stops scanning and listening.
    func stop() {
        timer?.invalidate()
        timer = nil
        if let storeObserver { NotificationCenter.default.removeObserver(storeObserver) }
        storeObserver = nil
    }

    /// The rest of today's meetings (not yet ended), soonest first.
    func nextEvents(limit: Int) -> [Upcoming] {
        guard authorized, limit > 0 else { return [] }
        let now = Date()
        let calendar = Calendar.current
        guard let endOfDay = calendar.date(
            byAdding: .day, value: 1, to: calendar.startOfDay(for: now)
        ) else { return [] }

        return events(from: now, to: endOfDay)
            .filter { $0.endDate > now }
            .prefix(limit)
            .map { upcoming(from: $0, now: now) }
    }

    // MARK: - Scanning

    private func scan() {
        guard authorized else { return }
        let now = Date()
        resetAnnouncedIfNewDay(now)

        let window = now.addingTimeInterval(TimeInterval((max(0, leadMinutes) + 1) * 60))
        // Look a little into the past so a meeting that just started still counts.
        for event in events(from: now.addingTimeInterval(-60), to: window) {
            guard event.startDate >= now.addingTimeInterval(-60),
                  event.startDate <= window else { continue }
            let key = announceKey(event)
            guard !announced.contains(key) else { continue }
            announced.insert(key)
            onUpcoming(upcoming(from: event, now: now))
        }
    }

    /// Timed, non-declined events overlapping the range, sorted by start.
    private func events(from start: Date, to end: Date) -> [EKEvent] {
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate)
            .filter { !$0.isAllDay && !isDeclined($0) && $0.status != .canceled }
            .sorted { $0.startDate < $1.startDate }
    }

    private func isDeclined(_ event: EKEvent) -> Bool {
        event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } ?? false
    }

    private func announceKey(_ event: EKEvent) -> String {
        "\(event.eventIdentifier ?? event.calendarItemIdentifier)|\(event.startDate.timeIntervalSince1970)"
    }

    private func resetAnnouncedIfNewDay(_ now: Date) {
        let today = Calendar.current.startOfDay(for: now)
        if announcedDay != today {
            announced.removeAll()
            announcedDay = today
        }
    }

    private func upcoming(from event: EKEvent, now: Date) -> Upcoming {
        let seconds = event.startDate.timeIntervalSince(now)
        let title = event.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return Upcoming(
            id: event.eventIdentifier ?? event.calendarItemIdentifier,
            title: title.isEmpty ? "A meeting" : title,
            start: event.startDate,
            minutesAway: max(0, Int((seconds / 60).rounded(.up))),
            joinURL: joinURL(for: event)
        )
    }

    // MARK: - Join links

    /// Host suffixes of the meeting services we recognise.
    private static let meetingHosts = [
        "zoom.us", "zoom.com", "zoomgov.com",
        "meet.google.com",
        "teams.microsoft.com", "teams.live.com",
        "webex.com",
        "facetime.apple.com",
    ]

    /// First recognised meeting link in the URL field, location, then notes.
    private func joinURL(for event: EKEvent) -> URL? {
        if let url = event.url, Self.isMeetingLink(url) { return url }
        for text in [event.location, event.notes].compactMap({ $0 }) {
            if let url = firstMeetingLink(in: text) { return url }
        }
        return nil
    }

    private func firstMeetingLink(in text: String) -> URL? {
        guard let detector = linkDetector else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for match in detector.matches(in: text, options: [], range: range) {
            if let url = match.url, Self.isMeetingLink(url) { return url }
        }
        return nil
    }

    private static func isMeetingLink(_ url: URL) -> Bool {
        if url.scheme?.lowercased() == "facetime" { return true }
        guard let host = url.host?.lowercased() else { return false }
        return meetingHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}
