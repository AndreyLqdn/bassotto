import CoreLocation
import Foundation
import Observation

/// This Mac's approximate location (about 3 km accuracy), for the "km apart" line.
///
/// Uses significant-change monitoring plus a fresh fix every 30 minutes, and
/// reverse-geocodes the city name. Requires `NSLocationUsageDescription` (and, for
/// newer systems, `NSLocationWhenInUseUsageDescription`) in Info.plist.
@MainActor @Observable
final class LocationProvider: NSObject, CLLocationManagerDelegate {
    /// The latest fix, or nil before the first one.
    private(set) var coordinate: CLLocationCoordinate2D?
    /// The city (locality) for ``coordinate``.
    private(set) var city: String?
    /// Whether the user has allowed location access.
    private(set) var authorized = false
    /// Whether the user has explicitly said no (so the UI can point to System Settings).
    private(set) var denied = false

    /// Called on the main actor with every new fix.
    @ObservationIgnored var onUpdate: (CLLocationCoordinate2D) -> Void = { _ in }

    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private let geocoder = CLGeocoder()
    @ObservationIgnored private var refreshTimer: Timer?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var lastGeocoded: CLLocation?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.distanceFilter = 1000
        updateAuthorization(manager.authorizationStatus)
    }

    /// Asks for permission if needed, then starts updating.
    func requestAndStart() {
        running = true
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorized:
            beginUpdates()
        default:
            break
        }
    }

    /// Stops all location activity.
    func stop() {
        running = false
        manager.stopMonitoringSignificantLocationChanges()
        manager.stopUpdatingLocation()
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    private func beginUpdates() {
        guard running else { return }
        if CLLocationManager.significantLocationChangeMonitoringAvailable() {
            manager.startMonitoringSignificantLocationChanges()
        }
        manager.requestLocation()
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.manager.requestLocation() }
        }
    }

    private func updateAuthorization(_ status: CLAuthorizationStatus) {
        authorized = status == .authorizedAlways || status == .authorized
        denied = status == .denied || status == .restricted
    }

    private func received(_ location: CLLocation) {
        coordinate = location.coordinate
        onUpdate(location.coordinate)
        if let last = lastGeocoded, last.distance(from: location) < 2000, city != nil { return }
        lastGeocoded = location
        geocoder.reverseGeocodeLocation(location) { [weak self] placemarks, _ in
            let name = placemarks?.first?.locality
            Task { @MainActor in
                if let name { self?.city = name }
            }
        }
    }

    // MARK: CLLocationManagerDelegate

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.updateAuthorization(status)
            if self.authorized { self.beginUpdates() }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        Task { @MainActor in self.received(location) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
