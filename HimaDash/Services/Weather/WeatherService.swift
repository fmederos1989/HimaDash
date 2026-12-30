import Foundation
import CoreLocation

struct WeatherSnapshot: Sendable, Equatable {
    let temperatureC: Double
    let windSpeedKmh: Double
    let windDirectionDegrees: Double
    let precipitationProbability: Int
    let weatherCode: Int
    let fetchedAt: Date

    var symbolName: String {
        switch weatherCode {
        case 0: return "sun.max.fill"
        case 1, 2: return "cloud.sun.fill"
        case 3: return "cloud.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51...67: return "cloud.rain.fill"
        case 71...77: return "cloud.snow.fill"
        case 80...82: return "cloud.heavyrain.fill"
        case 95...99: return "cloud.bolt.rain.fill"
        default: return "cloud.fill"
        }
    }

    var conditionLabel: String {
        switch weatherCode {
        case 0: return "Despejado"
        case 1, 2: return "Parcial"
        case 3: return "Nublado"
        case 45, 48: return "Niebla"
        case 51...67: return "Lluvia"
        case 71...77: return "Nieve"
        case 80...82: return "Chaparrón"
        case 95...99: return "Tormenta"
        default: return "Variable"
        }
    }
}

@MainActor
final class WeatherService: ObservableObject {
    @Published var currentWeather: WeatherSnapshot?
    @Published var destinationWeather: WeatherSnapshot?

    private var lastCurrentFetchAt: Date = .distantPast
    private var lastCurrentAttemptAt: Date = .distantPast
    private var isFetchingCurrent: Bool = false
    private var destinationRequestID: Int = 0

    private struct OpenMeteoResponse: Decodable {
        struct Current: Decodable {
            let temperature_2m: Double
            let wind_speed_10m: Double
            let wind_direction_10m: Double
            let weather_code: Int
        }
        struct Hourly: Decodable {
            let precipitation_probability: [Int]?
        }
        let current: Current
        let hourly: Hourly?
    }

    func refreshCurrent(at coord: CLLocationCoordinate2D, force: Bool = false) async {
        guard !isFetchingCurrent else { return }
        let now = Date()
        if !force {
            if currentWeather != nil && now.timeIntervalSince(lastCurrentFetchAt) < 15 * 60 {
                return
            }
            if currentWeather == nil && now.timeIntervalSince(lastCurrentAttemptAt) < 60 {
                return
            }
        }
        isFetchingCurrent = true
        lastCurrentAttemptAt = now
        defer { isFetchingCurrent = false }

        if let snap = await fetch(at: coord) {
            currentWeather = snap
            lastCurrentFetchAt = Date()
        }
    }

    func refreshDestination(at coord: CLLocationCoordinate2D) async {
        destinationRequestID += 1
        let reqID = destinationRequestID
        let snap = await fetch(at: coord)
        guard reqID == destinationRequestID else { return }
        destinationWeather = snap
    }

    private func fetch(at coord: CLLocationCoordinate2D) async -> WeatherSnapshot? {
        guard coord.latitude.isFinite, coord.longitude.isFinite else { return nil }
        let urlString = "https://api.open-meteo.com/v1/forecast?latitude=\(coord.latitude)&longitude=\(coord.longitude)&current=temperature_2m,wind_speed_10m,wind_direction_10m,weather_code&hourly=precipitation_probability&forecast_hours=1&timezone=auto"
        guard let url = URL(string: urlString) else { return nil }
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 10
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            let decoded = try JSONDecoder().decode(OpenMeteoResponse.self, from: data)
            let pop = decoded.hourly?.precipitation_probability?.first ?? 0
            return WeatherSnapshot(
                temperatureC: decoded.current.temperature_2m,
                windSpeedKmh: decoded.current.wind_speed_10m,
                windDirectionDegrees: decoded.current.wind_direction_10m,
                precipitationProbability: pop,
                weatherCode: decoded.current.weather_code,
                fetchedAt: Date()
            )
        } catch {
            return nil
        }
    }
}
