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
}
