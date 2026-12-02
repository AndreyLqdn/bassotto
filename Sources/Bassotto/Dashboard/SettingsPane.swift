import SwiftUI

/// Everything she can tune, grouped like System Settings.
struct SettingsPane: View {
    let app: AppDelegate
    @Bindable var settings: AppSettings
    let companion: Companion

    @State private var opensAtLogin = LaunchAtLogin.isEnabled
    @State private var calendarDenied = false

    var body: some View {
        Form {
            Section("General") {
                Toggle("Sounds", isOn: $settings.soundsOn)
                Picker("Motion", selection: $settings.motion) {
                    ForEach(MotionPreference.allCases) { Text($0.label).tag($0) }
                }
                Toggle("One Thing in the menu bar", isOn: $settings.oneThingInMenuBar)
                    .help("Next to the paw. If your menu bar is full, macOS may hide the paw.")
                Toggle("Open at login", isOn: $opensAtLogin)
                    .onChange(of: opensAtLogin) { _, on in opensAtLogin = LaunchAtLogin.set(on) }
            }

            Section {
                Toggle("Keep quiet during calls", isOn: $settings.quietDuringCalls)
                    .help("While your microphone or camera is on, he won't make sounds or show reminders.")
                LabeledContent("Focus mode") {
                    if companion.focusModeOn, let until = companion.quietUntil {
                        HStack {
                            Text("Quiet until \(until.formatted(date: .omitted, time: .shortened))").foregroundStyle(.secondary)
                            Button("End") { companion.setFocusMode(minutes: nil) }
                        }
                    } else {
                        Menu("Turn on") {
                            Button("For 30 minutes") { companion.setFocusMode(minutes: 30) }
                            Button("For 1 hour") { companion.setFocusMode(minutes: 60) }
                            Button("For 2 hours") { companion.setFocusMode(minutes: 120) }
                            Button("For 4 hours") { companion.setFocusMode(minutes: 240) }
                        }
                        .fixedSize()
                    }
                }
            } header: {
                Text("Quiet")
            }

            Section {
                Stepper(value: $settings.waterEvery, in: 0...180, step: 15) {
                    LabeledContent("Water", value: settings.waterEvery == 0 ? "Off" : "Every \(settings.waterEvery) min")
                }
                Stepper(value: $settings.stretchAfter, in: 0...120, step: 10) {
                    LabeledContent("Stretch", value: settings.stretchAfter == 0 ? "Off" : "After \(settings.stretchAfter) min at the screen")
                }
                Toggle("Eye breaks (20-20-20)", isOn: $settings.eyeBreaks)
                    .help("Every 20 minutes, look at something 6 metres away for 20 seconds.")
            } header: {
                Text("Care reminders")
            }

            Section {
                Stepper(value: $settings.bedtimeHour, in: 20...26) {
                    LabeledContent("Bedtime", value: Self.hour(settings.bedtimeHour % 24))
                }
                Stepper(value: $settings.eveningHour, in: 15...23) {
                    LabeledContent("End-of-day summary", value: Self.hour(settings.eveningHour))
                }
            } header: {
                Text("Your day")
            }

            Section {
                Toggle("Heads-up before meetings", isOn: Binding(get: { settings.meetingHeadsUp }, set: { on in
                    if on {
                        Task {
                            let ok = await companion.enableMeetings()
                            settings.meetingHeadsUp = ok
                            calendarDenied = !ok
                        }
                    } else {
                        settings.meetingHeadsUp = false
                        companion.disableMeetings()
                    }
                }))
                Stepper(value: $settings.meetingLeadMinutes, in: 1...15) {
                    LabeledContent("How early", value: "\(settings.meetingLeadMinutes) min before")
                }
                .disabled(!settings.meetingHeadsUp)
                .onChange(of: settings.meetingLeadMinutes) { _, m in companion.calendar.leadMinutes = m }
                if calendarDenied {
                    Text("Calendar access is off. Turn it on in System Settings → Privacy & Security → Calendars.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("Meetings")
            }

            Section {
                LabeledContent("Weather location", value: app.weather.cityName ?? "Not set")
                Button(app.location.authorized ? "Use this Mac's location" : "Use this Mac's location…") {
                    app.location.requestAndStart()
                    if let c = app.location.coordinate {
                        app.weather.useLocation(lat: c.latitude, lon: c.longitude, city: app.location.city)
                        Task { await app.weather.refresh() }
                    }
                }
            } header: {
                Text("Location")
            }

            Section("Shortcuts") {
                LabeledContent("Quick thought or one thing", value: "⌃⌥Space")
                LabeledContent("Quick menu", value: "Click him")
                LabeledContent("Start or stop focus", value: "Double-click him")
            }

            Section("Updates") {
                let updater = app.updater
                LabeledContent("Version", value: updater.currentVersion)
                if let release = updater.available {
                    LabeledContent("Available", value: release.version)
                    if let progress = updater.progress {
                        ProgressView(value: progress)
                    }
                    Button(updater.isInstalling ? "Updating…" : "Update and relaunch") {
                        Task { await updater.install() }
                    }
                    .disabled(updater.isInstalling)
                } else {
                    Button(updater.isChecking ? "Checking…" : "Check for updates") { Task { await updater.check() } }
                        .disabled(updater.isChecking)
                }
                if let error = updater.lastError {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }
            }

            Section {
                Button("Preview a message banner") { app.previewMessageBanner() }
                Button("Show the welcome again") { app.showOnboarding() }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
    }

    private static func hour(_ h: Int) -> String {
        var c = DateComponents(); c.hour = h; c.minute = 0
        return (Calendar.current.date(from: c) ?? .now).formatted(date: .omitted, time: .shortened)
    }
}
