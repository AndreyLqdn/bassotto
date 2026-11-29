import Foundation
import Observation

// Morning weather for the dog to announce, e.g.
// "☀️ 18° in Milan · rain this afternoon, take an umbrella ☂️".
// Uses Open-Meteo (free, no API key). The user types a city; no location permission needed.

enum WeatherError: Error, Sendable {
    case notFound
    case network
}

@MainActor @Observable final class WeatherService {

    struct Forecast: Sendable {
        let temperature: Int
        let high: Int
        let low: Int
        let rainChance: Int
        /// First local hour (0–23) from now with precipitation probability >= 50%.
        let rainLaterHour: Int?
        let code: Int
        let emoji: String
        let symbol: String   // SF Symbol name
        let summary: String  // e.g. "Partly cloudy"
    }

    /// Resolved display name, e.g. "Milan, Italy". Setting it to nil forgets the city.
    var cityName: String? {
        didSet {
            defaults.set(cityName, forKey: Keys.city)
            if cityName == nil {
                coordinates = nil
                today = nil
                defaults.removeObject(forKey: Keys.lat)
                defaults.removeObject(forKey: Keys.lon)
            }
        }
    }

    private(set) var today: Forecast?

    @ObservationIgnored private var coordinates: (lat: Double, lon: Double)?
    @ObservationIgnored private var lastFetch: Date?
    @ObservationIgnored private let defaults = UserDefaults.standard
    private static let minRefreshInterval: TimeInterval = 30 * 60

    private enum Keys {
        static let city = "weather.city"
        static let lat = "weather.lat"
        static let lon = "weather.lon"
    }

    init() {
        cityName = defaults.string(forKey: Keys.city)
        if defaults.object(forKey: Keys.lat) != nil, defaults.object(forKey: Keys.lon) != nil {
            coordinates = (defaults.double(forKey: Keys.lat), defaults.double(forKey: Keys.lon))
        }
    }

    // MARK: - Public API

