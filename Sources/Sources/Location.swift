import CoreLocation
import Foundation

/// Dove si trova la persona, in parole.
struct Place {
    let description: String
    let city: String?
    let region: String?
    let country: String?
}

/// Tiene aggiornata la posizione mentre l'assistente è attivo.
@MainActor
final class LocationFinder: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private let geocoder = CLGeocoder()
    private var last: CLLocation?
    private var known: (location: CLLocation, place: Place)?
    private var isActive = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.distanceFilter = 30
    }

    private static func info(_ key: String) -> Any? {
        Bundle.main.object(forInfoDictionaryKey: key)
    }

    func start() {
        guard Prefs.usesLocation, Self.info("NSLocationWhenInUseUsageDescription") != nil else { return }
        isActive = true
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
        // Serve per avere la posizione anche con l'iPhone bloccato in tasca.
        if (Self.info("UIBackgroundModes") as? [String])?.contains("location") == true {
            manager.allowsBackgroundLocationUpdates = true
            manager.pausesLocationUpdatesAutomatically = false
        }
        manager.startUpdatingLocation()
    }

    func stop() {
        isActive = false
        manager.stopUpdatingLocation()
    }

    /// La posizione attuale, oppure nil se non è disponibile o è vecchia.
    func place() async -> Place? {
        guard Prefs.usesLocation, let location = last,
              location.timestamp.timeIntervalSinceNow > -900 else { return nil }
        if let known, known.location.distance(from: location) < 50 { return known.place }

        let coordinates = String(
            format: "latitudine %.5f, longitudine %.5f",
            location.coordinate.latitude, location.coordinate.longitude
        )
        var place = Place(description: coordinates, city: nil, region: nil, country: nil)
        if let mark = try? await geocoder.reverseGeocodeLocation(location).first {
            let street = [mark.thoroughfare, mark.subThoroughfare].compactMap { $0 }.joined(separator: " ")
            let parts = [street, mark.locality, mark.administrativeArea, mark.country]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
            place = Place(
                description: parts.isEmpty ? coordinates : parts.joined(separator: ", ") + " (\(coordinates))",
                city: mark.locality,
                region: mark.administrativeArea,
                country: mark.isoCountryCode
            )
        }
        known = (location, place)
        return place
    }

    // iOS richiama queste funzioni da un altro thread: i dati passano poi a quello principale.

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        Task { @MainActor in self.last = location }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Senza posizione l'assistente funziona lo stesso.
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            if self.isActive { self.manager.startUpdatingLocation() }
        }
    }
}
