import Foundation
import SwiftData
import CoreLocation
import SwiftUI
import UIKit

enum CameraKind: String, CaseIterable, Codable, Identifiable {
    case fixedRadar
    case mobileRadar
    case sectionRadar
    case redLightCamera
    case policeControl
    case hazard
    case speedBump
    case fuel

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .fixedRadar: return "Radar Fijo"
        case .mobileRadar: return "Radar Móvil"
        case .sectionRadar: return "Radar de Tramo"
        case .redLightCamera: return "Fotomulta Semáforo"
        case .policeControl: return "Control Policial"
        case .hazard: return "Peligro / Ripio"
        case .speedBump: return "Lomo de Burro"
        case .fuel: return "Combustible"
        }
    }

    var shortLabel: String {
        switch self {
        case .fixedRadar: return "RADAR"
        case .mobileRadar: return "MÓVIL"
        case .sectionRadar: return "TRAMO"
        case .redLightCamera: return "SEMÁF."
        case .policeControl: return "CONTROL"
        case .hazard: return "PELIGRO"
        case .speedBump: return "LOMO"
        case .fuel: return "NAFTA"
        }
    }

    var spokenLabel: String {
        switch self {
        case .fixedRadar: return "radar fijo"
        case .mobileRadar: return "radar móvil"
        case .sectionRadar: return "radar de velocidad promedio"
        case .redLightCamera: return "fotomulta de semáforo"
        case .policeControl: return "control policial"
        case .hazard: return "peligro en el camino"
        case .speedBump: return "lomo de burro"
        case .fuel: return "estación de combustible"
        }
    }

    var systemImage: String {
        switch self {
        case .fixedRadar: return "camera.metering.spot"
        case .mobileRadar: return "wave.3.right.circle.fill"
        case .sectionRadar: return "speedometer"
        case .redLightCamera: return "light.beacon.max.fill"
        case .policeControl: return "shield.lefthalf.filled"
        case .hazard: return "exclamationmark.triangle.fill"
        case .speedBump: return "road.lanes.curved.right"
        case .fuel: return "fuelpump.fill"
        }
    }

    var colorHex: String {
        switch self {
        case .fixedRadar: return "#FF3B30"
        case .mobileRadar: return "#FF9500"
        case .sectionRadar: return "#FF2D55"
        case .redLightCamera: return "#FF2D55"
        case .policeControl: return "#0A84FF"
        case .hazard: return "#F5A623"
        case .speedBump: return "#FFD60A"
        case .fuel: return "#30D158"
        }
    }

    var color: Color {
        Color(hex: colorHex)
    }

    var uiColor: UIColor {
        UIColor(hex: colorHex)
    }

    var isEnforcedSpeedAlert: Bool {
        switch self {
        case .fixedRadar, .mobileRadar, .sectionRadar, .redLightCamera, .policeControl:
            return true
        case .hazard, .speedBump, .fuel:
            return false
        }
    }
}

enum CameraSource: String, CaseIterable, Codable, Identifiable {
    case osm
    case officialUY
    case importedGPX
    case importedCSV
    case userReport
    case samplePack

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .osm: return "OpenStreetMap"
        case .officialUY: return "Oficial UY"
        case .importedGPX: return "GPX Importado"
        case .importedCSV: return "CSV Importado"
        case .userReport: return "Reporte Propio"
        case .samplePack: return "Pack Uruguay"
        }
    }
}

@Model
final class SpeedCamera {
    var id: UUID
    var externalID: String?
    var name: String
    var kindRaw: String
    var sourceRaw: String
    var latitude: Double
    var longitude: Double
    var speedLimitKmh: Int?
    var directionDegrees: Double?
    var notes: String
    var createdAt: Date
    var isEnabled: Bool

    init(
        id: UUID = UUID(),
        externalID: String? = nil,
        name: String,
        kind: CameraKind = .fixedRadar,
        source: CameraSource = .userReport,
        latitude: Double,
        longitude: Double,
        speedLimitKmh: Int? = nil,
        directionDegrees: Double? = nil,
        notes: String = "",
        createdAt: Date = Date(),
        isEnabled: Bool = true
    ) {
        self.id = id
        self.externalID = externalID
        self.name = name
        self.kindRaw = kind.rawValue
        self.sourceRaw = source.rawValue
        self.latitude = latitude
        self.longitude = longitude
        self.speedLimitKmh = speedLimitKmh
        self.directionDegrees = directionDegrees
        self.notes = notes
        self.createdAt = createdAt
        self.isEnabled = isEnabled
    }

    var kind: CameraKind {
        get { CameraKind(rawValue: kindRaw) ?? .fixedRadar }
        set { kindRaw = newValue.rawValue }
    }

    var source: CameraSource {
        get { CameraSource(rawValue: sourceRaw) ?? .userReport }
        set { sourceRaw = newValue.rawValue }
    }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}
