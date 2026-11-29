import AppKit
import SwiftUI

/// A small banner in the top-right corner, where macOS shows notifications: icon, title,
/// one line of text and a few compact buttons. It slides in, stays while the pointer is
/// over it, and slides away on its own otherwise. Native SwiftUI on a non-activating
/// panel, so it never steals focus from what she's doing.
@MainActor
final class HUD {
    struct Button: Identifiable {
        let id = UUID()
        let title: String
        var prominent = false
        let action: () -> Void
    }

    /// Pass as `icon` to show the dog (the app icon) instead of a symbol.
    static let dogIcon = "bassotto.dog"
    /// Pass as `icon` for two little paw prints (like 🐾) on the app icon's cream.
    static let pawsIcon = "bassotto.paws"

    /// Called whenever she presses a button on a card (used to silence the alarm).
    var onAnyButton: () -> Void = {}
    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?
    private var dismissAfter: TimeInterval = 8
    private var hovering = false
    private static let width: CGFloat = 356
    private static let margin: CGFloat = 10

    func show(icon: String, tint: [Color], title: String, message: String,
              buttons: [Button], dismissAfter seconds: TimeInterval = 8) {
        hideTask?.cancel()
        dismissAfter = seconds
        hovering = false
        let view = HUDBanner(
            icon: icon, tint: tint.first ?? .accentColor, title: title, message: message,
            buttons: buttons.map { b in Button(title: b.title, prominent: b.prominent) { [weak self] in
                self?.onAnyButton(); b.action(); self?.hide()
            } },
            close: { [weak self] in self?.onAnyButton(); self?.hide() },
            hover: { [weak self] inside in self?.hoverChanged(inside) })
        let host = NSHostingView(rootView: view)
        host.frame.size = CGSize(width: Self.width, height: 10)
        host.layoutSubtreeIfNeeded()
        let size = CGSize(width: Self.width, height: host.fittingSize.height)

        let panel = self.panel ?? Self.makePanel()
        panel.contentView = host
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let v = screen.visibleFrame
        let final = CGRect(x: v.maxX - size.width - Self.margin, y: v.maxY - size.height - Self.margin,
                           width: size.width, height: size.height)
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.setFrame(reduce ? final : final.offsetBy(dx: size.width * 0.4, dy: 0), display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.32
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            panel.animator().setFrame(final, display: true)
            panel.animator().alphaValue = 1
        }
        self.panel = panel
        scheduleHide(after: seconds)
    }

    func hide() {
        hideTask?.cancel()
        guard let panel, panel.isVisible else { return }
        let out = panel.frame.offsetBy(dx: panel.frame.width * 0.4, dy: 0)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            panel.animator().alphaValue = 0
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { panel.animator().setFrame(out, display: true) }
        }) {
            MainActor.assumeIsolated { panel.orderOut(nil) }
        }
    }

    /// While the pointer is over the banner it stays; when it leaves, it goes after a short pause.
    private func hoverChanged(_ inside: Bool) {
        hovering = inside
        if inside { hideTask?.cancel() } else { scheduleHide(after: min(dismissAfter, 3)) }
    }

    private func scheduleHide(after seconds: TimeInterval) {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, !self.hovering else { return }
            self.hide()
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
        p.sharingType = .none
        return p
    }
}

/// Two paw prints, one bigger and one smaller, tilted like the 🐾 emoji, in the dog's
/// charcoal on the app icon's cream background.
private struct PawsTile: View {
    private let cream = Color(red: 0.973, green: 0.945, blue: 0.878)
    private let ink = Color(red: 0.20, green: 0.19, blue: 0.19)

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(cream)
            RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(ink.opacity(0.12), lineWidth: 0.5)
            Image(systemName: "pawprint.fill")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(ink)
                .rotationEffect(.degrees(-18))
                .offset(x: -5, y: 5)
            Image(systemName: "pawprint.fill")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(ink)
                .rotationEffect(.degrees(14))
                .offset(x: 6, y: -6)
        }
        .frame(width: 32, height: 32)
    }
}

private struct HUDBanner: View {
    let icon: String
    let tint: Color
    let title: String
    let message: String
    let buttons: [HUD.Button]
    let close: () -> Void
    let hover: (Bool) -> Void

    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 11) {
                if icon == HUD.pawsIcon {
                    PawsTile()
                } else if icon == HUD.dogIcon {
                    // The dog himself (the app icon), for things from your person.
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 34, height: 34)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(tint.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    Text(message).font(.system(size: 13)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            if !buttons.isEmpty {
                HStack(spacing: 6) {
                    ForEach(buttons) { b in
                        SwiftUI.Button(action: b.action) {
                            Text(b.title).font(.system(size: 12, weight: b.prominent ? .semibold : .regular))
                                .padding(.horizontal, 4)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .tint(b.prominent ? tint : nil)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 43)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.primary.opacity(0.08)))
        .overlay(alignment: .topLeading) {
            if hovering {
                SwiftUI.Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .background(.regularMaterial, in: Circle())
                .overlay(Circle().strokeBorder(.primary.opacity(0.12)))
                .offset(x: -6, y: -6)
                .transition(.opacity)
            }
        }
        .padding(8)
        .onHover { inside in
            withAnimation(.easeOut(duration: 0.12)) { hovering = inside }
            hover(inside)
        }
    }
}