    /// Geocodes `query`, stores the result and returns its display name ("Milan, Italy").
    @discardableResult
    func setCity(_ query: String) async throws -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw WeatherError.notFound }

        var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        components.queryItems = [
            URLQueryItem(name: "name", value: trimmed),
            URLQueryItem(name: "count", value: "1"),
            URLQueryItem(name: "language", value: "en"),
            URLQueryItem(name: "format", value: "json"),
        ]
        let response: GeocodingResponse = try await Self.fetch(components.url!)
        guard let place = response.results?.first else { throw WeatherError.notFound }

        let name = [place.name, place.country].compactMap { $0 }.joined(separator: ", ")
        coordinates = (place.latitude, place.longitude)
        defaults.set(place.latitude, forKey: Keys.lat)
        defaults.set(place.longitude, forKey: Keys.lon)
        cityName = name
        defaults.set(false, forKey: "weather.auto")
        lastFetch = nil  // new city: allow an immediate refresh
        today = nil
        return name
    }

    /// Uses her Mac's (approximate) location instead of a typed city. Moves of under ~5 km
    /// keep the current forecast.
    func useLocation(lat: Double, lon: Double, city: String?) {
        if let c = coordinates, abs(c.lat - lat) < 0.05, abs(c.lon - lon) < 0.05, cityName != nil { return }
        coordinates = (lat, lon)
        defaults.set(lat, forKey: Keys.lat)
        defaults.set(lon, forKey: Keys.lon)
        cityName = city ?? "Your location"
        defaults.set(true, forKey: "weather.auto")
        lastFetch = nil
        today = nil
    }

    /// True when the city comes from her Mac's location (not typed).
    var usesLocation: Bool { defaults.bool(forKey: "weather.auto") }

    /// Fetches today's forecast if a city is set. At most once per 30 minutes; errors keep the old value.
    func refresh() async {
        guard let coordinates else { return }
        if let lastFetch, Date().timeIntervalSince(lastFetch) < Self.minRefreshInterval, today != nil { return }

        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(coordinates.lat)),
            URLQueryItem(name: "longitude", value: String(coordinates.lon)),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code"),
            URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min,precipitation_probability_max,weather_code"),
            URLQueryItem(name: "hourly", value: "precipitation_probability"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "forecast_days", value: "1"),
        ]
        guard let response: ForecastResponse = try? await Self.fetch(components.url!) else { return }

        // Current local hour at the location, read from "yyyy-MM-ddTHH:mm" (already in local time).
        let nowHour = Int(response.current.time.dropFirst(11).prefix(2)) ?? 0
        let hourly = response.hourly.precipitation_probability
        let rainHour = hourly.indices.first { $0 >= nowHour && (hourly[$0] ?? 0) >= 50 }

        let code = response.current.weather_code
        let look = Self.describe(code)
        today = Forecast(
            temperature: Int(response.current.temperature_2m.rounded()),
            high: Int((response.daily.temperature_2m_max.first.flatMap { $0 } ?? response.current.temperature_2m).rounded()),
            low: Int((response.daily.temperature_2m_min.first.flatMap { $0 } ?? response.current.temperature_2m).rounded()),
            rainChance: response.daily.precipitation_probability_max.first.flatMap { $0 } ?? 0,
            rainLaterHour: rainHour,
            code: code,
            emoji: look.emoji,
            symbol: look.symbol,
            summary: look.summary
        )
        lastFetch = Date()
    }

    /// Friendly one-liner, e.g. "🌧️ 12° in Milan · rain this afternoon, take an umbrella ☂️".
    var morningLine: String? {
        guard let today, let cityName else { return nil }
        let city = cityName.split(separator: ",").first.map(String.init) ?? cityName
        let head = "\(today.emoji) \(today.temperature)° in \(city)"

        let advice: String
        if today.rainChance >= 50 {
            let snowy = (71...77).contains(today.code) || (85...86).contains(today.code)
            advice = "\(snowy ? "snow" : "rain") \(Self.when(today.rainLaterHour)), take an umbrella ☂️"
        } else if today.high <= 5 {
            advice = "high of \(today.high)°, wrap up warm 🧣"
        } else if today.high >= 28 && today.code <= 1 {
            advice = "up to \(today.high)°, sunscreen weather 😎"
        } else {
            advice = "\(today.summary.lowercased()), high \(today.high)°"
        }
        return "\(head) · \(advice)"
    }

    // MARK: - Helpers

    private static func when(_ hour: Int?) -> String {
        guard let hour else { return "later" }
        if hour >= 18 { return "this evening" }
        if hour >= 12 { return "this afternoon" }
        return "later"
    }

    /// WMO weather code -> (emoji, SF Symbol, summary).
    private static func describe(_ code: Int) -> (emoji: String, symbol: String, summary: String) {
        switch code {
        case 0: ("☀️", "sun.max.fill", "Clear")
        case 1, 2: ("⛅️", "cloud.sun.fill", "Partly cloudy")
        case 3: ("☁️", "cloud.fill", "Cloudy")
        case 45, 48: ("🌫️", "cloud.fog.fill", "Foggy")
        case 51...57: ("🌦️", "cloud.drizzle.fill", "Drizzle")
        case 61...67: ("🌧️", "cloud.rain.fill", "Rain")
        case 71...77: ("❄️", "cloud.snow.fill", "Snow")
        case 80...82: ("🌧️", "cloud.heavyrain.fill", "Showers")
        case 85, 86: ("🌨️", "cloud.snow.fill", "Snow showers")
        case 95...99: ("⛈️", "cloud.bolt.rain.fill", "Thunderstorm")
        default: ("🌤️", "cloud.sun.fill", "Mixed")
        }
    }

    /// GET + decode off the main actor. Any failure maps to `WeatherError.network`.
    private nonisolated static func fetch<T: Decodable & Sendable>(_ url: URL) async throws -> T {
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw WeatherError.network
            }
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw WeatherError.network
        }
    }
}

// MARK: - Open-Meteo payloads

private struct GeocodingResponse: Decodable, Sendable {
    struct Place: Decodable, Sendable {
        let name: String
        let latitude: Double
        let longitude: Double
        let country: String?
    }
    let results: [Place]?
}

// Property names mirror the JSON keys (snake_case) on purpose.
private struct ForecastResponse: Decodable, Sendable {
    struct Current: Decodable, Sendable {
        let time: String
        let temperature_2m: Double
        let weather_code: Int
    }
    struct Daily: Decodable, Sendable {
        let temperature_2m_max: [Double?]
        let temperature_2m_min: [Double?]
        let precipitation_probability_max: [Int?]
    }
    struct Hourly: Decodable, Sendable {
        let precipitation_probability: [Int?]
    }
    let current: Current
    let daily: Daily
    let hourly: Hourly
}
