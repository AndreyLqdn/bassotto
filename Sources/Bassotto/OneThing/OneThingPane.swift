import SwiftUI

/// The One Thing page: today's one thing, a box for a new note, and a journal of every
/// day so far (what her one thing was, whether she did it, and the notes she wrote).
struct OneThingPane: View {
    @Bindable var store: OneThingStore
    @State private var draft = ""
    @FocusState private var editing: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header

                GroupBox("Today") {
                    OneThingCard(store: store).padding(4)
                }

                GroupBox("New note") {
                    VStack(alignment: .trailing, spacing: 8) {
                        TextEditor(text: $draft)
                            .font(.body)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 70, maxHeight: 140)
                            .padding(6)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .focused($editing)
                            .overlay(alignment: .topLeading) {
                                if draft.isEmpty {
                                    Text("Anything on your mind…").foregroundStyle(.tertiary).padding(.horizontal, 11).padding(.vertical, 6)
                                        .allowsHitTesting(false)
                                }
                            }
                        HStack {
                            Text("Tip: ⌃⌥Space adds one from anywhere.").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Add note") { addNote() }
                                .keyboardShortcut(.return, modifiers: .command)
                                .buttonStyle(.borderedProminent)
                                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .padding(4)
                }

                let past = store.journal.filter { !Calendar.current.isDateInToday($0.day) }
                if !past.isEmpty {
                    Text("Day by day").font(.title3.weight(.semibold)).padding(.top, 4)
                    ForEach(past) { day in dayCard(day) }
                }
            }
            .padding(20)
        }
        .navigationTitle("One Thing")
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("One Thing").font(.system(size: 26, weight: .bold, design: .rounded))
                Text("One important thing a day. Everything else can wait.").foregroundStyle(.secondary)
            }
            Spacer()
            let streak = store.streak
            if streak.total > 0 {
                Label("\(streak.done) of \(streak.total) done", systemImage: "checkmark.seal.fill")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.green)
            }
        }
    }

    private func dayCard(_ day: OneThingStore.JournalDay) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                if let task = day.task {
                    Label {
                        Text(task).font(.body.weight(.semibold))
                            .strikethrough(day.done, color: .secondary)
                    } icon: {
                        Image(systemName: day.done ? "checkmark.circle.fill" : "circle.dashed")
                            .foregroundStyle(day.done ? .green : .secondary)
                    }
                } else {
                    Text("No one thing this day").font(.callout).foregroundStyle(.tertiary)
                }
                ForEach(day.notes) { note in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(note.date.formatted(date: .omitted, time: .shortened))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            .frame(width: 58, alignment: .leading)
                        Text(note.text).strikethrough(note.done, color: .secondary)
                            .foregroundStyle(note.done ? .secondary : .primary)
                            .textSelection(.enabled)
                        Spacer(minLength: 0)
                    }
                    .contextMenu {
                        Button(note.done ? "Mark as not done" : "Mark as done") { store.toggle(note) }
                        Button("Delete", role: .destructive) { store.delete(note) }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        } label: {
            Text(Self.title(for: day.day)).font(.subheadline.weight(.semibold))
        }
    }

    private func addNote() {
        store.addThought(draft)
        draft = ""
    }

    private static func title(for day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }
}
