import Charts
import SwiftUI

/// The dashboard: a native window with a sidebar. Today, Dog (looks), Focus (Pomodoro),
/// Messages (with your person), Stats (typing) and Settings. Apple's SwiftUI and Charts only.
struct DashboardView: View {
    let app: AppDelegate
    @Bindable var nav: DashboardNav

    enum Section: String, CaseIterable, Identifiable {
        case today, focus, onething, messages, dog, forPartner, stats, settings
        var id: String { rawValue }
        var title: String {
            switch self {
            case .today: "Today"; case .onething: "One Thing"; case .dog: "Your dog"; case .focus: "Focus"
            case .messages: "Messages"; case .forPartner: "For your person"; case .stats: "Typing stats"; case .settings: "Settings"
            }
        }
        var icon: String {
            switch self {
            case .today: "sun.horizon.fill"; case .onething: "1.circle.fill"; case .dog: "pawprint.fill"; case .focus: "timer"
            case .messages: "bubble.left.and.bubble.right.fill"; case .forPartner: "heart.text.square.fill"
            case .stats: "chart.bar.fill"; case .settings: "gearshape.fill"
            }
        }
    }

    init(app: AppDelegate) {
        self.app = app
        self.nav = app.dashboard.nav
    }

    var body: some View {
        NavigationSplitView {
            List(Section.allCases, selection: $nav.section) { s in
                Label(s == .forPartner ? "For \(app.messenger.partnerName ?? "your person")" : s.title, systemImage: s.icon)
                    .badge(s == .messages ? app.messenger.unreadCount : 0)
                    .tag(s)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
        } detail: {
            switch nav.section ?? .today {
            case .today:
                OverviewPane(settings: app.settings, focus: app.focus, stats: app.stats, weather: app.weather,
                             oneThing: app.oneThing, distanceKm: app.distanceKm, partnerName: app.messenger.partnerName,
                             partnerKeys: app.messenger.partnerKeysToday, partnerFocus: app.messenger.partnerFocusToday)
            case .onething: OneThingPane(store: app.oneThing)
            case .dog: DogPane(settings: app.settings, stage: app.stage)
            case .focus: FocusPane(settings: app.settings, focus: app.focus)
            case .messages:
                MessagesPane(messenger: app.messenger, distanceKm: app.distanceKm,
                             shareLocation: Binding(get: { app.settings.shareLocation }, set: { on in
                                 app.settings.shareLocation = on
                                 if on { app.location.requestAndStart() }
                             }))
                    .onAppear { app.clearMessageBadges() }
            case .forPartner: ForPartnerPane(store: app.personal, messenger: app.messenger)
            case .stats: StatsPane(stats: app.stats)
            case .settings: SettingsPane(app: app, settings: app.settings, companion: app.companion)
            }
        }
        .frame(minWidth: 720, minHeight: 500)
    }
}

/// Which page the dashboard shows (so the dog can open it on Messages, for instance).
@MainActor
@Observable
final class DashboardNav {
    var section: DashboardView.Section? = .today
}

// MARK: - Dog

private struct DogPane: View {
    @Bindable var settings: AppSettings
    let stage: StageController

