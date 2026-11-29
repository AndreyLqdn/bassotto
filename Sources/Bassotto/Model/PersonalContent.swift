import Foundation
import Observation

/// The personal bits for one person: their name, your names, when you got together, their
/// birthday and notes to deliver on given dates. You write them for your person in the
/// dashboard ("For …"); they travel to their Mac end-to-end encrypted and are used there.
/// Nothing personal is ever in the public repo or in public builds.
struct PersonalContent: Codable, Equatable {
    struct Note: Codable, Equatable, Identifiable {
        var id = UUID()
        var date: String          // "YYYY-MM-DD"
        var text: String

        private enum CodingKeys: String, CodingKey { case date, text }
        init(date: String, text: String) { self.date = date; self.text = text }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            date = try c.decode(String.self, forKey: .date)
            text = try c.decode(String.self, forKey: .text)
        }
    }

    var humanName: String?        // what the dog calls this person
    var partnerName: String?      // who wrote it (signs the notes)
    var startDate: String?        // "YYYY-MM-DD", the day you got together
    var birthday: String?         // "MM-DD"
    var notes: [Note]?

    /// What this Mac uses right now (set by ``PersonalStore``).
    nonisolated(unsafe) static var shared = PersonalContent()

    private static let formatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()

    static func key(_ date: Date) -> String { formatter.string(from: date) }
    static func date(_ key: String?) -> Date? { key.flatMap { formatter.date(from: $0) } }

    var name: String? { humanName.flatMap { $0.isEmpty ? nil : $0 } }
    var partner: String? { partnerName.flatMap { $0.isEmpty ? nil : $0 } }
    var isEmpty: Bool { name == nil && startDate.flatMap(Self.date) == nil && (birthday ?? "").isEmpty && (notes ?? []).isEmpty }

    private var start: Date? { Self.date(startDate) }

    /// Days since `startDate` (day 1 = the first day), or nil if it isn't set.
    var daysTogether: Int? {
        guard let start else { return nil }
        let cal = Calendar.current
        return (cal.dateComponents([.day], from: cal.startOfDay(for: start), to: cal.startOfDay(for: .now)).day ?? 0) + 1
    }

    /// "2 years, 2 months" (or "5 months", "1 year").
    var togetherText: String? {
        guard let start else { return nil }
        let c = Calendar.current.dateComponents([.year, .month], from: start, to: .now)
        return Self.span(years: c.year ?? 0, months: c.month ?? 0)
    }

    /// On the monthly anniversary: "Happy 2 years and 3 months 💕" (or the yearly one).
    var anniversaryToday: String? {
        guard let start else { return nil }
        let cal = Calendar.current
        let now = Date.now
        guard cal.component(.day, from: start) == cal.component(.day, from: now), !cal.isDate(start, inSameDayAs: now) else { return nil }
        let c = cal.dateComponents([.year, .month], from: cal.startOfDay(for: start), to: cal.startOfDay(for: now))
        let y = c.year ?? 0, m = c.month ?? 0
        guard y + m > 0 else { return nil }
        if m == 0 { return "Happy \(y) year\(y == 1 ? "" : "s") together! 🎉💕" }
        return "Happy \(Self.span(years: y, months: m, joiner: " and ")) 💕"
    }

    var isBirthdayToday: Bool {
        guard let b = birthday, b.count == 5 else { return false }
        let f = DateFormatter(); f.dateFormat = "MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: .now) == b
    }

    /// The note for today, if there is one.
    var noteForToday: String? {
        let today = Self.key(.now)
        return notes?.first { $0.date == today }?.text
    }

    private static func span(years y: Int, months m: Int, joiner: String = ", ") -> String {
        var parts: [String] = []
        if y > 0 { parts.append("\(y) year\(y == 1 ? "" : "s")") }
        if m > 0 { parts.append("\(m) month\(m == 1 ? "" : "s")") }
        return parts.isEmpty ? "Less than a month" : parts.joined(separator: joiner)
    }
}

/// Keeps what you write for your person and what they wrote for you, on this Mac only
/// (Application Support), and sends yours to their Mac encrypted.
@MainActor
@Observable
final class PersonalStore {
    /// What you write for your person (edited in the dashboard).
    var forPartner: PersonalContent
    /// What your person wrote for you (received, encrypted, from their Mac).
    private(set) var fromPartner: PersonalContent?
    /// Unsaved edits in the dashboard.
    var hasChanges: Bool { forPartner != savedForPartner }

    @ObservationIgnored private var savedForPartner: PersonalContent
    @ObservationIgnored private let dir: URL
    @ObservationIgnored var send: (Data) throws -> Void = { _ in }

    init() {
        dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Bassotto", isDirectory: true)
        var mine = Self.read(dir.appendingPathComponent("personal-for-partner.json"))
        // One-time import of the old bundled Personal.json (your own builds): it was written for her.
        if mine == nil, let url = Bundle.main.url(forResource: "Personal", withExtension: "json"),
           let data = try? Data(contentsOf: url), let old = try? JSONDecoder().decode(PersonalContent.self, from: data) {
            mine = old
        }
        let initial = mine ?? PersonalContent()
        forPartner = initial
        savedForPartner = initial
        fromPartner = Self.read(dir.appendingPathComponent("personal-from-partner.json"))
        if mine != nil { Self.write(initial, to: dir.appendingPathComponent("personal-for-partner.json")) }
        refreshShared()
    }

    /// Saves your edits and sends them to your person.
    func saveAndSend() throws {
        forPartner.partnerName = Pairing.displayName
        savedForPartner = forPartner
        Self.write(forPartner, to: dir.appendingPathComponent("personal-for-partner.json"))
        refreshShared()
        try send(try JSONEncoder().encode(forPartner))
    }

    /// Sends what you wrote again (e.g. right after pairing).
    func resend() {
        guard !savedForPartner.isEmpty, let data = try? JSONEncoder().encode(savedForPartner) else { return }
        try? send(data)
    }

    /// Their content arrived.
    func received(_ json: Data) {
        guard let content = try? JSONDecoder().decode(PersonalContent.self, from: json) else { return }
        fromPartner = content
        Self.write(content, to: dir.appendingPathComponent("personal-from-partner.json"))
        refreshShared()
    }

    /// What this Mac shows: what they wrote for you, plus the date you got together from
    /// either side (it's the same day for both of you).
    private func refreshShared() {
        var effective = fromPartner ?? PersonalContent()
        if effective.startDate.flatMap(PersonalContent.date) == nil { effective.startDate = savedForPartner.startDate }
        PersonalContent.shared = effective
    }

    private static func read(_ url: URL) -> PersonalContent? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(PersonalContent.self, from: $0) }
    }

    private static func write(_ content: PersonalContent, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(content).write(to: url, options: .atomic)
    }
}
