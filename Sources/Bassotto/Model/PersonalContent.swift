import Foundation

/// The personal bits written for her: when you got together, her birthday and notes to
/// deliver on given dates. Read from Personal.json, which is bundled at build time from the
/// gitignored `Personal/` folder, so none of it ever lands in the public repo.
struct PersonalContent: Decodable {
    struct Note: Decodable {
        let date: String          // "YYYY-MM-DD"
        let text: String
    }

    var humanName: String?
    var partnerName: String?
    var startDate: String?        // "YYYY-MM-DD", the day you got together
    var birthday: String?         // "MM-DD"
    var notes: [Note]?

    static let shared: PersonalContent = {
        guard let url = Bundle.main.url(forResource: "Personal", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let content = try? JSONDecoder().decode(PersonalContent.self, from: data) else { return PersonalContent() }
        return content
    }()

    private static let formatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()

    static func key(_ date: Date) -> String { formatter.string(from: date) }

    var name: String? { humanName.flatMap { $0.isEmpty ? nil : $0 } }
    var partner: String? { partnerName.flatMap { $0.isEmpty ? nil : $0 } }

    private var start: Date? { startDate.flatMap { Self.formatter.date(from: $0) } }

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
