import SwiftUI

/// "For …": what you write for your person. Their name (how the dog greets them), their
/// birthday, the day you got together, and notes he delivers on given days. Sent to their
/// Mac end-to-end encrypted; they see the notes only on the day.
struct ForPartnerPane: View {
    @Bindable var store: PersonalStore
    let messenger: Messenger

    @State private var sendError: String?
    @State private var newNoteDate = Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now
    @State private var newNoteText = ""

    private var partner: String { messenger.partnerName ?? "your person" }

    var body: some View {
        Form {
            Section {
                TextField("Their name", text: Binding(
                    get: { store.forPartner.humanName ?? "" },
                    set: { store.forPartner.humanName = $0 }), prompt: Text("How he greets them"))
                DatePicker("Together since", selection: Binding(
                    get: { PersonalContent.date(store.forPartner.startDate) ?? .now },
                    set: { store.forPartner.startDate = PersonalContent.key($0) }),
                    in: ...Date.now, displayedComponents: .date)
                DatePicker("Their birthday", selection: Binding(
                    get: { Self.birthdayDate(store.forPartner.birthday) },
                    set: { store.forPartner.birthday = Self.birthdayKey($0) }),
                    in: ...Date.now, displayedComponents: .date)
            } header: {
                Text("About \(partner)")
            }

            Section("Notes for \(partner)") {
                let notes = (store.forPartner.notes ?? []).sorted { $0.date < $1.date }
                if notes.isEmpty {
                    Text("Write something he'll bring them on a special day.").foregroundStyle(.secondary)
                }
                ForEach(notes) { note in
                    HStack(alignment: .firstTextBaseline) {
                        Text(Self.dayLabel(note.date)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            .frame(width: 110, alignment: .leading)
                        Text(note.text)
                        Spacer()
                        Button(role: .destructive) {
                            store.forPartner.notes?.removeAll { $0.id == note.id }
                        } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                    }
                }
                HStack {
                    DatePicker("", selection: $newNoteDate, in: Date.now..., displayedComponents: .date)
                        .labelsHidden()
                        .frame(width: 120)
                    TextField("A note for that day…", text: $newNoteText)
                        .onSubmit(addNote)
                    Button("Add", action: addNote)
                        .disabled(newNoteText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }

            Section {
                HStack {
                    status
                    Spacer()
                    Button("Send to \(partner)") {
                        do { try store.saveAndSend(); sendError = nil } catch { sendError = error.localizedDescription }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!messenger.isPaired)
                }
                if let sendError { Text(sendError).font(.caption).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("For \(partner)")
    }

    @ViewBuilder
    private var status: some View {
        if !messenger.isPaired {
            Label("Pair in Messages first", systemImage: "link").foregroundStyle(.secondary)
        } else if store.hasChanges {
            Label("Not sent yet", systemImage: "pencil").foregroundStyle(.orange)
        } else if messenger.personalPending {
            Label("Sending…", systemImage: "clock").foregroundStyle(.secondary)
        } else if let at = messenger.personalDeliveredAt {
            Label("Delivered \(at.formatted(.relative(presentation: .named)))", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        } else {
            Label("End-to-end encrypted", systemImage: "lock.fill").foregroundStyle(.secondary)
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
        PersonalContent.date(key)?.formatted(date: .abbreviated, time: .omitted) ?? key
    }
}
