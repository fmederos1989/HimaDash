import Foundation
import CoreLocation

struct ImportedCameraDTO: Sendable {
    let externalID: String?
    let name: String
    let kind: CameraKind
    let source: CameraSource
    let latitude: Double
    let longitude: Double
    let speedLimitKmh: Int?
    let directionDegrees: Double?
    let notes: String
}

enum OverpassError: LocalizedError {
    case allEndpointsFailed(String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .allEndpointsFailed(let detail):
            return "No se pudo consultar OpenStreetMap: \(detail)"
        case .invalidResponse:
            return "Respuesta inválida del servidor Overpass."
        }
    }
}

actor OverpassRadarService {
    private let endpoints = [
        "https://overpass-api.de/api/interpreter",
        "https://overpass.kumi.systems/api/interpreter"
    ]

    private struct OverpassResponse: Decodable {
        let elements: [OverpassElement]
        let remark: String?
    }

    private struct OverpassElement: Decodable {
        let id: Int64
        let lat: Double?
        let lon: Double?
        let tags: [String: String]?
    }

    func fetchSpeedCameras(around center: CLLocationCoordinate2D, halfSpanDegrees: Double = 0.55) async throws -> [ImportedCameraDTO] {
        let clampedSpan = min(0.75, max(0.05, halfSpanDegrees))
        let south = max(-85.0, center.latitude - clampedSpan)
        let north = min(85.0, center.latitude + clampedSpan)
        let west = max(-180.0, center.longitude - clampedSpan)
        let east = min(180.0, center.longitude + clampedSpan)

        let query = """
        [out:json][timeout:25];
        (
          node["highway"="speed_camera"](\(south),\(west),\(north),\(east));
          node["enforcement"="maxspeed"](\(south),\(west),\(north),\(east));
          node["enforcement"="traffic_signals"](\(south),\(west),\(north),\(east));
        );
        out body;
        """

        var lastError = "sin conexión"
        for endpoint in endpoints {
            guard let url = URL(string: endpoint) else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 28
            request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.setValue("HimaDash-iOS/1.0 (Himalayan 450 companion)", forHTTPHeaderField: "User-Agent")
            let formAllowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "+&=?#"))
            let encodedQuery = query.addingPercentEncoding(withAllowedCharacters: formAllowed) ?? query
            request.httpBody = "data=\(encodedQuery)".data(using: .utf8)

            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    lastError = "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)"
                    continue
                }
                let decoded = try JSONDecoder().decode(OverpassResponse.self, from: data)
                if decoded.elements.isEmpty, let remark = decoded.remark, !remark.isEmpty {
                    lastError = remark
                    continue
                }
                return Self.mapElements(decoded.elements)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error.localizedDescription
            }
        }

        throw OverpassError.allEndpointsFailed(lastError)
    }

    private static func mapElements(_ elements: [OverpassElement]) -> [ImportedCameraDTO] {
        elements.compactMap { el in
            guard let lat = el.lat, let lon = el.lon else { return nil }
            let tags = el.tags ?? [:]

            let speedLimit = parseMaxSpeed(tags["maxspeed"])
            let direction = parseDirection(tags["direction"])
            let isRedLight = tags["enforcement"] == "traffic_signals"
            let kind: CameraKind = isRedLight ? .redLightCamera : .fixedRadar

            let rawName = tags["name"] ?? tags["description"] ?? tags["ref"]
            let displayName: String
            if let rawName, !rawName.isEmpty {
                displayName = rawName
            } else if let limit = speedLimit {
                displayName = "\(kind.displayName) \(limit) km/h (OSM)"
            } else {
                displayName = "\(kind.displayName) (OSM)"
            }

            let notesParts = [tags["note"], tags["road"], tags["operator"]].compactMap { $0 }.filter { !$0.isEmpty }
            return ImportedCameraDTO(
                externalID: "osm-\(el.id)",
                name: displayName,
                kind: kind,
                source: .osm,
                latitude: lat,
                longitude: lon,
                speedLimitKmh: speedLimit,
                directionDegrees: direction,
                notes: notesParts.joined(separator: " • ")
            )
        }
    }

    static func parseMaxSpeed(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        let pattern = #"(\d{2,3})"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
              let range = Range(match.range(at: 1), in: raw),
              let value = Int(raw[range]),
              (20...160).contains(value) else {
            return nil
        }
        return value
    }

    static func parseDirection(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if let deg = Double(trimmed), (0...360).contains(deg) {
            return deg.truncatingRemainder(dividingBy: 360.0)
        }
        switch trimmed {
        case "N": return 0
        case "NE": return 45
        case "E": return 90
        case "SE": return 135
        case "S": return 180
        case "SW", "SO": return 225
        case "W", "O": return 270
        case "NW", "NO": return 315
        default: return nil
        }
    }
}
