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
        "https://overpass.kumi.systems/api/interpreter",
        "https://overpass.private.coffee/api/interpreter"
    ]

    private struct OverpassResponse: Decodable {
        let elements: [OverpassElement]
        let remark: String?
    }

    private struct OverpassCenter: Decodable {
        let lat: Double
        let lon: Double
    }

    private struct OverpassElement: Decodable {
        let id: Int64
        let lat: Double?
        let lon: Double?
        let center: OverpassCenter?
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

        return try await executeQuery(query, timeoutSeconds: 28)
    }

    func fetchRoadHazardsAndAttentionPoints(around center: CLLocationCoordinate2D, halfSpanDegrees: Double = 0.25) async throws -> [ImportedCameraDTO] {
        let clampedSpan = min(0.45, max(0.04, halfSpanDegrees))
        let south = max(-85.0, center.latitude - clampedSpan)
        let north = min(85.0, center.latitude + clampedSpan)
        let west = max(-180.0, center.longitude - clampedSpan)
        let east = min(180.0, center.longitude + clampedSpan)

        let query = """
        [out:json][timeout:28];
        (
          node["traffic_calming"~"^(bump|hump|cushion|table|rumble_strip)$"](\(south),\(west),\(north),\(east));
          node["railway"="level_crossing"](\(south),\(west),\(north),\(east));
          node["hazard"](\(south),\(west),\(north),\(east));
          node["barrier"="toll_booth"](\(south),\(west),\(north),\(east));
          way["bridge"="yes"]["narrow"="yes"](\(south),\(west),\(north),\(east));
          node["traffic_sign"~"city_limit|urban|school|animal|curve|narrow_bridge"](\(south),\(west),\(north),\(east));
        );
        out center;
        """

        return try await executeQuery(query, timeoutSeconds: 32)
    }

    func fetchAllUruguayCameras() async throws -> [ImportedCameraDTO] {
        let areaQuery = """
        [out:json][timeout:35];
        area["ISO3166-1"="UY"]["admin_level"="2"]->.uy;
        (
          node["highway"="speed_camera"](area.uy);
          node["enforcement"="maxspeed"](area.uy);
          node["enforcement"="traffic_signals"](area.uy);
        );
        out body;
        """
        if let areaResults = try? await executeQuery(areaQuery, timeoutSeconds: 38), !areaResults.isEmpty {
            return areaResults
        }

        // Fallback bounding box strictly filtered to Uruguay territory
        let bboxQuery = """
        [out:json][timeout:35];
        (
          node["highway"="speed_camera"](-35.05,-58.45,-30.08,-53.18);
          node["enforcement"="maxspeed"](-35.05,-58.45,-30.08,-53.18);
          node["enforcement"="traffic_signals"](-35.05,-58.45,-30.08,-53.18);
        );
        out body;
        """
        let bboxResults = try await executeQuery(bboxQuery, timeoutSeconds: 38)
        return bboxResults.filter { Self.isInsideUruguay(lat: $0.latitude, lon: $0.longitude) }
    }

    static func isInsideUruguay(lat: Double, lon: Double) -> Bool {
        guard lat.isFinite, lon.isFinite else { return false }
        guard (-35.12 ... -30.05).contains(lat),
              (-58.48 ... -53.08).contains(lon) else {
            return false
        }
        // Exclude Argentina coast across Río de la Plata & lower Río Uruguay
        if lat < -34.0 && lon < -57.92 {
            return false
        }
        if lat < -33.0 && lon < -58.42 {
            return false
        }
        return true
    }

    private func executeQuery(_ query: String, timeoutSeconds: TimeInterval = 28) async throws -> [ImportedCameraDTO] {
        var lastError = "sin conexión"
        for endpoint in endpoints {
            guard let url = URL(string: endpoint) else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = timeoutSeconds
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

    static func classifyOverpassElement(tags: [String: String]) -> CameraKind? {
        if tags["enforcement"] == "traffic_signals" {
            return .redLightCamera
        }
        if tags["highway"] == "speed_camera" || tags["enforcement"] == "maxspeed" {
            return .fixedRadar
        }
        if tags["railway"] == "level_crossing" {
            return .railroadCrossing
        }
        if tags["barrier"] == "toll_booth" {
            return .tollBooth
        }
        if let calming = tags["traffic_calming"]?.lowercased() {
            if calming == "table" {
                return .raisedCrosswalk
            }
            if ["bump", "hump", "cushion", "rumble_strip"].contains(calming) {
                return .speedBump
            }
        }
        if tags["bridge"] == "yes" && tags["narrow"] == "yes" {
            return .narrowBridge
        }
        let descriptor = [tags["hazard"], tags["traffic_sign"]]
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")
        if !descriptor.isEmpty {
            if descriptor.contains("curve") || descriptor.contains("bend") || descriptor.contains("hairpin") {
                return .sharpCurve
            }
            if descriptor.contains("animal") || descriptor.contains("livestock") || descriptor.contains("cattle") || descriptor.contains("deer") || descriptor.contains("wildlife") {
                return .animalCrossing
            }
            if descriptor.contains("narrow_bridge") || descriptor.contains("bridge") {
                return .narrowBridge
            }
            if descriptor.contains("intersection") || descriptor.contains("junction") || descriptor.contains("crossroad") {
                return .dangerousIntersection
            }
            if descriptor.contains("school") || descriptor.contains("children") {
                return .schoolZone
            }
            if descriptor.contains("city_limit") || descriptor.contains("urban") {
                return .urbanZone
            }
            if tags["hazard"] != nil {
                return .hazard
            }
        }
        return nil
    }

    private static func mapElements(_ elements: [OverpassElement]) -> [ImportedCameraDTO] {
        elements.compactMap { el in
            guard let lat = el.lat ?? el.center?.lat,
                  let lon = el.lon ?? el.center?.lon else { return nil }
            let tags = el.tags ?? [:]
            guard let kind = classifyOverpassElement(tags: tags) else { return nil }

            let speedLimit = parseMaxSpeed(tags["maxspeed"])
            let direction = parseDirection(tags["direction"])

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
