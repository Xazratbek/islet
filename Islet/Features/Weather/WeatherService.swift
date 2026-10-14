import AppKit
import CoreLocation
import Observation

/// Current weather from Open-Meteo (free, no API key). Location comes from a city typed in
/// Settings, or from Core Location.
@MainActor
@Observable
final class WeatherService: NSObject {
    struct Snapshot: Equatable {
        var temperature: Double
        var high: Double
        var low: Double
        var code: Int
        var isDay: Bool
        var place: String
        var updated: Date
    }

    private(set) var snapshot: Snapshot?
    private(set) var problem: String?

    @ObservationIgnored private let locationManager = CLLocationManager()
    @ObservationIgnored private var locationContinuation: CheckedContinuation<CLLocation?, Never>?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var isRefreshing = false

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    func start() {
        guard timer == nil else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    var locationStatus: CLAuthorizationStatus { locationManager.authorizationStatus }

    func requestLocationAccess() {
        locationManager.requestWhenInUseAuthorization()
    }

    func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        Task {
            defer { isRefreshing = false }
            await load()
        }
    }

    private func load() async {
        let settings = AppSettings.shared
        var coordinate: CLLocationCoordinate2D?
        var place = ""

        let city = settings.weatherCity.trimmingCharacters(in: .whitespacesAndNewlines)
        if !city.isEmpty {
            if let result = await Self.geocode(city) {
                coordinate = result.coordinate
                place = result.name
            } else {
                problem = "Couldn't find “\(city)”"
                return
            }
        } else {
            switch locationManager.authorizationStatus {
            case .notDetermined:
                locationManager.requestWhenInUseAuthorization()
                problem = "Allow location or set a city"
                return
            case .denied, .restricted:
                problem = "Set a city in Settings → Widgets"
                return
            default:
                guard let location = await currentLocation() else {
                    problem = "Location unavailable"
                    return
                }
                coordinate = location.coordinate
                place = await Self.placeName(for: location) ?? ""
            }
        }

        guard let coordinate else { return }
        do {
            snapshot = try await Self.forecast(at: coordinate, place: place, fahrenheit: settings.weatherFahrenheit)
            problem = nil
        } catch {
            if snapshot == nil { problem = "Weather unavailable" }
        }
    }

    private func currentLocation() async -> CLLocation? {
        if let location = locationManager.location, Date().timeIntervalSince(location.timestamp) < 3600 {
            return location
        }
        return await withCheckedContinuation { continuation in
            locationContinuation?.resume(returning: nil)
            locationContinuation = continuation
            locationManager.requestLocation()
        }
    }

    // MARK: - Open-Meteo

    private struct ForecastResponse: Decodable {
        struct Current: Decodable {
            let temperature_2m: Double
            let weather_code: Int
            let is_day: Int
        }
        struct Daily: Decodable {
            let temperature_2m_max: [Double]
            let temperature_2m_min: [Double]
        }
        let current: Current
        let daily: Daily
    }

    private struct GeocodingResponse: Decodable {
        struct Result: Decodable {
            let name: String
            let latitude: Double
            let longitude: Double
        }
        let results: [Result]?
    }

    private static func forecast(at coordinate: CLLocationCoordinate2D, place: String, fahrenheit: Bool) async throws -> Snapshot {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            .init(name: "latitude", value: String(format: "%.3f", coordinate.latitude)),
            .init(name: "longitude", value: String(format: "%.3f", coordinate.longitude)),
            .init(name: "current", value: "temperature_2m,weather_code,is_day"),
            .init(name: "daily", value: "temperature_2m_max,temperature_2m_min"),
            .init(name: "forecast_days", value: "1"),
            .init(name: "timezone", value: "auto"),
            .init(name: "temperature_unit", value: fahrenheit ? "fahrenheit" : "celsius"),
        ]
        let (data, _) = try await URLSession.shared.data(from: components.url!)
        let response = try JSONDecoder().decode(ForecastResponse.self, from: data)
        return Snapshot(
            temperature: response.current.temperature_2m,
            high: response.daily.temperature_2m_max.first ?? response.current.temperature_2m,
            low: response.daily.temperature_2m_min.first ?? response.current.temperature_2m,
            code: response.current.weather_code,
            isDay: response.current.is_day == 1,
            place: place,
            updated: Date()
        )
    }

    private static func geocode(_ city: String) async -> (coordinate: CLLocationCoordinate2D, name: String)? {
        var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        components.queryItems = [.init(name: "name", value: city), .init(name: "count", value: "1")]
        guard let (data, _) = try? await URLSession.shared.data(from: components.url!),
              let result = (try? JSONDecoder().decode(GeocodingResponse.self, from: data))?.results?.first else { return nil }
        return (CLLocationCoordinate2D(latitude: result.latitude, longitude: result.longitude), result.name)
    }

    private static func placeName(for location: CLLocation) async -> String? {
        let placemarks = try? await CLGeocoder().reverseGeocodeLocation(location)
        return placemarks?.first?.locality ?? placemarks?.first?.administrativeArea
    }

    // MARK: - Presentation

    /// WMO weather code → SF Symbol (multicolor-friendly).
    static func symbol(for code: Int, isDay: Bool) -> String {
        switch code {
        case 0: isDay ? "sun.max.fill" : "moon.stars.fill"
        case 1, 2: isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case 3: "cloud.fill"
        case 45, 48: "cloud.fog.fill"
        case 51...57: "cloud.drizzle.fill"
        case 61, 63, 66, 80, 81: isDay ? "cloud.sun.rain.fill" : "cloud.rain.fill"
        case 65, 67, 82: "cloud.heavyrain.fill"
        case 71...77, 85, 86: "cloud.snow.fill"
        case 95...99: "cloud.bolt.rain.fill"
        default: "cloud.fill"
        }
    }

    static func description(for code: Int) -> String {
        switch code {
        case 0: "Clear"
        case 1: "Mostly Clear"
        case 2: "Partly Cloudy"
        case 3: "Cloudy"
        case 45, 48: "Fog"
        case 51...57: "Drizzle"
        case 61, 63, 66, 80, 81: "Rain"
        case 65, 67, 82: "Heavy Rain"
        case 71...77, 85, 86: "Snow"
        case 95...99: "Thunderstorm"
        default: "Cloudy"
        }
    }
}

extension WeatherService: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let location = locations.last
        Task { @MainActor in
            self.locationContinuation?.resume(returning: location)
            self.locationContinuation = nil
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            self.locationContinuation?.resume(returning: nil)
            self.locationContinuation = nil
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            if self.snapshot == nil { self.refresh() }
        }
    }
}
