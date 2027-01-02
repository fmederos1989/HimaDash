import Foundation
import SwiftData
import CoreLocation
import SwiftUI

enum TerrainTag: String, CaseIterable, Codable, Identifiable {
    case ruta
    case ciudad
    case ripio
    case montana
    case viaje

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .ruta: return "Ruta"
        case .ciudad: return "Ciudad"
        case .ripio: return "Ripio"
        case .montana: return "Montaña"
        case .viaje: return "Viaje"
        }
    }

    var systemImage: String {
        switch self {
        case .ruta: return "road.lanes"
        case .ciudad: return "building.2.fill"
        case .ripio: return "triangle.fill"
        case .montana: return "mountain.2.fill"
        case .viaje: return "map.fill"
        }
    }

    var defaultColorHex: String {
        switch self {
        case .ruta: return "#00D4FF"
        case .ciudad: return "#30D158"
        case .ripio: return "#D4A373"
        case .montana: return "#AF52DE"
        case .viaje: return "#F5A623"
        }
    }

    var color: Color {
        Color(hex: defaultColorHex)
    }
}

@Model
final class RideRoute {
    var id: UUID
    var name: String
    var notes: String
    var terrainTagRaw: String
    var startedAt: Date
    var endedAt: Date
    var distanceMeters: Double
    var movingDurationSeconds: Double
    var maxSpeedKmh: Double
    var avgSpeedKmh: Double
    var elevationGainMeters: Double
    var minLat: Double
    var maxLat: Double
    var minLon: Double
    var maxLon: Double
    var pointCount: Int
    @Attribute(.externalStorage) var trackData: Data
    var previewData: Data
    var colorHex: String
    var maxLeftLeanDegrees: Double = 0
    var maxRightLeanDegrees: Double = 0
    var maxGForce: Double = 1.0

    init(
        id: UUID = UUID(),
        name: String,
        notes: String = "",
        terrainTag: TerrainTag = .ruta,
        startedAt: Date,
        endedAt: Date,
        distanceMeters: Double,
        movingDurationSeconds: Double,
        maxSpeedKmh: Double,
        avgSpeedKmh: Double,
        elevationGainMeters: Double,
        minLat: Double,
        maxLat: Double,
        minLon: Double,
        maxLon: Double,
        pointCount: Int,
        trackData: Data,
        previewData: Data,
        colorHex: String? = nil,
        maxLeftLeanDegrees: Double = 0,
        maxRightLeanDegrees: Double = 0,
        maxGForce: Double = 1.0
    ) {
        self.id = id
        self.name = name
        self.notes = notes
        self.terrainTagRaw = terrainTag.rawValue
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.distanceMeters = distanceMeters
        self.movingDurationSeconds = movingDurationSeconds
        self.maxSpeedKmh = maxSpeedKmh
        self.avgSpeedKmh = avgSpeedKmh
        self.elevationGainMeters = elevationGainMeters
        self.minLat = minLat
        self.maxLat = maxLat
        self.minLon = minLon
        self.maxLon = maxLon
        self.pointCount = pointCount
        self.trackData = trackData
        self.previewData = previewData
        self.colorHex = colorHex ?? terrainTag.defaultColorHex
        self.maxLeftLeanDegrees = maxLeftLeanDegrees
        self.maxRightLeanDegrees = maxRightLeanDegrees
        self.maxGForce = maxGForce
    }

    var terrainTag: TerrainTag {
        get { TerrainTag(rawValue: terrainTagRaw) ?? .ruta }
        set {
            terrainTagRaw = newValue.rawValue
            colorHex = newValue.defaultColorHex
        }
    }

    func decodeTrackPoints() -> [TrackPoint] {
        TrackCodec.decodePoints(from: trackData)
    }

    func decodePreviewCoordinates() -> [CoordinatePoint] {
        let preview = TrackCodec.decodePreview(from: previewData)
        if !preview.isEmpty { return preview }
        return decodeTrackPoints().map { $0.coordinatePoint }
    }

