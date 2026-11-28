import Foundation

/// The personal bits written for her: when you got together and notes to deliver on given
/// dates. Read from Personal.json, which is bundled at build time from the gitignored
/// `Personal/` folder, so none of it ever lands in the public repo.
struct PersonalContent: Decodable {
    struct Note: Decodable {
        let date: String          // "YYYY-MM-DD"
        let text: String
    }

    var humanName: String?
    var startDate: String?        // "YYYY-MM-DD", the day you got together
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

    /// Days since `startDate` (day 1 = the first day), or nil if it isn't set.
    var daysTogether: Int? {
        guard let s = startDate, let start = Self.formatter.date(from: s) else { return nil }
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: start),
                                                   to: Calendar.current.startOfDay(for: .now)).day ?? 0
        return days + 1
    }

    /// The note for today, if there is one.
    var noteForToday: String? {
        let today = Self.key(.now)
        return notes?.first { $0.date == today }?.text
    }
}
