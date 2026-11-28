import SwiftUI

@main
struct BassottoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent(app: appDelegate)
        } label: {
            MenuBarLabel(focus: appDelegate.focus)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let settings = AppSettings()
    let focus = FocusTimer()
    let weather = WeatherService()
    let stats = TypingStats()
    lazy var stage = StageController(settings: settings, focus: focus)
    lazy var dashboard = DashboardWindow { [unowned self] in
        DashboardView(settings: settings, focus: focus, stats: stats, stage: stage, weather: weather)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        stage.openDashboard = { [unowned self] in dashboard.show() }
        stage.weather = weather
        stage.stats = stats
        stage.start()
        stats.start()
    }
}

/// The menu bar icon; while a session runs it also shows the minutes left ("20m").
private struct MenuBarLabel: View {
    let focus: FocusTimer
    var body: some View {
        if focus.isRunning {
            let s = focus.secondsLeft
            HStack(spacing: 4) {
                Image(systemName: focus.mode == .focus ? "pawprint.fill" : "cup.and.saucer.fill")
                Text(s >= 60 ? "\((s + 59) / 60)m" : "\(s)s").monospacedDigit()
            }
        } else {
            Image(systemName: "pawprint.fill")
        }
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