    var centerCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(
            latitude: (minLat + maxLat) * 0.5,
            longitude: (minLon + maxLon) * 0.5
        )
    }

    static func build(
        name: String,
        notes: String = "",
        terrainTag: TerrainTag = .ruta,
        points: [TrackPoint],
        distanceMeters: Double,
        movingDurationSeconds: Double,
        maxSpeedKmh: Double,
        avgSpeedKmh: Double,
        elevationGainMeters: Double,
        maxLeftLeanDegrees: Double = 0,
        maxRightLeanDegrees: Double = 0,
        maxGForce: Double = 1.0
    ) -> RideRoute {
        let startedAt = points.first?.timestamp ?? Date()
        let endedAt = points.last?.timestamp ?? startedAt

        var minLat = points.first?.lat ?? 0
        var maxLat = minLat
        var minLon = points.first?.lon ?? 0
        var maxLon = minLon
        for pt in points {
            if pt.lat < minLat { minLat = pt.lat }
            if pt.lat > maxLat { maxLat = pt.lat }
            if pt.lon < minLon { minLon = pt.lon }
            if pt.lon > maxLon { maxLon = pt.lon }
        }

        let simplified = GeoMath.douglasPeuckerSimplify(
            points.map { $0.coordinatePoint },
            toleranceMeters: 12.0
        )

        return RideRoute(
            name: name,
            notes: notes,
            terrainTag: terrainTag,
            startedAt: startedAt,
            endedAt: endedAt,
            distanceMeters: distanceMeters,
            movingDurationSeconds: movingDurationSeconds,
            maxSpeedKmh: maxSpeedKmh,
            avgSpeedKmh: avgSpeedKmh,
            elevationGainMeters: elevationGainMeters,
            minLat: minLat,
            maxLat: maxLat,
            minLon: minLon,
            maxLon: maxLon,
            pointCount: points.count,
            trackData: TrackCodec.encodePoints(points),
            previewData: TrackCodec.encodePreview(simplified),
            maxLeftLeanDegrees: maxLeftLeanDegrees,
            maxRightLeanDegrees: maxRightLeanDegrees,
            maxGForce: maxGForce
        )
    }

    struct RideTrimPreview: Sendable {
        let keptPoints: [TrackPoint]
        let distanceMeters: Double
        let movingDurationSeconds: Double
        let maxSpeedKmh: Double
        let avgSpeedKmh: Double
        let elevationGainMeters: Double
    }

    static func previewTrim(
        points: [TrackPoint],
        dropStartMeters: Double,
        dropEndMeters: Double
    ) -> RideTrimPreview? {
        guard points.count >= 2 else { return nil }
        var cumDist: [Double] = [0]
        cumDist.reserveCapacity(points.count)
        for i in 1..<points.count {
            cumDist.append(
                cumDist[i - 1] + GeoMath.haversineDistance(
                    lat1: points[i - 1].lat, lon1: points[i - 1].lon,
                    lat2: points[i].lat, lon2: points[i].lon
                )
            )
        }
        guard let totalDist = cumDist.last, totalDist > 0 else { return nil }
        let safeStart = max(0, dropStartMeters)
        let safeEnd = max(0, dropEndMeters)
        let maxDist = totalDist - safeEnd
        guard maxDist > safeStart else { return nil }

        let epsilon = 1e-6
        var kept: [TrackPoint] = []
        for i in 0..<points.count where cumDist[i] >= safeStart - epsilon && cumDist[i] <= maxDist + epsilon {
            kept.append(points[i])
        }
        guard kept.count >= 2 else { return nil }

        var dist = 0.0
        var movingSec = 0.0
        var maxSpd = 0.0
        var elevGain = 0.0
        var lastElevRef = kept[0].altitude

        for i in 0..<kept.count {
            let pt = kept[i]
            if pt.speedKmh > maxSpd { maxSpd = pt.speedKmh }
            if i > 0 {
                let prev = kept[i - 1]
                let step = GeoMath.haversineDistance(lat1: prev.lat, lon1: prev.lon, lat2: pt.lat, lon2: pt.lon)
                dist += step
                let dt = pt.timestamp.timeIntervalSince(prev.timestamp)
                if dt > 0 && dt < 300 && (pt.speedKmh >= 2.0 || prev.speedKmh >= 2.0 || step >= 3.0) {
                    movingSec += dt
                }
                let altDelta = pt.altitude - lastElevRef
                if altDelta >= 1.5 {
                    elevGain += altDelta
                    lastElevRef = pt.altitude
                } else if altDelta <= -1.5 {
                    lastElevRef = pt.altitude
                }
            }
        }
        if movingSec <= 0, let first = kept.first, let last = kept.last {
            movingSec = max(0, last.timestamp.timeIntervalSince(first.timestamp))
        }
        let avgSpd = movingSec > 0 ? (dist / movingSec) * 3.6 : 0
        return RideTrimPreview(
            keptPoints: kept,
            distanceMeters: dist,
            movingDurationSeconds: movingSec,
            maxSpeedKmh: maxSpd,
            avgSpeedKmh: avgSpd,
            elevationGainMeters: elevGain
        )
    }

    @discardableResult
    func applyTrim(dropStartMeters: Double, dropEndMeters: Double) -> Bool {
        let decoded = decodeTrackPoints()
        guard let preview = Self.previewTrim(
            points: decoded,
            dropStartMeters: dropStartMeters,
            dropEndMeters: dropEndMeters
        ) else {
            return false
        }
        let kept = preview.keptPoints
        startedAt = kept.first?.timestamp ?? startedAt
        endedAt = kept.last?.timestamp ?? startedAt
        distanceMeters = preview.distanceMeters
        movingDurationSeconds = preview.movingDurationSeconds
        maxSpeedKmh = preview.maxSpeedKmh
        avgSpeedKmh = preview.avgSpeedKmh
        elevationGainMeters = preview.elevationGainMeters
        pointCount = kept.count

        var minLatVal = kept[0].lat
        var maxLatVal = kept[0].lat
        var minLonVal = kept[0].lon
        var maxLonVal = kept[0].lon
        for pt in kept {
            if pt.lat < minLatVal { minLatVal = pt.lat }
            if pt.lat > maxLatVal { maxLatVal = pt.lat }
            if pt.lon < minLonVal { minLonVal = pt.lon }
            if pt.lon > maxLonVal { maxLonVal = pt.lon }
        }
        minLat = minLatVal
        maxLat = maxLatVal
        minLon = minLonVal
        maxLon = maxLonVal

        let simplified = GeoMath.douglasPeuckerSimplify(
            kept.map { $0.coordinatePoint },
            toleranceMeters: 12.0
        )
        trackData = TrackCodec.encodePoints(kept)
        previewData = TrackCodec.encodePreview(simplified)
        return true
    }
}

