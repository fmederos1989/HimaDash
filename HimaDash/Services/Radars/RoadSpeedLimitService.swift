import Foundation
import CoreLocation

struct RoadSpeedSegment: Sendable, Identifiable {
    let id: String
    let name: String
    let speedLimitKmh: Int
    let coords: [CoordinatePoint]
    let minLat: Double
    let maxLat: Double
    let minLon: Double
    let maxLon: Double
    let isFromOSM: Bool

    init(id: String, name: String, speedLimitKmh: Int, coords: [CoordinatePoint], isFromOSM: Bool = true) {
        self.id = id
        self.name = name
        self.speedLimitKmh = speedLimitKmh
        self.coords = coords
        self.isFromOSM = isFromOSM

        var mnLat = coords.first?.lat ?? 0
        var mxLat = mnLat
        var mnLon = coords.first?.lon ?? 0
        var mxLon = mnLon
        for c in coords {
            if c.lat < mnLat { mnLat = c.lat }
            if c.lat > mxLat { mxLat = c.lat }
            if c.lon < mnLon { mnLon = c.lon }
            if c.lon > mxLon { mxLon = c.lon }
        }
        self.minLat = mnLat
        self.maxLat = mxLat
        self.minLon = mnLon
        self.maxLon = mxLon
    }
}

enum RoadSpeedLimitMatcher {
    static func parseMaxSpeed(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if cleaned.isEmpty { return nil }

        switch cleaned {
        case "UY:URBAN": return 45
        case "UY:RURAL": return 90
        case "UY:MOTORWAY": return 110
        case "AR:URBAN": return 40
        case "AR:RURAL": return 110
        case "AR:MOTORWAY": return 130
        default: break
        }

        let pattern = #"(\d{2,3})"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned)),
              let range = Range(match.range(at: 1), in: cleaned),
              var value = Int(cleaned[range]) else {
            return nil
        }

        if cleaned.contains("MPH") {
            value = Int((Double(value) * 1.60934).rounded())
        }
        return (20...140).contains(value) ? value : nil
    }

    static func matchClosest(
        at coord: CLLocationCoordinate2D,
        segments: [RoadSpeedSegment],
        maxDistanceMeters: Double = 42.0
    ) -> RoadSpeedSegment? {
        let pad = 0.0006 // ~65m bbox prefilter
        let queryPt = CoordinatePoint(coord)
        var best: RoadSpeedSegment?
        var bestDist = maxDistanceMeters

        for seg in segments where seg.coords.count >= 2 {
            guard coord.latitude >= seg.minLat - pad, coord.latitude <= seg.maxLat + pad,
                  coord.longitude >= seg.minLon - pad, coord.longitude <= seg.maxLon + pad else {
                continue
            }
            let d = GeoMath.distanceToPolylineMeters(point: queryPt, polyline: seg.coords)
            if d < bestDist {
                bestDist = d
                best = seg
            }
        }
        return best
    }

    static func effectiveLimit(roadLimit: Int?, radarLimit: Int?, isRoadLimitEstimated: Bool = false) -> Int? {
        if isRoadLimitEstimated, let c = radarLimit {
            return c
        }
        switch (roadLimit, radarLimit) {
        case let (r?, c?): return min(r, c)
        case let (r?, nil): return r
        case let (nil, c?): return c
        case (nil, nil): return nil
        }
    }
}

@MainActor
final class RoadSpeedLimitService: ObservableObject {
    @Published var currentRoadLimitKmh: Int?
    @Published var currentRoadName: String?
    @Published var isEstimatedFallback: Bool = false
    @Published var useUruguayUrbanFallback: Bool = true {
        didSet {
            UserDefaults.standard.set(useUruguayUrbanFallback, forKey: Self.fallbackPrefKey)
        }
    }
    @Published var cachedSegmentsCount: Int = 0
    @Published var isFetchingOSM: Bool = false

    private static let fallbackPrefKey = "com.himadash.roadSpeed.uruguayUrbanFallback"
    private static let maxCachedSegments = 2500

