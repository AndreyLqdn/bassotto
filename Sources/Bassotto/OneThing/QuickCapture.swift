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
            model.currentTask = store.taskDone ? nil : store.task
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
        // Return sets today's one thing; ⌘Return saves a thought.
        panel.onCommandReturn = { [weak self] in self?.submit(asTask: false) }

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
    var text = ""
    var hasTask = false
    var currentTask: String?
    var focusToken = 0
}

private struct QuickCaptureView: View {
    static let width: CGFloat = 560

    @Bindable var model: QuickCaptureModel
    let onSubmit: (_ asTask: Bool) -> Void

    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: "sun.max.fill")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.orange.gradient)
                    .frame(width: 28)

                TextField("What's the one thing today?", text: $model.text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 22, weight: .regular, design: .rounded))
                    .focused($focused)
                    .onSubmit { onSubmit(true) }
            }
            .padding(.horizontal, 22)
            .padding(.top, 24)
            .padding(.bottom, 20)

            Divider().opacity(0.5)

            HStack(spacing: 16) {
                if let task = model.currentTask {
                    Label("Today: \(task)", systemImage: "1.circle")
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .foregroundStyle(.secondary)
                } else {
                    Label("Nothing set for today yet", systemImage: "1.circle")
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 8)
                hint(model.hasTask ? "Replace one thing" : "Set one thing", keys: "↩")
                hint("Save as thought", keys: "⌘↩")
            }
            .font(.system(size: 12))
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
        }
        .frame(width: Self.width)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(.separator.opacity(0.6), lineWidth: 0.5)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onAppear { focused = true }
        .onChange(of: model.focusToken) { focused = true }
    }

    /// A quiet keyboard hint: "Set one thing ↩".
    private func hint(_ title: String, keys: String) -> some View {
        HStack(spacing: 5) {
            Text(title).foregroundStyle(.secondary)
            Text(keys)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .fixedSize()
    }
}
