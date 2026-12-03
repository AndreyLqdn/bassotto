import AppKit
import Observation
import SwiftUI

/// A quick menu of round glass buttons fanned in a rainbow arc above a point (the dog's head).
///
/// Buttons spring out from the center one after another (a plain fade with Reduce Motion), show
/// their title in a small capsule on hover, and the menu closes on Esc, a click elsewhere, after an
/// action, or after 6 s without hover.
@MainActor
final class RadialMenu {
    /// One button in the arc.
    struct Item {
        let symbol: String
        let title: String
        let tint: Color
        let action: @MainActor () -> Void
    }

    /// Whether the menu is on screen.
    private(set) var isShown = false

    /// True right after a click on the dog closed the menu, so that same click doesn't open
    /// it again a moment later: clicking him toggles the menu.
    var justClosedByOwnClick: Bool { Date().timeIntervalSince(closedByOwnClickAt) < 0.8 }
    private var closedByOwnClickAt = Date.distantPast

    private let model = RadialMenuModel()
    private var panel: RadialMenuPanel?
    private var monitors: [Any] = []
    private var idleTimer: Timer?
    private var hideGeneration = 0

    init() {}

    /// Shows `items` (3–5 work best) in an arc above `point`, in screen coordinates.
    func show(items: [Item], around point: CGPoint) {
        guard !items.isEmpty else { return }
        if isShown { tearDown() }
        hideGeneration += 1

        let size = RadialMenuLayout.panelSize
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        var origin = CGPoint(x: point.x - size.width / 2, y: point.y - RadialMenuLayout.centerInset)
        if let frame = screen?.frame {
            origin.x = min(max(origin.x, frame.minX), frame.maxX - size.width)
            origin.y = min(max(origin.y, frame.minY), frame.maxY - size.height)
        }
        // Center of the arc in the view's top-left coordinates, after clamping moved the panel.
        let center = CGPoint(x: point.x - origin.x, y: size.height - (point.y - origin.y))

        model.items = items.map { item in
            RadialMenuModel.Entry(symbol: item.symbol, title: item.title, tint: item.tint) { [weak self] in
                self?.hide()
                item.action()
            }
        }
        model.center = center
        model.hovered = nil
        model.expanded = false
        model.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        let panel = panel ?? makePanel()
        self.panel = panel
        panel.setFrame(CGRect(origin: origin, size: size), display: false)
        // Replace a fade-out that may still be running: a plain `alphaValue = 1` could be
        // overwritten by its last frames and leave an invisible menu.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            panel.animator().alphaValue = 1
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        panel.makeKey()
        isShown = true

        installMonitors()
        restartIdleTimer()
        DispatchQueue.main.async { [model] in model.expanded = true }
    }

    /// Fades the menu out and removes it.
    func hide() {
        guard isShown, let panel else { return }
        tearDown()
        let generation = hideGeneration
        model.expanded = false
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.15
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.hideGeneration == generation, !self.isShown else { return }
                panel.orderOut(nil)
            }
        })
    }

    // MARK: - Private

    private func tearDown() {
        isShown = false
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        idleTimer?.invalidate()
        idleTimer = nil
    }

    private func makePanel() -> RadialMenuPanel {
        let panel = RadialMenuPanel(size: RadialMenuLayout.panelSize)
        panel.onEscape = { [weak self] in self?.hide() }
        let host = FirstClickHostingView(rootView: RadialMenuView(model: model))
        host.frame = CGRect(origin: .zero, size: RadialMenuLayout.panelSize)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        return panel
    }

    private func installMonitors() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                if event.window !== self.panel {
                    if event.window is StagePanel { self.closedByOwnClickAt = Date() }
                    self.hide()
                } else if self.model.hitIndex(at: event.locationInWindow, height: RadialMenuLayout.panelSize.height) == nil {
                    self.hide()
                }
            }
            return event
        }) { monitors.append(local) }
        if let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53 else { return event }
            MainActor.assumeIsolated { self?.hide() }
            return nil
        }) { monitors.append(keys) }

        // Hover is tracked from the pointer position so it works while the app is inactive.
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: moves, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.updateHover() }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: moves, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.updateHover() }
            return event
        }) { monitors.append(local) }
    }

    private func updateHover() {
        guard let panel, isShown else { return }
        let mouse = NSEvent.mouseLocation
        let local = CGPoint(x: mouse.x - panel.frame.minX, y: mouse.y - panel.frame.minY)
        let index = model.hitIndex(at: local, height: panel.frame.height)
        guard index != model.hovered else { return }
        model.hovered = index
        if index == nil { restartIdleTimer() } else { idleTimer?.invalidate() }
    }

    private func restartIdleTimer() {
        idleTimer?.invalidate()
        idleTimer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
    }
}

