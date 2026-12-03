import AppKit
import SwiftUI

/// A little floating field next to the dog for a quick message to her person, without opening
/// the dashboard: Return sends, Esc closes. Same look as the quick-capture panel.
///
/// It's a non-activating panel that becomes key, so it takes typing while another app stays
/// in front (like Spotlight), and that app keeps its place when the field closes.
@MainActor
final class QuickMessage: NSObject, NSWindowDelegate {
    /// Sends the text (Messenger's text path). Throws to keep the field open with the error.
    var send: (String) async throws -> Void = { _ in }
    /// After a message went out (for the dog's little "sent" reaction).
    var onSent: (String) -> Void = { _ in }

    private let model = QuickMessageModel()
    private var panel: QuickMessagePanel?
    private var previousApp: NSRunningApplication?

    var isVisible: Bool { panel?.isVisible ?? false }

    /// Opens the field just above `point` (the dog's head, in screen coordinates).
    func show(to name: String, near point: CGPoint?) {
        let panel = panel ?? makePanel()
        self.panel = panel
        if !panel.isVisible {
            let front = NSWorkspace.shared.frontmostApplication
            previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
            model.text = ""
            model.error = nil
            model.sending = false
        }
        model.name = name
        panel.setContentSize(panel.contentView?.fittingSize ?? panel.frame.size)
        position(panel, near: point)
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
        model.focusToken &+= 1
    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
        model.text = ""
        model.error = nil
        // Give the keyboard back to the app she was typing in, should it have moved.
        if let app = previousApp, !app.isTerminated, NSApp.isActive { app.activate() }
        previousApp = nil
    }

    private func submit() {
        let text = model.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !model.sending else {
            if text.isEmpty { NSSound.beep() }
            return
        }
        model.sending = true
        model.error = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.send(text)
                self.model.sending = false
                self.hide()
                self.onSent(text)
            } catch {
                self.model.sending = false
                self.model.error = error.localizedDescription
                self.panel.map { self.position($0, near: nil) }
                NSSound.beep()
            }
        }
    }

    private func makePanel() -> QuickMessagePanel {
        let panel = QuickMessagePanel(
            contentRect: NSRect(x: 0, y: 0, width: QuickMessageView.width, height: 56),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        // Above the Dock and the dog, like the quick menu it's opened from.
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 2)
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.animationBehavior = .utilityWindow
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.hide() }

        let hosting = NSHostingView(rootView: QuickMessageView(model: model, onSubmit: { [weak self] in self?.submit() }))
        panel.contentView = hosting
        panel.setContentSize(hosting.fittingSize)
        return panel
    }

    /// Centered over the dog's head, a little above it, kept on screen. With no point it stays
    /// where it is (bottom edge fixed) and only adapts to a new height.
    private func position(_ panel: NSPanel, near point: CGPoint?) {
        let size = panel.contentView?.fittingSize ?? panel.frame.size
        var origin: CGPoint
        if let point {
            origin = CGPoint(x: point.x - size.width / 2, y: point.y + 18)
        } else {
            origin = panel.frame.origin
        }
        let screen = NSScreen.screens.first { $0.frame.contains(point ?? panel.frame.origin) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
            origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - size.height - 8)
        }
        panel.setFrame(CGRect(origin: CGPoint(x: origin.x.rounded(), y: origin.y.rounded()), size: size), display: true)
    }

    func windowDidResignKey(_ notification: Notification) {
        // Clicked away: close, unless a send is still going out.
        guard !model.sending else { return }
        previousApp = nil
        hide()
    }
}

private final class QuickMessagePanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    /// The usual editing shortcuts, also while another app owns the menu bar.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command || flags == [.command, .shift] {
            let action: Selector? = switch ((event.charactersIgnoringModifiers ?? "").lowercased(), flags.contains(.shift)) {
            case ("v", false): #selector(NSText.paste(_:))
            case ("c", false): #selector(NSText.copy(_:))
            case ("x", false): #selector(NSText.cut(_:))
            case ("a", false): #selector(NSText.selectAll(_:))
            case ("z", false): Selector(("undo:"))
            case ("z", true): Selector(("redo:"))
            case ("w", false): #selector(NSWindow.performClose(_:))
            default: nil
            }
            if let action {
                if action == #selector(NSWindow.performClose(_:)) { onCancel?(); return true }
                if NSApp.sendAction(action, to: nil, from: self) { return true }
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
@Observable
private final class QuickMessageModel {
    var text = ""
    var name = ""
    var error: String?
    var sending = false
    var focusToken = 0
}

private struct QuickMessageView: View {
    static let width: CGFloat = 360

    @Bindable var model: QuickMessageModel
    let onSubmit: () -> Void

    @FocusState private var focused: Bool

    private var canSend: Bool { !model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.sending }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "bubble.left.fill")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.pink.gradient)
                    .frame(width: 20)
                    .accessibilityHidden(true)

                TextField("Message \(model.name)…", text: $model.text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($focused)
                    .onSubmit(onSubmit)
                    .disabled(model.sending)

                Button(action: onSubmit) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 22))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, canSend ? Color.accentColor : Color.secondary.opacity(0.35))
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .help("Send (Return)")
                .accessibilityLabel("Send")
            }
            .padding(.leading, 14)
            .padding(.trailing, 10)
            .padding(.vertical, 12)

            if let error = model.error {
                Divider().opacity(0.5)
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: Self.width)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.separator.opacity(0.6), lineWidth: 0.5)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onAppear { focused = true }
        .onChange(of: model.focusToken) { focused = true }
    }
}
