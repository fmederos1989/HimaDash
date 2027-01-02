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

struct RouteWeatherCheckpoint: Identifiable, Equatable, Sendable {
    let id: Int
    let label: String
    let distanceKm: Double
    let eta: Date
    let roadBearingDegrees: Double
    let temperatureC: Double
    let windSpeedKmh: Double
    let windDirectionDegrees: Double
    let crosswindKmh: Double
    let precipitationProbability: Int
    let weatherCode: Int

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

    var isRainRisk: Bool {
        precipitationProbability >= 40 || (51...99).contains(weatherCode)
    }

    var isStrongCrosswind: Bool {
        crosswindKmh >= 30.0 || windSpeedKmh >= 38.0
    }
}

struct RouteWeatherReport: Equatable, Sendable {
    let checkpoints: [RouteWeatherCheckpoint]

    var hasRainRisk: Bool {
        checkpoints.contains { $0.isRainRisk }
    }

    var hasStrongCrosswind: Bool {
        checkpoints.contains { $0.isStrongCrosswind }
    }

    var maxPrecipitationProbability: Int {
        checkpoints.map(\.precipitationProbability).max() ?? 0
    }

    var maxCrosswindKmh: Double {
        checkpoints.map(\.crosswindKmh).max() ?? 0
    }

    var summaryText: String {
        guard !checkpoints.isEmpty else { return "Sin datos de clima en ruta" }
        let maxPop = maxPrecipitationProbability
        let maxCross = Int(maxCrosswindKmh.rounded())
        if hasRainRisk && hasStrongCrosswind {
            return "Lluvia \(maxPop)% y viento lateral \(maxCross) km/h"
        }
        if hasRainRisk {
            return "Posible lluvia (\(maxPop)%) en ruta"
        }
        if hasStrongCrosswind {
            return "Viento lateral fuerte (\(maxCross) km/h)"
        }
        let maxTemp = Int((checkpoints.map(\.temperatureC).max() ?? 0).rounded())
        return "Clima favorable en ruta • máx. \(maxTemp)°C"
    }
}

@MainActor
final class WeatherService: ObservableObject {
    @Published var currentWeather: WeatherSnapshot?
    @Published var destinationWeather: WeatherSnapshot?
    @Published var routeWeatherReport: RouteWeatherReport?
    @Published var isFetchingRouteWeather: Bool = false

    private var lastCurrentFetchAt: Date = .distantPast
    private var lastCurrentAttemptAt: Date = .distantPast
    private var isFetchingCurrent: Bool = false
    private var destinationRequestID: Int = 0
    private var routeWeatherRequestID: Int = 0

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

    private struct OpenMeteoHourlyResponse: Decodable {
        struct Hourly: Decodable {
            let time: [String]
            let temperature_2m: [Double]
            let precipitation_probability: [Int]?
            let weather_code: [Int]
            let wind_speed_10m: [Double]
            let wind_direction_10m: [Double]
        }
        let hourly: Hourly
    }

    nonisolated static func computeCrosswindKmh(
        windSpeedKmh: Double,
        windDirectionDegrees: Double,
        roadBearingDegrees: Double
    ) -> Double {
        guard windSpeedKmh.isFinite, windSpeedKmh > 0 else { return 0 }
        let angleDiffDeg = GeoMath.angularDifference(windDirectionDegrees, roadBearingDegrees)
        return abs(sin(GeoMath.degreesToRadians(angleDiffDeg))) * windSpeedKmh
    }

    nonisolated static func sampleRouteCheckpoints(
        coords: [CLLocationCoordinate2D],
        totalDurationSeconds: TimeInterval,
        departureDate: Date
    ) -> [(id: Int, label: String, coord: CLLocationCoordinate2D, distanceKm: Double, eta: Date, bearing: Double)] {
        guard let first = coords.first, let last = coords.last else { return [] }
        if coords.count == 1 {
            return [(0, "Destino", first, 0, departureDate.addingTimeInterval(max(0, totalDurationSeconds)), 0)]
        }

        var cumMeters: [Double] = [0]
        cumMeters.reserveCapacity(coords.count)
        for i in 1..<coords.count {
            cumMeters.append(cumMeters[i - 1] + GeoMath.haversineDistance(coords[i - 1], coords[i]))
        }
        let totalMeters = cumMeters.last ?? 0
        guard totalMeters > 0 else {
            return [(0, "Destino", last, 0, departureDate.addingTimeInterval(max(0, totalDurationSeconds)), 0)]
        }

        let fractions: [(Double, String)]
        if totalMeters < 3000 {
            fractions = [(1.0, "Destino")]
        } else if totalMeters < 70_000 {
            fractions = [(0.25, "Tramo 1"), (0.65, "Tramo 2"), (1.0, "Destino")]
        } else {
            fractions = [(0.20, "Tramo 1"), (0.50, "Mitad"), (0.78, "Tramo 3"), (1.0, "Destino")]
        }

        return fractions.enumerated().map { idx, entry in
            let targetMeters = totalMeters * entry.0
            let ptIdx = cumMeters.firstIndex(where: { $0 >= targetMeters }) ?? (coords.count - 1)
            let prevIdx = max(0, ptIdx - 1)
            let nextIdx = min(coords.count - 1, ptIdx + 1)
            let bearing = prevIdx == nextIdx ? 0 : GeoMath.bearingDegrees(from: coords[prevIdx], to: coords[nextIdx])
            let eta = departureDate.addingTimeInterval(max(0, totalDurationSeconds) * entry.0)
            return (idx, entry.1, coords[ptIdx], cumMeters[ptIdx] / 1000.0, eta, bearing)
        }
    }

