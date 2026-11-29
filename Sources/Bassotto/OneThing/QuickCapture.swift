import AppKit
import SwiftUI

@MainActor
final class QuickCapture: NSObject, NSWindowDelegate {
    var onSaved: @MainActor (_ asTask: Bool, _ text: String) -> Void = { _, _ in }

    private let store: OneThingStore
    private let model = QuickCaptureModel()
    private var panel: QuickCapturePanel?
    private var previousApp: NSRunningApplication?
    private var isHiding = false

    var isVisible: Bool { panel?.isVisible ?? false }

    init(store: OneThingStore) {
        self.store = store
        super.init()
    }

    func toggle() {
        isVisible ? hide() : show()
    }

    func show() {
        let panel = panel ?? makePanel()
        self.panel = panel

        if !isVisible {
            let front = NSWorkspace.shared.frontmostApplication
            previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
            model.text = ""
            model.mode = .thought
            model.hasTask = store.task != nil
            position(panel)
        }

        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
        model.focusToken &+= 1
    }

    func hide() {
        hide(restoringFocus: true)
    }

    private func hide(restoringFocus: Bool) {
        guard let panel, panel.isVisible, !isHiding else { return }
        isHiding = true
        defer { isHiding = false }
        let app = previousApp
        previousApp = nil
        panel.orderOut(nil)
        model.text = ""
        if restoringFocus, let app, !app.isTerminated {
            app.activate()
        }
    }

    private func submit(asTask: Bool) {
        let text = model.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            NSSound.beep()
            return
        }
        if asTask {
            store.setTask(text)
        } else {
            store.addThought(text)
        }
        hide()
        onSaved(asTask, text)
    }

    private func makePanel() -> QuickCapturePanel {
        let panel = QuickCapturePanel(
            contentRect: NSRect(x: 0, y: 0, width: QuickCaptureView.width, height: 120),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.animationBehavior = .utilityWindow
        panel.delegate = self

        panel.onCancel = { [weak self] in self?.hide() }
        panel.onCommandReturn = { [weak self] in self?.submit(asTask: true) }

        let view = QuickCaptureView(
            model: model,
            onSubmit: { [weak self] asTask in self?.submit(asTask: asTask) }
        )
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = [.preferredContentSize]
        panel.contentView = hosting
        panel.setContentSize(hosting.fittingSize)
        return panel
    }

    private func position(_ panel: NSPanel) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            panel.center()
            return
        }
        let visible = screen.visibleFrame
        let size = panel.frame.size
        let x = visible.midX - size.width / 2
        let centerY = visible.minY + visible.height * 2 / 3
        let y = min(centerY - size.height / 2, visible.maxY - size.height - 20)
        panel.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
    }

    func windowDidResignKey(_ notification: Notification) {
        hide(restoringFocus: false)
    }
}

private final class QuickCapturePanel: NSPanel {
    var onCancel: (() -> Void)?
    var onCommandReturn: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if isReturn, flags == .command {
            onCommandReturn?()
            return true
        }
        if event.keyCode == 13, flags == .command {
            onCancel?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
@Observable
private final class QuickCaptureModel {
    enum Mode: Hashable {
        case thought
        case task
    }

    var text = ""
    var mode: Mode = .thought
    var hasTask = false
    var focusToken = 0
}

private struct QuickCaptureView: View {
    static let width: CGFloat = 560

    @Bindable var model: QuickCaptureModel
    let onSubmit: (_ asTask: Bool) -> Void

    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: model.mode == .task ? "sun.max.fill" : "pawprint.fill")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(model.mode == .task ? Color.orange : Color.secondary)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 28)

                TextField(placeholder, text: $model.text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 22, weight: .regular, design: .rounded))
                    .focused($focused)
                    .onSubmit { onSubmit(model.mode == .task) }
            }

            HStack(spacing: 10) {
                Picker("Save as", selection: $model.mode) {
                    Text("Thought  ↩").tag(QuickCaptureModel.Mode.thought)
                    Text("One Thing  ⌘↩").tag(QuickCaptureModel.Mode.task)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()

                Spacer()

                if model.mode == .task, model.hasTask {
                    Text("Replaces today's one thing")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("esc to close")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(width: Self.width)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(.separator.opacity(0.6), lineWidth: 0.5)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onAppear { focused = true }
        .onChange(of: model.focusToken) { focused = true }
    }

    private var placeholder: String {
        model.mode == .task ? "What's the one thing today?" : "Jot a thought…"
    }
}
