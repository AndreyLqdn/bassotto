import SwiftUI

/// "For …": what you write for your person. Her name (how the dog greets her), the day you
/// got together, her birthday, and surprise notes he brings her on the days you pick.
/// Everything is saved as you type and sent to her Mac (end-to-end encrypted) on its own.
struct ForPartnerPane: View {
    @Bindable var store: PersonalStore
    let messenger: Messenger

    @State private var newNoteDate = Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now
    @State private var newNoteText = ""

    private var partner: String { messenger.partnerName ?? "your person" }

    var body: some View {
        Form {
            Section {
                TextField("Her name", text: Binding(
                    get: { store.forPartner.humanName ?? "" },
                    set: { store.forPartner.humanName = $0 }), prompt: Text("How he greets her"))
                DatePicker("Together since", selection: Binding(
                    get: { PersonalContent.date(store.forPartner.startDate) ?? .now },
                    set: { store.forPartner.startDate = PersonalContent.key($0) }),
                    in: ...Date.now, displayedComponents: .date)
                DatePicker("Her birthday", selection: Binding(
                    get: { Self.birthdayDate(store.forPartner.birthday) },
                    set: { store.forPartner.birthday = Self.birthdayKey($0) }),
                    in: ...Date.now, displayedComponents: .date)
            } header: {
                Text("About \(partner)")
            }

            Section {
                Text("Write a note and pick a day: on that day the dog brings it to \(partner) 💌. She only sees it on the day.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                TextField("New note", text: $newNoteText, prompt: Text("Write your note…"), axis: .vertical)
                    .labelsHidden()
                    .lineLimit(3...6)
                DatePicker("Day", selection: $newNoteDate, in: Date.now..., displayedComponents: .date)
                HStack {
                    Spacer()
                    Button("Schedule note", action: addNote)
                        .buttonStyle(.borderedProminent)
                        .disabled(newNoteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                let notes = (store.forPartner.notes ?? []).sorted { $0.date < $1.date }
                ForEach(notes) { note in
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: "envelope.fill").foregroundStyle(.pink)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Self.dayLabel(note.date)).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Text(note.text)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            store.forPartner.notes?.removeAll { $0 == note }
                        } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .help("Delete this note")
                    }
                }
            } header: {
                Text("Surprise notes")
            }

            Section {
                status
            }
        }
        .formStyle(.grouped)
        .navigationTitle("For \(partner)")
    }

    @ViewBuilder
    private var status: some View {
        if !messenger.isPaired {
            Label("Saved here. It's sent once you pair with \(partner) in Messages.", systemImage: "link")
                .foregroundStyle(.secondary)
        } else if store.hasChanges {
            Label("Saving and sending…", systemImage: "arrow.up.circle")
                .foregroundStyle(.secondary)
        } else if messenger.personalPending {
            Label("Sent · waiting for \(partner)'s Mac to pick it up (it may be asleep)", systemImage: "clock")
                .foregroundStyle(.secondary)
        } else if let at = messenger.personalDeliveredAt {
            Label("Up to date on \(partner)'s Mac · \(at.formatted(.relative(presentation: .named)))",
                  systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        } else {
            Label("Sent, end-to-end encrypted", systemImage: "lock.fill").foregroundStyle(.secondary)
        }
    }

    private func addNote() {
        let text = newNoteText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        store.forPartner.notes = (store.forPartner.notes ?? []) + [.init(date: PersonalContent.key(newNoteDate), text: text)]
        newNoteText = ""
    }

    /// Birthdays are saved as full dates; older "MM-DD" ones show with the year 2000.
    private static func birthdayDate(_ key: String?) -> Date {
        guard let key else { return Calendar.current.date(from: DateComponents(year: 2000, month: 1, day: 1)) ?? .now }
        if let full = PersonalContent.date(key) { return full }
        guard key.count == 5, let m = Int(key.prefix(2)), let d = Int(key.suffix(2)) else { return .now }
        return Calendar.current.date(from: DateComponents(year: 2000, month: m, day: d)) ?? .now
    }

    private static func birthdayKey(_ date: Date) -> String { PersonalContent.key(date) }

    private static func dayLabel(_ key: String) -> String {
        PersonalContent.date(key)?.formatted(date: .complete, time: .omitted) ?? key
    }
}
