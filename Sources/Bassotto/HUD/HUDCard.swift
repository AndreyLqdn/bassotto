import AppKit
import SwiftUI

/// A floating card at the top of the screen (just under the menu bar) for moments like
/// "focus started" or "time for a break", with a few quick buttons. Native SwiftUI on a
/// non-activating panel, so it never steals focus from what she's doing.
@MainActor
final class HUD {
    struct Button: Identifiable {
        let id = UUID()
        let title: String
        var prominent = false
        let action: () -> Void
    }

    /// Called whenever she presses a button on a card (used to silence the alarm).
    var onAnyButton: () -> Void = {}
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?

    func show(icon: String, tint: [Color], title: String, message: String,
              buttons: [Button], dismissAfter seconds: TimeInterval = 8) {
        hideTask?.cancel()
        let view = HUDCardView(icon: icon, tint: tint, title: title, message: message,
                               buttons: buttons.map { b in Button(title: b.title, prominent: b.prominent) { [weak self] in
                                   self?.onAnyButton(); b.action(); self?.hide()
                               } })
        let host = NSHostingView(rootView: view)
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize

        let panel = self.panel ?? Self.makePanel()
        panel.contentView = host
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let v = screen.visibleFrame
            panel.setFrame(CGRect(x: v.midX - size.width / 2, y: v.maxY - size.height - 10, width: size.width, height: size.height), display: true)
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.22; panel.animator().alphaValue = 1 }
        self.panel = panel

        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    func hide() {
        hideTask?.cancel()
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; panel.animator().alphaValue = 0 }) {
            MainActor.assumeIsolated { panel.orderOut(nil) }
        }
    }

    private static func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        return p
    }
}

private struct HUDCardView: View {
    let icon: String
    let tint: [Color]
    let title: String
    let message: String
    let buttons: [HUD.Button]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(LinearGradient(colors: tint, startPoint: .topLeading, endPoint: .bottomTrailing))
                    Image(systemName: icon).font(.system(size: 20, weight: .semibold)).foregroundStyle(.white)
                }
                .frame(width: 46, height: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 20, weight: .bold, design: .rounded)).monospacedDigit()
                    Text(message).font(.system(size: 14)).foregroundStyle(.secondary)
                }
            }
            if !buttons.isEmpty {
                HStack(spacing: 8) {
                    ForEach(buttons) { b in
                        SwiftUI.Button(b.title, action: b.action)
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.large)
                            .tint(b.prominent ? .accentColor : nil)
                    }
                }
            }
        }
        .padding(18)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .fixedSize()
        .padding(8)
    }
}
