import SwiftUI

/// The first page of the dashboard: today at a glance. Days together, the weather,
/// a note for today if you wrote one, and how her day went so far.
struct OverviewPane: View {
    @Bindable var settings: AppSettings
    let focus: FocusTimer
    let stats: TypingStats
    let weather: WeatherService

    @State private var cityQuery = ""
    @State private var cityError: String?
    @State private var savingCity = false

    private let personal = PersonalContent.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header

                HStack(alignment: .top, spacing: 12) {
                    if let days = personal.daysTogether {
                        card("Together", "\(days)", "heart.fill", caption: days == 1 ? "day" : "days")
                    }
                    card("Focus today", "\(focus.completedToday)", "timer",
                         caption: focus.breaksToday == 1 ? "1 break" : "\(focus.breaksToday) breaks")
                    card("Keys today", stats.todayTotal.formatted(), "keyboard", caption: nil)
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

                GroupBox("End-of-day summary") {
                    Stepper(value: $settings.eveningHour, in: 15...23) {
                        LabeledContent("He sums up your day at", value: "\(settings.eveningHour):00")
                    }
                    .padding(4)
                }
            }
            .padding(20)
        }
        .navigationTitle("Today")
        .onAppear {
            stats.sample()
            cityQuery = weather.cityName ?? ""
            Task { await weather.refresh() }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(Self.greeting()).font(.system(size: 26, weight: .bold, design: .rounded))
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
                } else if weather.cityName != nil {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Pick her city and he'll tell her the weather each morning.").foregroundStyle(.secondary)
                }
                HStack {
                    TextField("City", text: $cityQuery).textFieldStyle(.roundedBorder).onSubmit(saveCity)
                    Button("Set", action: saveCity).disabled(cityQuery.trimmingCharacters(in: .whitespaces).isEmpty || savingCity)
                }
                if let cityError { Text(cityError).font(.caption).foregroundStyle(.red) }
            }
            .padding(4)
        }
    }

    private func saveCity() {
        savingCity = true
        cityError = nil
        Task {
            defer { savingCity = false }
            do {
                cityQuery = try await weather.setCity(cityQuery)
                await weather.refresh()
            } catch WeatherError.notFound {
                cityError = "Couldn't find that city."
            } catch {
                cityError = "No connection right now. Try again later."
            }
        }
    }

    private func card(_ title: String, _ value: String, _ icon: String, caption: String?) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 4) {
                Label(title, systemImage: icon).font(.subheadline).foregroundStyle(.secondary)
                Text(value).font(.system(size: 28, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(caption ?? " ").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    static func greeting(now: Date = .now) -> String {
        let name = PersonalContent.shared.humanName.flatMap { $0.isEmpty ? nil : ", \($0)" } ?? ""
        switch Calendar.current.component(.hour, from: now) {
        case 5..<12: return "Good morning\(name)"
        case 12..<18: return "Good afternoon\(name)"
        default: return "Good evening\(name)"
        }
    }
}
