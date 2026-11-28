import SwiftUI

@main
struct BassottoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra("Bassotto", systemImage: "pawprint.fill") {
            MenuContent(app: appDelegate)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let settings = AppSettings()
    let focus = FocusTimer()
    let stats = TypingStats()
    lazy var stage = StageController(settings: settings, focus: focus)
    lazy var dashboard = DashboardWindow { [unowned self] in
        DashboardView(settings: settings, focus: focus, stats: stats, stage: stage)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        stage.openDashboard = { [unowned self] in dashboard.show() }
        stage.start()
        stats.start()
    }
}

private struct MenuContent: View {
    let app: AppDelegate
    @State private var opensAtLogin = LaunchAtLogin.isEnabled

    var body: some View {
        Button("Open Dashboard…") { app.dashboard.show() }
            .keyboardShortcut(",")
        Button(app.focus.isRunning ? "Stop focus session" : "Start focus (\(app.settings.focusMinutes) min)") {
            app.focus.toggle(minutes: app.settings.focusMinutes)
        }
        Divider()
        Button(app.stage.isVisible ? "Put to bed" : "Wake up") { app.stage.toggleVisible() }
        Toggle("Open at login", isOn: $opensAtLogin)
            .onChange(of: opensAtLogin) { _, enabled in
                opensAtLogin = LaunchAtLogin.set(enabled)
            }
        Divider()
        Button("Quit") { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q")
    }
}
