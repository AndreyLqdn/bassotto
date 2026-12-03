import AppKit
import SwiftUI

/// The full-screen focus screen: a calm, screensaver-like page with the countdown, on the
/// screen the mouse is on. Opens by itself when a focus round starts (if she picked a
/// template), Esc or the corner button minimizes it (the timer keeps running), and it
/// closes when the session ends. Nothing exists while it's hidden: the window and its view
/// are built on show and released on close, and the only clock is FocusTimer's own tick.
@MainActor
final class FocusScreenController {
    private let settings: AppSettings
    private let focus: FocusTimer
    private var window: FocusScreenWindow?
    /// The app she was in, to hand the keyboard back to on close.
    private var previousApp: NSRunningApplication?
    /// She minimized it: stay out of the way until this session is over.
    private var minimizedThisSession = false
    /// Builds her real dog (coat, what he's wearing) at the given scale, for the Bassotto template.
    var makeDog: (CGFloat) -> SpriteDog? = { _ in nil }
    /// The live dog on the screen right now (Bassotto template only): reacts to messages.
    private(set) var liveDog: SpriteDog?
    var isShown: Bool { window != nil }

    /// Today's one thing (nil if none or done), shown under the timer.
    var oneThing: () -> String? = { nil }
    /// The template to use when she opens it by hand while the setting is Off.
    static let fallbackStyle: FocusScreenStyle = .minimal

    init(settings: AppSettings, focus: FocusTimer) {
        self.settings = settings
        self.focus = focus
    }

    /// Whether "Show focus screen" makes sense right now.
    var isAvailable: Bool { focus.isRunning && settings.focusScreen != .off }

    // MARK: Focus hooks

    /// A round started (or was extended). A fresh focus round opens the screen.
    func roundStarted(_ mode: FocusTimer.Mode, total: TimeInterval, remaining: TimeInterval) {
        let fresh = remaining >= total - 0.5          // extend() reports less left than its total
        if mode == .focus, fresh, !minimizedThisSession { show() }
    }

    /// A round ended. Unless the session goes straight on, the screen goes away.
    func roundEnded(continuing: Bool) {
        if !continuing { minimizedThisSession = false; close() }
    }

    // MARK: Show / close

    /// Open it. `byHand` (the timer's full-screen button) works even with the setting Off.
    func show(byHand: Bool = false) {
        guard focus.isRunning, byHand || settings.focusScreen != .off else { return }
        minimizedThisSession = false
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let screen else { return }
        if let window {
            if window.screen != screen { window.setFrame(screen.frame, display: true) }
            window.makeKeyAndOrderFront(nil)
            return
        }
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front

        let window = FocusScreenWindow(frame: screen.frame)
        let style = settings.focusScreen == .off ? Self.fallbackStyle : settings.focusScreen
        let u = min(screen.frame.width / 1440, screen.frame.height / 900)
        liveDog = style == .bassotto ? makeDog(BassottoScreenMetrics.dogWidth * u / SpriteDog.baseSize.width) : nil
        window.onEscape = { [weak self] in self?.minimize() }
        let root = FocusScreenRoot(focus: focus, style: style, liveDog: liveDog, tint: settings.minimalTint,
                                  arcTint: settings.arcTint, bassottoTint: settings.bassottoTint,
                                   oneThing: oneThing, reduceMotion: settings.reduceMotion,
                                   minimize: { [weak self] in self?.minimize() })
        window.contentView = NSHostingView(rootView: root)
        self.window = window

        window.alphaValue = 0
        NSApp.activateIgnoringOtherApps()
        window.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = settings.reduceMotion ? 0.15 : 0.45
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = 1
        }
    }

    /// Esc or the corner button: hide it for the rest of this session (the menu bar can bring it back).
    func minimize() {
        minimizedThisSession = focus.isRunning
        close()
    }

    /// Minimize (or the session ended): fade out and free everything.
    func close() {
        guard let window else { return }
        self.window = nil
        liveDog = nil
        window.onEscape = nil
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = settings.reduceMotion ? 0.12 : 0.3
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            window.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated {
                window.orderOut(nil)
                window.contentView = nil
            }
        }
        previousApp?.activate()
        previousApp = nil
    }
}

/// Borderless, over everything (menu bar included), on every Space and next to full-screen
/// apps. It takes the keyboard so Esc works.
final class FocusScreenWindow: NSWindow {
    var onEscape: (() -> Void)?

    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) { onEscape?() }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape?() } else { super.keyDown(with: event) }
    }
}

/// The live screen: reads FocusTimer's once-a-second `secondsLeft` (no timer of its own),
/// and shows the controls on mouse movement, fading them a few seconds later.
private struct FocusScreenRoot: View {
    let focus: FocusTimer
    let style: FocusScreenStyle
    let liveDog: SpriteDog?
    let tint: MinimalTint
    let arcTint: ScreenTint
    let bassottoTint: ScreenTint
    let oneThing: () -> String?
    let reduceMotion: Bool
    let minimize: () -> Void

    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var lastPoke = Date.distantPast

    var body: some View {
        let face = FocusFace(seconds: focus.secondsLeft, total: Int(focus.duration), isBreak: focus.mode == .rest,
                             round: focus.session.map { "Round \($0.roundsDone + (focus.mode == .focus ? 1 : 0)) of ~\($0.plannedRounds)" },
                             oneThing: oneThing())
        FocusScreenTemplateView(
            style: style, face: face, liveDog: liveDog, tint: tint, arcTint: arcTint, bassottoTint: bassottoTint, controlsVisible: controlsVisible, reduceMotion: reduceMotion,
            actions: FocusScreenActions(
                extend: { focus.extend(minutes: 5) },
                skipBreak: focus.session != nil ? { focus.skipBreak() } : nil,
                stop: { focus.stop() },
                minimize: minimize))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.6), value: controlsVisible)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.8), value: face.isBreak)
            .onContinuousHover { phase in
                if case .active = phase { poke() }
            }
            .onAppear { poke() }
            .onDisappear { hideTask?.cancel(); hideTask = nil }
    }

    /// Mouse moved: show the controls, hide them (and the pointer) again after 3 s of stillness.
    private func poke() {
        // Hover fires on every pixel of movement: reschedule at most a few times a second.
        guard !controlsVisible || Date().timeIntervalSince(lastPoke) > 0.4 else { return }
        lastPoke = Date()
        if !controlsVisible { controlsVisible = true }
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            controlsVisible = false
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }
}
