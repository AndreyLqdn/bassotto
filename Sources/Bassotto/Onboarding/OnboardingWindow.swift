import AppKit
import SwiftUI

/// First-launch "Setup Assistant": unwrap the gift, name the dog, pick his coat, opt in to the
/// extras, done. Self-contained: it talks to the rest of the app only through `Callbacks`.
///
///     if OnboardingWindow.isNeeded {
///         OnboardingWindow(callbacks: .init(...)).show()
///     }
///
/// The window keeps itself alive while it is on screen. Closing it early (red button) does not
/// mark onboarding as done, so it comes back on the next launch.
@MainActor
final class OnboardingWindow {
    struct Callbacks {
        /// Each returns whether access was granted. Called on the main actor.
        var requestNotifications: @MainActor () async -> Bool
        var requestCalendar: @MainActor () async -> Bool
        var requestLocation: @MainActor () async -> Bool
        /// Called once, on Done, with the toggle's final value.
        var setOpenAtLogin: @MainActor (Bool) -> Void
        /// Called once, on Done, after `onboarded` is saved. `coatIndex` follows
        /// cream, red, chocolate, black, dapple.
        var finish: @MainActor (_ name: String, _ coatIndex: Int) -> Void
    }

    static let defaultsKey = "onboarded"
    static var isNeeded: Bool { !UserDefaults.standard.bool(forKey: defaultsKey) }

    static let size = CGSize(width: 560, height: 460)

    private let callbacks: Callbacks
    private let model: OnboardingModel
    private var window: NSWindow?
    private var delegate: OnboardingWindowDelegate?
    /// Keeps the controller alive while its window is open, even if the caller drops it.
    private static var onScreen: OnboardingWindow?

    init(callbacks: Callbacks) {
        self.callbacks = callbacks
        self.model = OnboardingModel(callbacks: callbacks)
        model.onDone = { [weak self] in self?.complete() }
    }

    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        Self.onScreen = self
        NSApp.activateIgnoringOtherApps()
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: Self.size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = "Welcome to Bassotto"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenNone]
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        let host = NSHostingView(rootView: OnboardingRootView(model: model))
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: Self.size)
        window.contentView = host
        window.setContentSize(Self.size)

        let delegate = OnboardingWindowDelegate { [weak self] in self?.windowClosed() }
        window.delegate = delegate
        self.delegate = delegate
        return window
    }

    private func complete() {
        UserDefaults.standard.set(true, forKey: Self.defaultsKey)
        callbacks.setOpenAtLogin(model.openAtLogin)
        callbacks.finish(model.trimmedName, model.coatIndex)
        window?.close()
    }

    private func windowClosed() {
        window?.delegate = nil
        window = nil
        delegate = nil
        if Self.onScreen === self { Self.onScreen = nil }
    }
}

@MainActor
private final class OnboardingWindowDelegate: NSObject, NSWindowDelegate {
    let onClose: () -> Void
    init(onClose: @escaping () -> Void) { self.onClose = onClose }
    func windowWillClose(_ notification: Notification) { onClose() }
}

// MARK: - Model

@MainActor @Observable
final class OnboardingModel {
    enum Step: Int, CaseIterable { case reveal, name, coat, permissions, finish }
    enum Access { case idle, asking, granted, denied }
    enum Permission: CaseIterable { case notifications, calendar, location }

    static let nameSuggestions = ["Biscotto", "Noodle", "Pepe", "Gnocchi"]
    static let maxNameLength = 20

    private(set) var step: Step = .reveal
    /// Direction of the last move, for the page transition.
    private(set) var forward = true
    var giftOpened = false
    var name = ""
    var coatIndex = 0
    var openAtLogin = true
    var access: [Permission: Access] = [:]

    @ObservationIgnored let callbacks: OnboardingWindow.Callbacks
    @ObservationIgnored var onDone: () -> Void = {}

    init(callbacks: OnboardingWindow.Callbacks) { self.callbacks = callbacks }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var canContinue: Bool {
        switch step {
        case .reveal: giftOpened
        case .name: !trimmedName.isEmpty
        default: true
        }
    }

    func next() {
        guard canContinue else { return }
        if step == .finish { onDone(); return }
        forward = true
        step = Step(rawValue: step.rawValue + 1) ?? .finish
    }

    func back() {
        guard step != .reveal else { return }
        forward = false
        step = Step(rawValue: step.rawValue - 1) ?? .reveal
    }

    func request(_ permission: Permission) {
        guard access[permission, default: .idle] != .asking else { return }
        access[permission] = .asking
        let ask: @MainActor () async -> Bool = switch permission {
        case .notifications: callbacks.requestNotifications
        case .calendar: callbacks.requestCalendar
        case .location: callbacks.requestLocation
        }
        Task { @MainActor in
            let granted = await ask()
            access[permission] = granted ? .granted : .denied
        }
    }
}