    private var segmentsByID: [String: RoadSpeedSegment] = [:]
    private var osmInsertionOrder: [String] = []
    private var tileFetchedAt: [String: Date] = [:]
    private var tileFailedAt: [String: Date] = [:]
    private var inFlightTileKeys: Set<String> = []
    private let tileSizeDegrees: Double = 0.04
    private let tileTTLSeconds: TimeInterval = 20 * 60
    private let tileFailureBackoffSeconds: TimeInterval = 60
    private let endpoints = [
        "https://overpass-api.de/api/interpreter",
        "https://overpass.kumi.systems/api/interpreter"
    ]

    private struct OverpassWayResponse: Decodable {
        let elements: [OverpassWay]
    }
    private struct OverpassWay: Decodable {
        let id: Int64
        let tags: [String: String]?
        let geometry: [GeomPoint]?
    }
    private struct GeomPoint: Decodable {
        let lat: Double
        let lon: Double
    }

    init() {
        if UserDefaults.standard.object(forKey: Self.fallbackPrefKey) != nil {
            self.useUruguayUrbanFallback = UserDefaults.standard.bool(forKey: Self.fallbackPrefKey)
        }
        seedMontevideoDemoSegments()
    }

    func update(location: CLLocation) {
        let coord = location.coordinate
        let allSegments = Array(segmentsByID.values)

        if let match = RoadSpeedLimitMatcher.matchClosest(at: coord, segments: allSegments) {
            currentRoadLimitKmh = match.speedLimitKmh
            currentRoadName = match.name
            isEstimatedFallback = false
        } else if useUruguayUrbanFallback {
            currentRoadLimitKmh = 45
            currentRoadName = nil
            isEstimatedFallback = true
        } else {
            currentRoadLimitKmh = nil
            currentRoadName = nil
            isEstimatedFallback = false
        }

        maybeFetchTile(around: coord)
    }

    func prefetch(around coords: [CLLocationCoordinate2D]) {
        guard let first = coords.first else { return }
        maybeFetchTile(around: first)
        if let mid = coords.dropFirst(coords.count / 2).first {
            maybeFetchTile(around: mid)
        }
    }

    private func tileInfo(for coord: CLLocationCoordinate2D) -> (key: String, center: CLLocationCoordinate2D) {
        let tx = Int(floor(coord.latitude / tileSizeDegrees))
        let ty = Int(floor(coord.longitude / tileSizeDegrees))
        let center = CLLocationCoordinate2D(
            latitude: (Double(tx) + 0.5) * tileSizeDegrees,
            longitude: (Double(ty) + 0.5) * tileSizeDegrees
        )
        return ("\(tx)_\(ty)", center)
    }

    private func maybeFetchTile(around coord: CLLocationCoordinate2D) {
        let info = tileInfo(for: coord)
        let key = info.key
        guard !inFlightTileKeys.contains(key) else { return }
        let now = Date()
        if let last = tileFetchedAt[key], now.timeIntervalSince(last) < tileTTLSeconds {
            return
        }
        if let failed = tileFailedAt[key], now.timeIntervalSince(failed) < tileFailureBackoffSeconds {
            return
        }
        inFlightTileKeys.insert(key)
        isFetchingOSM = !inFlightTileKeys.isEmpty
        Task {
            defer {
                inFlightTileKeys.remove(key)
                isFetchingOSM = !inFlightTileKeys.isEmpty
            }
            let ok = await fetchWaysWithMaxSpeed(around: info.center)
            if ok {
                tileFetchedAt[key] = Date()
                tileFailedAt.removeValue(forKey: key)
            } else {
                tileFailedAt[key] = Date()
            }
        }
    }