// MARK: - Layout

private enum RadialMenuLayout {
    static let buttonSize: CGFloat = 44
    static let radius: CGFloat = 100
    static let startAngle: Double = 160
    static let endAngle: Double = 20
    /// Distance from the panel's bottom edge to the arc's center.
    static let centerInset: CGFloat = 24
    static let panelSize = CGSize(width: 460, height: 220)

    /// Offset of button `index` of `count` from the arc's center (top-left coordinates, y down).
    static func offset(index: Int, count: Int) -> CGSize {
        let t = count > 1 ? Double(index) / Double(count - 1) : 0.5
        let angle = (startAngle + (endAngle - startAngle) * t) * .pi / 180
        return CGSize(width: radius * cos(angle), height: -radius * sin(angle))
    }
}

// MARK: - Model

@MainActor
@Observable
private final class RadialMenuModel {
    struct Entry {
        let symbol: String
        let title: String
        let tint: Color
        let action: @MainActor () -> Void
    }

    var items: [Entry] = []
    var center: CGPoint = .zero
    var hovered: Int?
    var expanded = false
    var reduceMotion = false

    /// Index of the button under `point`, given in bottom-left window coordinates.
    func hitIndex(at point: CGPoint, height: CGFloat) -> Int? {
        let flipped = CGPoint(x: point.x, y: height - point.y)
        let reach = RadialMenuLayout.buttonSize / 2 + 4
        return items.indices.first { index in
            let offset = RadialMenuLayout.offset(index: index, count: items.count)
            return hypot(flipped.x - (center.x + offset.width), flipped.y - (center.y + offset.height)) <= reach
        }
    }
}

// MARK: - Panel

/// Transparent panel just above the Dock that can take Esc without activating the app.
private final class RadialMenuPanel: NSPanel {
    var onEscape: () -> Void = {}

    init(size: CGSize) {
        super.init(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 2)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        sharingType = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onEscape() }
}

/// Takes the very first click, so a button works even when the panel isn't the key window
/// (another app in front).
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - Views

private struct RadialMenuView: View {
    let model: RadialMenuModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(Array(model.items.enumerated()), id: \.offset) { index, item in
                button(item, index: index)
            }
        }
        .frame(width: RadialMenuLayout.panelSize.width, height: RadialMenuLayout.panelSize.height)
    }

    private func button(_ item: RadialMenuModel.Entry, index: Int) -> some View {
        let target = RadialMenuLayout.offset(index: index, count: model.items.count)
        let out = model.expanded || model.reduceMotion
        let animation: Animation = model.reduceMotion
            ? .easeOut(duration: 0.18)
            : .spring(response: 0.38, dampingFraction: 0.68).delay(model.expanded ? Double(index) * 0.045 : 0)
        let hovered = model.hovered == index

        return RadialMenuButton(item: item, hovered: hovered)
            .scaleEffect(out ? 1 : 0.3)
            .opacity(model.expanded ? 1 : 0)
            .offset(out ? target : .zero)
            .animation(animation, value: model.expanded)
            .position(model.center)
            // The hovered button (and its title above it) draws over its neighbours.
            .zIndex(hovered ? 1 : 0)
    }
}

private struct RadialMenuButton: View {
    let item: RadialMenuModel.Entry
    let hovered: Bool

    var body: some View {
        Button(action: item.action) {
            Image(systemName: item.symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(item.tint.gradient)
                .frame(width: RadialMenuLayout.buttonSize, height: RadialMenuLayout.buttonSize)
                .contentShape(Circle())
        }
        .buttonStyle(RadialPressStyle())
        .background { GlassCircle(tint: item.tint) }
        .scaleEffect(hovered ? 1.08 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: hovered)
        .overlay(alignment: .top) {
            if hovered {
                Text(item.title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
                    .offset(y: -30)
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottom)))
            }
        }
        .animation(.easeOut(duration: 0.12), value: hovered)
        .accessibilityLabel(item.title)
    }
}

private struct RadialPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// Round glass backdrop: Liquid Glass where available, otherwise a behind-window blur.
private struct GlassCircle: View {
    let tint: Color

    var body: some View {
        if #available(macOS 26, *) {
            Circle()
                .fill(.clear)
                .glassEffect(.regular.tint(tint.opacity(0.12)), in: Circle())
                .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
        } else {
            BlurView()
                .clipShape(Circle())
                .overlay(Circle().fill(tint.opacity(0.08)))
                .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 0.5))
                .overlay(Circle().strokeBorder(.black.opacity(0.08), lineWidth: 0.5).padding(-0.5))
                .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
        }
    }
}

private struct BlurView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.maskImage = NSImage(size: CGSize(width: RadialMenuLayout.buttonSize, height: RadialMenuLayout.buttonSize), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
