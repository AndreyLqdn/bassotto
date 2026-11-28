import Charts
import SwiftUI

/// The dashboard: a native window with a sidebar. Dog (looks & behaviour), Focus
/// (Pomodoro) and Stats (typing). Built only from Apple's SwiftUI components and Charts.
struct DashboardView: View {
    @Bindable var settings: AppSettings
    let focus: FocusTimer
    let stats: TypingStats
    let stage: StageController
    let weather: WeatherService

    enum Section: String, CaseIterable, Identifiable {
        case today, dog, focus, stats
        var id: String { rawValue }
        var title: String { switch self { case .today: "Today"; case .dog: "Your dog"; case .focus: "Focus"; case .stats: "Typing stats" } }
        var icon: String { switch self { case .today: "sun.horizon.fill"; case .dog: "pawprint.fill"; case .focus: "timer"; case .stats: "chart.bar.fill" } }
    }

    @State private var section: Section? = .today

    var body: some View {
        NavigationSplitView {
            List(Section.allCases, selection: $section) { s in
                Label(s.title, systemImage: s.icon).tag(s)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
        } detail: {
            switch section ?? .today {
            case .today: OverviewPane(settings: settings, focus: focus, stats: stats, weather: weather)
            case .dog: DogPane(settings: settings, stage: stage)
            case .focus: FocusPane(settings: settings, focus: focus)
            case .stats: StatsPane(stats: stats)
            }
        }
        .frame(minWidth: 680, minHeight: 460)
    }
}

// MARK: - Dog

private struct DogPane: View {
    @Bindable var settings: AppSettings
    let stage: StageController

    var body: some View {
        Form {
            Section("Coat") {
                HStack(spacing: 14) {
                    ForEach(Coat.allCases) { coat in
                        Button {
                            settings.coat = coat
                            stage.applyCoat()
                        } label: {
                            VStack(spacing: 6) {
                                Circle()
                                    .fill(Color(cgColor: coat.color))
                                    .frame(width: 34, height: 34)
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1))
                                    .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: settings.coat == coat ? 3 : 0).padding(-4))
                                Text(coat.name).font(.caption)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("When you click him") {
                Picker("Click action", selection: $settings.clickAction) {
                    ForEach(ClickAction.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            }

            Section("Size") {
                Slider(value: $settings.dogScale, in: 0.7...1.8, step: 0.1) {
                    Text("Size")
                } minimumValueLabel: {
                    Image(systemName: "pawprint").font(.caption)
                } maximumValueLabel: {
                    Image(systemName: "pawprint.fill").font(.title3)
                }
                .onChange(of: settings.dogScale) { _, _ in stage.applyScale() }
            }

            Section {
                LabeledContent("Spot", value: settings.customOrigin == nil ? "On the Dock, by the Trash" : "Where you put him")
                Button("Put him back on the Dock") { stage.resetPosition() }
                    .disabled(settings.customOrigin == nil)
            } header: {
                Text("Position")
            } footer: {
                Text("Drag him anywhere on your screen and he'll stay there.")
            }

            Section {
                Toggle("Show him on screen", isOn: Binding(get: { stage.isVisible }, set: { _ in stage.toggleVisible() }))
                Toggle("Sounds", isOn: $settings.soundsOn)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Your dog")
    }
}

// MARK: - Focus

private struct FocusPane: View {
    @Bindable var settings: AppSettings
    let focus: FocusTimer

    var body: some View {
        Form {
            Section {
                VStack(spacing: 14) {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        let remaining = focus.isRunning ? focus.remaining : TimeInterval(settings.focusMinutes * 60)
                        VStack(spacing: 10) {
                            Text(Self.clock(remaining))
                                .font(.system(size: 54, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                            ProgressView(value: focus.isRunning ? 1 - remaining / max(focus.duration, 1) : 0)
                                .frame(maxWidth: 320)
                        }
                    }
                    Button(focus.isRunning ? "Stop" : "Start focus") { focus.toggle(minutes: settings.focusMinutes) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }

            Section("Session") {
                Stepper(value: $settings.focusMinutes, in: 5...120, step: 5) {
                    LabeledContent("Length", value: "\(settings.focusMinutes) min")
                }
                .disabled(focus.isRunning)
                Stepper(value: $settings.breakMinutes, in: 1...30) {
                    LabeledContent("Break", value: "\(settings.breakMinutes) min")
                }
                LabeledContent("Completed today", value: "\(focus.completedToday)")
            }

            Section {
                Text("A bar under him shows the time left. When it's done he lets you know, with a notification and a soft sound.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Focus")
    }

    static func clock(_ t: TimeInterval) -> String {
        let s = Int(t.rounded(.up))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

// MARK: - Stats

private struct StatsPane: View {
    let stats: TypingStats

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    tile("Today", stats.todayTotal.formatted(), "keyboard")
                    tile("Best day", stats.bestDay.map { $0.total.formatted() } ?? "–", "trophy.fill",
                         caption: stats.bestDay?.date.formatted(.dateTime.day().month()))
                    tile("All time", stats.allTime.formatted(), "sum")
                }

                GroupBox("Today, by hour") {
                    Chart {
                        ForEach(Array(stats.today.enumerated()), id: \.offset) { hour, count in
                            BarMark(x: .value("Hour", hour), y: .value("Keys", count))
                                .foregroundStyle(Color.accentColor.gradient)
                                .cornerRadius(3)
                        }
                    }
                    .chartXScale(domain: 0...23)
                    .chartXAxis { AxisMarks(values: [0, 6, 12, 18, 23]) { AxisValueLabel() } }
                    .frame(height: 160)
                    .padding(.top, 6)
                }

                GroupBox("Last 7 days") {
                    Chart(stats.lastWeek, id: \.date) { day in
                        BarMark(x: .value("Day", day.date, unit: .day), y: .value("Keys", day.total))
                            .foregroundStyle(Color.accentColor.gradient)
                            .cornerRadius(4)
                    }
                    .chartXAxis { AxisMarks(values: .stride(by: .day)) { AxisValueLabel(format: .dateTime.weekday(.abbreviated)) } }
                    .frame(height: 160)
                    .padding(.top, 6)
                }

                Label("Counted on this Mac only. Bassotto counts how many keys you press, never which ones.", systemImage: "lock.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
        }
        .navigationTitle("Typing stats")
        .onAppear { stats.sample() }
    }

    private func tile(_ title: String, _ value: String, _ icon: String, caption: String? = nil) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 4) {
                Label(title, systemImage: icon).font(.subheadline).foregroundStyle(.secondary)
                Text(value).font(.system(size: 28, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(caption ?? " ").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Window

/// Hosts the dashboard in a regular window (the app itself lives in the menu bar).
@MainActor
final class DashboardWindow {
    private var window: NSWindow?
    private let makeView: () -> DashboardView

    init(makeView: @escaping () -> DashboardView) { self.makeView = makeView }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 760, height: 520),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Bassotto"
            w.toolbarStyle = .unified
            w.contentViewController = NSHostingController(rootView: makeView())
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