    nonisolated static func selectHourlyIndex(isoTimes: [String], targetDate: Date) -> Int {
        guard !isoTimes.isEmpty else { return 0 }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"

        var bestIdx = 0
        var bestDiff = Double.infinity
        for (idx, raw) in isoTimes.enumerated() {
            if let dt = formatter.date(from: raw) {
                let diff = abs(dt.timeIntervalSince(targetDate))
                if diff < bestDiff {
                    bestDiff = diff
                    bestIdx = idx
                }
            }
        }
        return bestIdx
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

    func clearRouteWeather() {
        routeWeatherRequestID += 1
        routeWeatherReport = nil
        isFetchingRouteWeather = false
    }

    func refreshRouteWeather(
        coords: [CLLocationCoordinate2D],
        totalDurationSeconds: TimeInterval,
        departureDate: Date = Date()
    ) async {
        routeWeatherRequestID += 1
        let reqID = routeWeatherRequestID
        let samples = Self.sampleRouteCheckpoints(
            coords: coords,
            totalDurationSeconds: totalDurationSeconds,
            departureDate: departureDate
        )
        guard !samples.isEmpty else {
            routeWeatherReport = nil
            isFetchingRouteWeather = false
            return
        }
        isFetchingRouteWeather = true
        defer {
            if reqID == routeWeatherRequestID {
                isFetchingRouteWeather = false
            }
        }

        let fetched = await withTaskGroup(of: RouteWeatherCheckpoint?.self) { group in
            for sample in samples {
                group.addTask {
                    await Self.fetchHourlyCheckpoint(
                        id: sample.id,
                        label: sample.label,
                        coord: sample.coord,
                        distanceKm: sample.distanceKm,
                        eta: sample.eta,
                        roadBearingDegrees: sample.bearing
                    )
                }
            }
            var list: [RouteWeatherCheckpoint] = []
            for await item in group {
                if let item {
                    list.append(item)
                }
            }
            return list.sorted { $0.id < $1.id }
        }

        guard reqID == routeWeatherRequestID else { return }
        routeWeatherReport = fetched.isEmpty ? nil : RouteWeatherReport(checkpoints: fetched)
    }

    private nonisolated static func fetchHourlyCheckpoint(
        id: Int,
        label: String,
        coord: CLLocationCoordinate2D,
        distanceKm: Double,
        eta: Date,
        roadBearingDegrees: Double
    ) async -> RouteWeatherCheckpoint? {
        guard coord.latitude.isFinite, coord.longitude.isFinite else { return nil }
        let urlString = "https://api.open-meteo.com/v1/forecast?latitude=\(coord.latitude)&longitude=\(coord.longitude)&hourly=temperature_2m,precipitation_probability,weather_code,wind_speed_10m,wind_direction_10m&forecast_days=2&timezone=auto"
        guard let url = URL(string: urlString) else { return nil }
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 10
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            let decoded = try JSONDecoder().decode(OpenMeteoHourlyResponse.self, from: data)
            let h = decoded.hourly
            let idx = selectHourlyIndex(isoTimes: h.time, targetDate: eta)
            guard idx < h.temperature_2m.count,
                  idx < h.weather_code.count,
                  idx < h.wind_speed_10m.count,
                  idx < h.wind_direction_10m.count else {
                return nil
            }
            let pop = (h.precipitation_probability.flatMap { idx < $0.count ? $0[idx] : nil }) ?? 0
            let windSpeed = h.wind_speed_10m[idx]
            let windDir = h.wind_direction_10m[idx]
            let cross = computeCrosswindKmh(
                windSpeedKmh: windSpeed,
                windDirectionDegrees: windDir,
                roadBearingDegrees: roadBearingDegrees
            )
            return RouteWeatherCheckpoint(
                id: id,
                label: label,
                distanceKm: distanceKm,
                eta: eta,
                roadBearingDegrees: roadBearingDegrees,
                temperatureC: h.temperature_2m[idx],
                windSpeedKmh: windSpeed,
                windDirectionDegrees: windDir,
                crosswindKmh: cross,
                precipitationProbability: pop,
                weatherCode: h.weather_code[idx]
            )
        } catch {
            return nil
        }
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