enum RideStatisticsPeriod: String, CaseIterable, Identifiable, Sendable {
    case thisMonth
    case thisYear
    case allTime

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .thisMonth: return "Este mes"
        case .thisYear: return "Este año"
        case .allTime: return "Histórico"
        }
    }
}

struct MonthlyRideBucket: Identifiable, Sendable {
    let id: String
    let monthLabel: String
    let sortKey: Int
    let distanceKm: Double
    let rideCount: Int
}

struct TerrainBreakdownItem: Identifiable, Sendable {
    var id: String { tag.rawValue }
    let tag: TerrainTag
    let distanceKm: Double
    let rideCount: Int
    let fraction: Double
}

struct RideStatisticsSummary: Sendable {
    let rideCount: Int
    let totalDistanceKm: Double
    let totalHours: Double
    let totalElevationGainMeters: Double
    let longestRideKm: Double
    let maxSpeedKmh: Double
    let maxLeanDegrees: Double
    let monthlyBuckets: [MonthlyRideBucket]
    let terrainBreakdown: [TerrainBreakdownItem]
}

enum RideStatisticsCalculator {
    static func compute(
        routes: [RideRoute],
        period: RideStatisticsPeriod,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> RideStatisticsSummary {
        let filtered: [RideRoute]
        switch period {
        case .thisMonth:
            filtered = routes.filter { calendar.isDate($0.startedAt, equalTo: referenceDate, toGranularity: .month) }
        case .thisYear:
            filtered = routes.filter { calendar.isDate($0.startedAt, equalTo: referenceDate, toGranularity: .year) }
        case .allTime:
            filtered = routes
        }

        let totalKm = filtered.reduce(0.0) { $0 + max(0, $1.distanceMeters) } / 1000.0
        let totalHours = filtered.reduce(0.0) { $0 + max(0, $1.movingDurationSeconds) } / 3600.0
        let totalElev = filtered.reduce(0.0) { $0 + max(0, $1.elevationGainMeters) }
        let longestKm = (filtered.map { max(0, $0.distanceMeters) }.max() ?? 0) / 1000.0
        let maxSpeed = filtered.map(\.maxSpeedKmh).max() ?? 0
        let maxLean = filtered.map { max($0.maxLeftLeanDegrees, $0.maxRightLeanDegrees) }.max() ?? 0

        let shortMonthFormatter = DateFormatter()
        shortMonthFormatter.locale = Locale(identifier: "es_UY")
        shortMonthFormatter.dateFormat = "MMM"

        var monthTotals: [Int: (label: String, km: Double, count: Int)] = [:]
        for r in filtered {
            let comps = calendar.dateComponents([.year, .month], from: r.startedAt)
            let year = comps.year ?? 2027
            let month = comps.month ?? 1
            let key = year * 100 + month
            let rawLabel = shortMonthFormatter.string(from: r.startedAt).replacingOccurrences(of: ".", with: "").capitalized
            let label = period == .allTime ? "\(rawLabel) '\(String(year % 100))" : rawLabel
            let prev = monthTotals[key] ?? (label, 0.0, 0)
            monthTotals[key] = (prev.label, prev.km + max(0, r.distanceMeters) / 1000.0, prev.count + 1)
        }
        let buckets = monthTotals
            .sorted { $0.key < $1.key }
            .suffix(12)
            .map { key, val in
                MonthlyRideBucket(
                    id: "\(key)",
                    monthLabel: val.label,
                    sortKey: key,
                    distanceKm: val.km,
                    rideCount: val.count
                )
            }

        var terrainTotals: [TerrainTag: (km: Double, count: Int)] = [:]
        for r in filtered {
            let prev = terrainTotals[r.terrainTag] ?? (0.0, 0)
            terrainTotals[r.terrainTag] = (prev.km + max(0, r.distanceMeters) / 1000.0, prev.count + 1)
        }
        let breakdown = TerrainTag.allCases.compactMap { tag -> TerrainBreakdownItem? in
            guard let item = terrainTotals[tag], item.count > 0 else { return nil }
            let frac = totalKm > 0 ? item.km / totalKm : 0
            return TerrainBreakdownItem(tag: tag, distanceKm: item.km, rideCount: item.count, fraction: frac)
        }
        .sorted { $0.distanceKm > $1.distanceKm }

        return RideStatisticsSummary(
            rideCount: filtered.count,
            totalDistanceKm: totalKm,
            totalHours: totalHours,
            totalElevationGainMeters: totalElev,
            longestRideKm: longestKm,
            maxSpeedKmh: maxSpeed,
            maxLeanDegrees: maxLean,
            monthlyBuckets: Array(buckets),
            terrainBreakdown: breakdown
        )
    }
}
