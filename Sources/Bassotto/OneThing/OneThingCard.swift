import SwiftUI

struct OneThingCard: View {
    @Bindable var store: OneThingStore

    @State private var taskDraft = ""
    @State private var thoughtDraft = ""
    @State private var isEditingTask = false
    @FocusState private var focus: Field?

    private enum Field: Hashable {
        case task
        case thought
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let task = store.task, !isEditingTask {
                taskRow(task)
            } else {
                taskEntry
            }
            Divider()
            thoughtsSection
        }
        .padding(4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.snappy, value: store.task)
        .animation(.snappy, value: store.taskDone)
        .animation(.snappy, value: store.thoughts)
        .animation(.snappy, value: store.carriedOver)
    }

    private var header: some View {
        HStack {
            Label("Today's One Thing", systemImage: "sun.max.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .symbolRenderingMode(.multicolor)
            Spacer()
            if store.task != nil, !isEditingTask {
                Menu {
                    Button("Edit", systemImage: "pencil", action: beginEditing)
                    Button("Clear", systemImage: "xmark.circle", role: .destructive) {
                        store.clearTask()
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
    }

    private func taskRow(_ task: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Button {
                store.toggleTask()
            } label: {
                Image(systemName: store.taskDone ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 26, weight: .regular))
                    .foregroundStyle(store.taskDone ? Color.green : Color.secondary)
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: store.taskDone)
            }
            .buttonStyle(.plain)
            .help(store.taskDone ? "Mark as not done" : "Mark as done")

            Text(task)
                .font(.system(.title2, design: .rounded, weight: .semibold))
                .strikethrough(store.taskDone, color: .secondary)
                .foregroundStyle(store.taskDone ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .onTapGesture(count: 2, perform: beginEditing)
        }
        .contextMenu {
            Button(store.taskDone ? "Mark as Not Done" : "Mark as Done") { store.toggleTask() }
            Button("Edit", action: beginEditing)
            Divider()
            Button("Clear", role: .destructive) { store.clearTask() }
        }
    }

    private var taskEntry: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("What's the one thing today?", text: $taskDraft)
                    .textFieldStyle(.plain)
                    .font(.system(.title2, design: .rounded, weight: .medium))
                    .focused($focus, equals: .task)
                    .onSubmit(commitTask)
                    .onExitCommand(perform: cancelEditing)
                if !taskDraft.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button("Set", action: commitTask)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
                if isEditingTask {
                    Button("Cancel", action: cancelEditing)
                        .controlSize(.small)
                }
            }

            if let suggestion = store.carriedOver, store.task == nil {
                HStack(spacing: 6) {
                    Button {
                        store.acceptCarriedOver()
                        taskDraft = ""
                    } label: {
                        Label("Carry over “\(suggestion)”", systemImage: "arrow.uturn.forward")
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Unfinished from yesterday")

                    Button {
                        store.dismissCarriedOver()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .foregroundStyle(.secondary)
                    .help("Dismiss")
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private var thoughtsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Thoughts")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                if !store.thoughts.isEmpty {
                    Text("\(store.thoughts.filter { !$0.done }.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                if store.thoughts.contains(where: \.done) {
                    Button("Clear Done") { store.clearDoneThoughts() }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "plus.circle.fill")
                    .foregroundStyle(.tint)
                TextField("Jot a thought…", text: $thoughtDraft)
                    .textFieldStyle(.plain)
                    .focused($focus, equals: .thought)
                    .onSubmit {
                        store.addThought(thoughtDraft)
                        thoughtDraft = ""
                        focus = .thought
                    }
            }

            ForEach(sortedThoughts) { thought in
                ThoughtRow(
                    thought: thought,
                    onToggle: { store.toggle(thought) },
                    onDelete: { store.delete(thought) }
                )
                .transition(.opacity)
            }
        }
    }

    private var sortedThoughts: [OneThingStore.Thought] {
        store.thoughts.sorted { lhs, rhs in
            if lhs.done != rhs.done { return !lhs.done }
            return lhs.date > rhs.date
        }
    }

    private func beginEditing() {
        taskDraft = store.task ?? ""
        isEditingTask = true
        focus = .task
    }

    private func cancelEditing() {
        isEditingTask = false
        taskDraft = ""
        focus = nil
    }

    private func commitTask() {
        let text = taskDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        store.setTask(text)
        taskDraft = ""
        isEditingTask = false
        focus = nil
    }
}

private struct ThoughtRow: View {
    let thought: OneThingStore.Thought
    let onToggle: () -> Void
    let onDelete: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button(action: onToggle) {
                Image(systemName: thought.done ? "checkmark.square.fill" : "square")
                    .foregroundStyle(thought.done ? Color.accentColor : Color.secondary)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)

            Text(thought.text)
                .strikethrough(thought.done, color: .secondary)
                .foregroundStyle(thought.done ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)

            Text(thought.date, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                .font(.caption)
                .foregroundStyle(.tertiary)
                .opacity(isHovering ? 0 : 1)
                .overlay(alignment: .trailing) {
                    if isHovering {
                        Button(action: onDelete) {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Delete")
                    }
                }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .contextMenu {
            Button(thought.done ? "Mark as Not Done" : "Mark as Done", action: onToggle)
            Divider()
            Button("Delete", role: .destructive, action: onDelete)
        }
    }
}
