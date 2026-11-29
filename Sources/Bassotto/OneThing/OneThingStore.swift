import Foundation
import Observation

@MainActor
@Observable
final class OneThingStore {
    struct Thought: Codable, Identifiable, Hashable, Sendable {
        var id: UUID
        var text: String
        var date: Date
        var done: Bool

        init(id: UUID = UUID(), text: String, date: Date = .now, done: Bool = false) {
            self.id = id
            self.text = text
            self.date = date
            self.done = done
        }
    }

    enum FollowUp: Hashable, Sendable {
        case checkIn(task: String)
        case lastCall(task: String)
        case morningAsk

        var key: String {
            switch self {
            case .checkIn: "checkIn"
            case .lastCall: "lastCall"
            case .morningAsk: "morningAsk"
            }
        }

        var text: String {
            switch self {
            case .checkIn(let task): "How's “\(task)” going? 🐾"
            case .lastCall(let task): "Still on for today: “\(task)”?"
            case .morningAsk: "What's your one thing today?"
            }
        }
    }

    private struct Snapshot: Codable {
        var day: Date
        var task: String?
        var taskDone: Bool
        var setAt: Date?
        var carriedOver: String?
        var thoughts: [Thought]
        var firedFollowUps: [String]
    }

    private(set) var task: String?
    private(set) var taskDone: Bool = false
    private(set) var setAt: Date?
    private(set) var carriedOver: String?
    private(set) var thoughts: [Thought] = []

    @ObservationIgnored private var day: Date
    @ObservationIgnored private var firedFollowUps: Set<String> = []
    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let calendar = Calendar.current

    var hasTask: Bool { task != nil }

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? Self.defaultFileURL
        self.day = Calendar.current.startOfDay(for: .now)
        load()
        rollOverIfNeeded()
    }

    static var defaultFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Bassotto", isDirectory: true).appendingPathComponent("onething.json")
    }

    func setTask(_ text: String) {
        rollOverIfNeeded()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        task = trimmed
        taskDone = false
        setAt = .now
        carriedOver = nil
        firedFollowUps.remove("checkIn")
        firedFollowUps.remove("lastCall")
        save()
    }

    func completeTask() {
        guard task != nil, !taskDone else { return }
        taskDone = true
        save()
    }

    func reopenTask() {
        guard task != nil, taskDone else { return }
        taskDone = false
        save()
    }

    func toggleTask() {
        taskDone ? reopenTask() : completeTask()
    }

    func clearTask() {
        task = nil
        taskDone = false
        setAt = nil
        save()
    }

    func acceptCarriedOver() {
        guard let carriedOver else { return }
        setTask(carriedOver)
    }

    func dismissCarriedOver() {
        guard carriedOver != nil else { return }
        carriedOver = nil
        save()
    }

    func addThought(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        thoughts.append(Thought(text: trimmed))
        save()
    }

    func toggle(_ thought: Thought) {
        guard let index = thoughts.firstIndex(where: { $0.id == thought.id }) else { return }
        thoughts[index].done.toggle()
        save()
    }

    func delete(_ thought: Thought) {
        thoughts.removeAll { $0.id == thought.id }
        save()
    }

    func clearDoneThoughts() {
        thoughts.removeAll(where: \.done)
        save()
    }

    func refreshDay(now: Date = .now) {
        rollOverIfNeeded(now: now)
    }

    func followUpDue(now: Date = .now) -> FollowUp? {
        rollOverIfNeeded(now: now)
        let hour = calendar.component(.hour, from: now)
        let due: FollowUp?

        if let task {
            if taskDone {
                due = nil
            } else if hour >= 16, !firedFollowUps.contains("lastCall") {
                firedFollowUps.insert("checkIn")
                due = .lastCall(task: task)
            } else if let setAt, now.timeIntervalSince(setAt) >= 2 * 60 * 60, !firedFollowUps.contains("checkIn") {
                due = .checkIn(task: task)
            } else {
                due = nil
            }
        } else if (9..<20).contains(hour), !firedFollowUps.contains("morningAsk") {
            due = .morningAsk
        } else {
            due = nil
        }

        if let due {
            firedFollowUps.insert(due.key)
            save()
        }
        return due
    }

    private func rollOverIfNeeded(now: Date = .now) {
        let today = calendar.startOfDay(for: now)
        guard today != day else { return }
        let gap = calendar.dateComponents([.day], from: day, to: today).day ?? 0
        if let task, !taskDone {
            carriedOver = task
        } else if task != nil || gap > 1 {
            carriedOver = nil
        }
        task = nil
        taskDone = false
        setAt = nil
        firedFollowUps = []
        day = today
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let snapshot = try? decoder.decode(Snapshot.self, from: data) else { return }
        day = calendar.startOfDay(for: snapshot.day)
        task = snapshot.task
        taskDone = snapshot.taskDone
        setAt = snapshot.setAt
        carriedOver = snapshot.carriedOver
        thoughts = snapshot.thoughts
        firedFollowUps = Set(snapshot.firedFollowUps)
    }

    private func save() {
        let snapshot = Snapshot(
            day: day,
            task: task,
            taskDone: taskDone,
            setAt: setAt,
            carriedOver: carriedOver,
            thoughts: thoughts,
            firedFollowUps: firedFollowUps.sorted()
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(snapshot) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: fileURL, options: .atomic)
    }
}