    var body: some View {
        Form {
            Section("Name") {
                TextField("His name", text: $settings.dogName, prompt: Text("Give him a name"))
            }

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
                                    .overlay {
                                        if coat == .dapple, let image = Coat.dappleImage {
                                            Image(nsImage: image).resizable().scaledToFill()
                                                .frame(width: 34, height: 34).clipShape(Circle())
                                        }
                                    }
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

            Section("Wearing") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 10)], spacing: 10) {
                    ForEach(Accessory.allCases) { item in
                        Button {
                            settings.accessory = item
                            stage.applyAccessory()
                        } label: {
                            VStack(spacing: 6) {
                                Image(systemName: item.symbol).font(.title3).frame(height: 24)
                                Text(item.label).font(.caption)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(settings.accessory == item ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(settings.accessory == item ? Color.accentColor : .clear, lineWidth: 2))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }

            Section {
                Toggle("Show my one thing under him", isOn: $settings.showOneThing)
                    .onChange(of: settings.showOneThing) { _, _ in stage.updateFocusText() }
            } header: {
                Text("Clicks")
            } footer: {
                Text("Click him for the quick menu. Double-click to start or stop a focus session.")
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

    private static let lengths = [0, 60, 90, 120, 180, 240]

    var body: some View {
        Form {
            Section {
                VStack(spacing: 14) {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        let remaining = focus.isRunning ? focus.remaining : TimeInterval(settings.focusMinutes * 60)
                        VStack(spacing: 8) {
                            Text(focus.isRunning ? (focus.mode == .focus ? "Focusing" : "On a break") : "Ready")
                                .font(.headline).foregroundStyle(.secondary)
                            Text(Self.clock(remaining))
                                .font(.system(size: 54, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                            ProgressView(value: focus.isRunning ? 1 - remaining / max(focus.duration, 1) : 0)
                                .tint(focus.mode == .rest && focus.isRunning ? .teal : .orange)
                                .frame(maxWidth: 320)
                            if let s = focus.session {
                                Text("Round \(s.roundsDone + (focus.mode == .focus ? 1 : 0)) of ~\(s.plannedRounds) · until \(s.endsAt.formatted(date: .omitted, time: .shortened))")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                    HStack(spacing: 10) {
                        if focus.isRunning {
                            if focus.mode == .rest, focus.session != nil {
                                Button("Skip break") { focus.skipBreak() }.controlSize(.large)
                            }
                            Button(focus.session != nil ? "End session" : "Stop", role: .destructive) { focus.stop() }
                                .controlSize(.large)
                        } else {
                            Button(settings.sessionMinutes > settings.focusMinutes
                                   ? "Start \(Companion.hours(settings.sessionMinutes)) session" : "Start focus") {
                                settings.startFocus(on: focus)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                            .controlSize(.large)
                            .keyboardShortcut(.defaultAction)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }

            Section {
                Picker("Session", selection: $settings.sessionMinutes) {
                    ForEach(Self.lengths, id: \.self) { m in
                        Text(m == 0 ? "Just one round" : Companion.hours(m)).tag(m)
                    }
                }
                Stepper(value: $settings.focusMinutes, in: 5...120, step: 5) {
                    LabeledContent("Focus", value: "\(settings.focusMinutes) min")
                }
                Stepper(value: $settings.breakMinutes, in: 1...30) {
                    LabeledContent("Short break", value: "\(settings.breakMinutes) min")
                }
                Stepper(value: $settings.longBreakMinutes, in: 5...45, step: 5) {
                    LabeledContent("Long break", value: "\(settings.longBreakMinutes) min")
                }
                Stepper(value: $settings.longBreakEvery, in: 2...8) {
                    LabeledContent("Long break every", value: "\(settings.longBreakEvery) rounds")
                }
            } header: {
                Text("Pomodoro")
            }
            .disabled(focus.isRunning)

            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 12)], spacing: 12) {
                    ForEach(FocusScreenStyle.allCases) { style in
                        Button { settings.focusScreen = style } label: {
                            VStack(spacing: 6) {
                                FocusScreenThumbnail(style: style, width: 112, tint: settings.minimalTint,
                                                     arcTint: settings.arcTint, bassottoTint: settings.bassottoTint)
                                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
                                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .strokeBorder(Color.accentColor, lineWidth: settings.focusScreen == style ? 2.5 : 0)
                                        .padding(-3))
                                Text(style.label).font(.caption)
                                    .foregroundStyle(settings.focusScreen == style ? .primary : .secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Focus screen: \(style.label)")
                        .accessibilityAddTraits(settings.focusScreen == style ? .isSelected : [])
                    }
                }
                .padding(.vertical, 6)
                switch settings.focusScreen {
                case .minimal:
                    LabeledContent("Colour") {
                        HStack(spacing: 10) {
                            ForEach(MinimalTint.allCases) { tint in
                                TintSwatch(label: tint.label, fill: Color(hex: tint.core), ring: Color(hex: tint.ink),
                                           selected: settings.minimalTint == tint) { settings.minimalTint = tint }
                            }
                        }
                    }
                case .arc:
                    ScreenTintRow(selection: $settings.arcTint)
                case .bassotto:
                    ScreenTintRow(selection: $settings.bassottoTint)
                default:
                    EmptyView()
                }
            } header: {
                Text("Focus screen")
            } footer: {
                Text("A calm full-screen timer that opens when a focus round starts. Press Esc or the corner button to minimize it; the timer keeps running and the menu bar can bring it back.")
            }

            Section("Today") {
                LabeledContent("Focused", value: Self.duration(focus.focusedSecondsToday))
                LabeledContent("Rounds", value: "\(focus.completedToday)")
                LabeledContent("Breaks", value: "\(focus.breaksToday)")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Focus")
    }

    static func clock(_ t: TimeInterval) -> String {
        let s = Int(t.rounded(.up))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let m = Int(seconds / 60)
        return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m) min"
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
final class DashboardWindow: NSObject, NSWindowDelegate {
    let nav = DashboardNav()
    private var window: NSWindow?
    private let makeView: () -> DashboardView

    init(makeView: @escaping () -> DashboardView) { self.makeView = makeView }

    /// The app that was in front before the dashboard opened (it gets the keyboard back on close).
    private var previousApp: NSRunningApplication?

    /// Opens the dashboard and gives it the keyboard. Bassotto lives only in the menu bar (an
    /// "accessory" app, never in the Dock), and macOS won't make such an app active with a plain
    /// `activate()` while another app is in front, so typing went to the app behind. It now
    /// takes the front explicitly (see `activateIgnoringOtherApps`) and stays out of the Dock.
    /// Not miniaturizable: a minimized window would sit in the Dock.
    func show(section: DashboardView.Section? = nil) {
        if let section { nav.section = section }
        if window == nil {
            let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 560),
                             styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Bassotto"
            w.toolbarStyle = .unified
            w.contentViewController = NSHostingController(rootView: makeView())
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            window = w
        }
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier { previousApp = front }
        let wasVisible = window?.isVisible == true
        NSApp.activateIgnoringOtherApps()
        if !wasVisible { centreOnScreen() }
        window?.makeKeyAndOrderFront(nil)
        // Its content settles its size a moment later (and grew it to the right): centre again.
        if !wasVisible { DispatchQueue.main.async { [weak self] in self?.centreOnScreen() } }
        // Activation can land a moment later: make sure the window ends up key.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let window = self?.window, window.isVisible, !window.isKeyWindow else { return }
            NSApp.activateIgnoringOtherApps()
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// Dead centre of the screen she's working on (the one with the pointer).
    private func centreOnScreen() {
        guard let window else { return }
        window.layoutIfNeeded()
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return }
        let size = window.frame.size
        window.setFrameOrigin(CGPoint(x: (area.midX - size.width / 2).rounded(),
                                      y: (area.midY - size.height / 2).rounded()))
    }

    /// Hands the keyboard back to the app she was in: an accessory app with no window left
    /// would otherwise stay in front with nothing to type into.
    func windowWillClose(_ notification: Notification) {
        let app = previousApp
        previousApp = nil
        DispatchQueue.main.async {
            guard NSApp.isActive, let app, !app.isTerminated else { return }
            app.activate()
        }
    }
}

/// The colour row for the Arc and Bassotto focus screens.
private struct ScreenTintRow: View {
    @Binding var selection: ScreenTint

    var body: some View {
        LabeledContent("Colour") {
            HStack(spacing: 10) {
                ForEach(ScreenTint.allCases) { tint in
                    let stops = tint.gradient.map { Color(hex: $0) }
                    TintSwatch(label: tint.label,
                               fill: LinearGradient(colors: stops, startPoint: .topLeading, endPoint: .bottomTrailing),
                               ring: Color(hex: tint.glow), selected: selection == tint) { selection = tint }
                }
            }
        }
    }
}

/// One colour choice for a focus screen.
private struct TintSwatch<Fill: ShapeStyle>: View {
    let label: String
    let fill: Fill
    let ring: Color
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(fill)
                .overlay(Circle().strokeBorder(ring.opacity(0.25), lineWidth: 1))
                .frame(width: 22, height: 22)
                .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: selected ? 2.5 : 0).padding(-4))
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel("Colour: \(label)")
    }
}