    @discardableResult
    func fetchWaysWithMaxSpeed(around center: CLLocationCoordinate2D) async -> Bool {
        let half = tileSizeDegrees * 0.65
        let south = max(-85.0, center.latitude - half)
        let north = min(85.0, center.latitude + half)
        let west = max(-180.0, center.longitude - half)
        let east = min(180.0, center.longitude + half)

        let query = """
        [out:json][timeout:18];
        way["highway"]["maxspeed"](\(south),\(west),\(north),\(east));
        out tags geom;
        """

        let formAllowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "+&=?#"))
        for endpoint in endpoints {
            guard let url = URL(string: endpoint) else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 20
            request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.setValue("HimaDash-iOS/1.0 (Himalayan 450 companion)", forHTTPHeaderField: "User-Agent")
            let encoded = query.addingPercentEncoding(withAllowedCharacters: formAllowed) ?? query
            request.httpBody = "data=\(encoded)".data(using: .utf8)

            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    continue
                }
                let decoded = try JSONDecoder().decode(OverpassWayResponse.self, from: data)
                for way in decoded.elements {
                    guard let tags = way.tags,
                          let limit = RoadSpeedLimitMatcher.parseMaxSpeed(tags["maxspeed"]),
                          let geom = way.geometry, geom.count >= 2 else {
                        continue
                    }
                    let id = "osm-way-\(way.id)"
                    let coords = geom.map { CoordinatePoint(lat: $0.lat, lon: $0.lon) }
                    let name = tags["name"] ?? tags["ref"] ?? "Calle"
                    if segmentsByID[id] == nil {
                        osmInsertionOrder.append(id)
                    }
                    segmentsByID[id] = RoadSpeedSegment(id: id, name: name, speedLimitKmh: limit, coords: coords, isFromOSM: true)
                }
                if segmentsByID.count > Self.maxCachedSegments {
                    let overflow = segmentsByID.count - Self.maxCachedSegments
                    let toEvict = min(overflow, osmInsertionOrder.count)
                    for i in 0..<toEvict {
                        segmentsByID.removeValue(forKey: osmInsertionOrder[i])
                    }
                    osmInsertionOrder.removeFirst(toEvict)
                }
                cachedSegmentsCount = segmentsByID.count
                return true
            } catch {
                continue
            }
        }
        return false
    }

    private func seedMontevideoDemoSegments() {
        let seeds: [RoadSpeedSegment] = [
            RoadSpeedSegment(
                id: "uy-seed-avitalia-75",
                name: "Av. Italia",
                speedLimitKmh: 75,
                coords: [
                    CoordinatePoint(lat: -34.8812, lon: -56.0772),
                    CoordinatePoint(lat: -34.8837, lon: -56.0856),
                    CoordinatePoint(lat: -34.8865, lon: -56.0965),
                    CoordinatePoint(lat: -34.8891, lon: -56.1074)
                ],
                isFromOSM: false
            ),
            RoadSpeedSegment(
                id: "uy-seed-avitalia-60",
                name: "Av. Italia",
                speedLimitKmh: 60,
                coords: [
                    CoordinatePoint(lat: -34.8891, lon: -56.1074),
                    CoordinatePoint(lat: -34.8920, lon: -56.1229),
                    CoordinatePoint(lat: -34.8906, lon: -56.1394),
                    CoordinatePoint(lat: -34.8942, lon: -56.1661)
                ],
                isFromOSM: false
            ),
            RoadSpeedSegment(
                id: "uy-seed-bvartigas",
                name: "Bv. Artigas",
                speedLimitKmh: 45,
                coords: [
                    CoordinatePoint(lat: -34.8942, lon: -56.1661),
                    CoordinatePoint(lat: -34.9016, lon: -56.1652),
                    CoordinatePoint(lat: -34.9108, lon: -56.1668)
                ],
                isFromOSM: false
            ),
            RoadSpeedSegment(
                id: "uy-seed-rambla-rodo",
                name: "Rambla Parque Rodó",
                speedLimitKmh: 60,
                coords: [
                    CoordinatePoint(lat: -34.9108, lon: -56.1668),
                    CoordinatePoint(lat: -34.9163, lon: -56.1687)
                ],
                isFromOSM: false
            ),
            RoadSpeedSegment(
                id: "uy-seed-rambla-sur",
                name: "Rambla Sur",
                speedLimitKmh: 45,
                coords: [
                    CoordinatePoint(lat: -34.9163, lon: -56.1687),
                    CoordinatePoint(lat: -34.9136, lon: -56.1820),
                    CoordinatePoint(lat: -34.9098, lon: -56.1984),
                    CoordinatePoint(lat: -34.9065, lon: -56.1997)
                ],
                isFromOSM: false
            )
        ]
        for seg in seeds {
            segmentsByID[seg.id] = seg
        }
        cachedSegmentsCount = segmentsByID.count
    }
}
