import SwiftUI

/// The first page of the dashboard: today at a glance. Days together, the weather,
/// a note for today if you wrote one, and how her day went so far.
struct OverviewPane: View {
    @Bindable var settings: AppSettings
    let focus: FocusTimer
    let stats: TypingStats
    let weather: WeatherService
    let oneThing: OneThingStore
    let distanceKm: Double?
    let partnerName: String?
    var partnerKeys: Int?
    var partnerFocus: Int?


    private let personal = PersonalContent.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header

                // Two even rows: the two of you, then her day.
                Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                    GridRow {
                        card("Together", personal.togetherText ?? "—", "heart.fill", tint: .pink,
                             caption: personal.daysTogether.map { "\($0.formatted()) days" } ?? "Add your date in Personal.json")
                        card("Distance", distanceValue, "location.fill", tint: .blue, caption: distanceCaption)
                    }
                    GridRow {
                        TimelineView(.periodic(from: .now, by: 30)) { _ in
                            versus("Focus today", "timer", tint: .orange,
                                   mine: Int(focus.focusedSecondsToday), theirs: partnerFocus, format: Self.minutes)
                        }
                        versus("Keys today", "keyboard", tint: .gray,
                               mine: stats.todayTotal, theirs: partnerKeys, format: { $0.formatted() })
                    }
                }

                GroupBox("Your one thing") {
                    OneThingCard(store: oneThing).padding(4)
                }

                if let note = personal.noteForToday {
                    GroupBox {
                        Label(note, systemImage: "envelope.open.fill")
                            .font(.title3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                    } label: { Text("A note for today") }
                }

                weatherBox
            }
            .padding(20)
        }
        .navigationTitle("Today")
        .onAppear {
            stats.sample()
            Task { await weather.refresh() }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(Self.greeting(dog: settings.dogName)).font(.system(size: 26, weight: .bold, design: .rounded))
            Text(Date.now.formatted(date: .complete, time: .omitted)).foregroundStyle(.secondary)
        }
    }

    private var weatherBox: some View {
        GroupBox("Weather") {
            VStack(alignment: .leading, spacing: 10) {
                if let f = weather.today {
                    HStack(spacing: 14) {
                        Image(systemName: f.symbol).symbolRenderingMode(.multicolor).font(.system(size: 34))
                        VStack(alignment: .leading) {
                            Text("\(f.temperature)° · \(f.summary)").font(.title3.weight(.semibold))
                            Text("High \(f.high)° · low \(f.low)° · rain \(f.rainChance)%").foregroundStyle(.secondary)
                        }
                    }
                    if let city = weather.cityName {
                        Label(city, systemImage: "location.fill").font(.caption).foregroundStyle(.secondary)
                    }
                } else if weather.cityName != nil {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Allow location in Settings → Location, and he'll tell you the weather each morning.")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(4)
        }
    }

    /// A card comparing the two of you (you first); a crown for whoever's ahead.
    private func versus(_ title: String, _ icon: String, tint: Color, mine: Int, theirs: Int?,
                        format: @escaping (Int) -> String) -> some View {
        let them = partnerName ?? "Them"
        return VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            if let theirs {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    stat("You", format(mine), lead: mine > theirs)
                    stat(them, format(theirs), lead: theirs > mine)
                }
            } else {
                Text(format(mine))
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text(partnerName == nil ? "Pair to compare" : "Waiting for \(them)'s numbers")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 86, alignment: .topLeading)
        .padding(14)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func stat(_ who: String, _ value: String, lead: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(lead ? "\(who) 👑" : who).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    static func minutes(_ seconds: Int) -> String {
        let m = seconds / 60
        return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
    }

    private var distanceValue: String {
        guard let km = distanceKm else { return "—" }
        return km < 1 ? "Together!" : "\(Int(km.rounded()).formatted()) km"
    }

    private var distanceCaption: String {
        if distanceKm != nil { return partnerName.map { "apart from \($0)" } ?? "apart" }
        return partnerName == nil ? "Pair in Messages to see it" : "Waiting for their location"
    }

    /// One stat card: same height, same type sizes, in every slot.
    private func card(_ title: String, _ value: String, _ icon: String, tint: Color, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .labelStyle(TintedIconLabel(tint: tint))
            Text(value)
                .font(.system(size: 24, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 86, alignment: .topLeading)
        .padding(14)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    static func greeting(now: Date = .now, dog: String = "") -> String {
        let name = PersonalContent.shared.humanName.flatMap { $0.isEmpty ? nil : ", \($0)" } ?? ""
        switch Calendar.current.component(.hour, from: now) {
        case 5..<12: return "Good morning\(name)"
        case 12..<18: return "Good afternoon\(name)"
        default: return "Good evening\(name)"
        }
    }
}

/// A label whose icon takes a colour while the title stays secondary.
private struct TintedIconLabel: LabelStyle {
    let tint: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.foregroundStyle(tint)
            configuration.title
        }
    }
}
