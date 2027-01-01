import Foundation
import SwiftData
import CoreLocation
import SwiftUI
import UIKit

enum AlertCategory: String, CaseIterable, Codable, Identifiable, Sendable {
    case radar
    case roadHazard
    case attentionPoint

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .radar: return "Radares"
        case .roadHazard: return "Peligros"
        case .attentionPoint: return "Atención"
        }
    }

    var systemImage: String {
        switch self {
        case .radar: return "camera.metering.spot"
        case .roadHazard: return "exclamationmark.triangle.fill"
        case .attentionPoint: return "info.circle.fill"
        }
    }

    var colorHex: String {
        switch self {
        case .radar: return "#FF3B30"
        case .roadHazard: return "#FF9F0A"
        case .attentionPoint: return "#38BDF8"
        }
    }

    var color: Color {
        Color(hex: colorHex)
    }

    var uiColor: UIColor {
        UIColor(hex: colorHex)
    }
}

enum CameraKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case fixedRadar
    case mobileRadar
    case sectionRadar
    case redLightCamera
    case policeControl
    case speedBump
    case sharpCurve
    case dangerousIntersection
    case railroadCrossing
    case raisedCrosswalk
    case narrowBridge
    case hazard
    case urbanZone
    case animalCrossing
    case tollBooth
    case schoolZone
    case fuel

    var id: String { rawValue }

    var category: AlertCategory {
        switch self {
        case .fixedRadar, .mobileRadar, .sectionRadar, .redLightCamera, .policeControl:
            return .radar
        case .speedBump, .sharpCurve, .dangerousIntersection, .railroadCrossing, .raisedCrosswalk, .narrowBridge, .hazard:
            return .roadHazard
        case .urbanZone, .animalCrossing, .tollBooth, .schoolZone, .fuel:
            return .attentionPoint
        }
    }

    static func kinds(in category: AlertCategory) -> [CameraKind] {
        allCases.filter { $0.category == category }
    }

    var displayName: String {
        switch self {
        case .fixedRadar: return "Radar Fijo"
        case .mobileRadar: return "Radar Móvil"
        case .sectionRadar: return "Radar de Tramo"
        case .redLightCamera: return "Fotomulta Semáforo"
        case .policeControl: return "Control Policial"
        case .speedBump: return "Reductor de Velocidad"
        case .sharpCurve: return "Curva Peligrosa"
        case .dangerousIntersection: return "Cruce Peligroso"
        case .railroadCrossing: return "Paso a Nivel"
        case .raisedCrosswalk: return "Paso Peatonal Elevado"
        case .narrowBridge: return "Puente Estrecho"
        case .hazard: return "Peligro / Ripio"
        case .urbanZone: return "Zona Urbana"
        case .animalCrossing: return "Cruce de Animales"
        case .tollBooth: return "Peaje"
        case .schoolZone: return "Zona Escolar"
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
        case .speedBump: return "LOMO"
        case .sharpCurve: return "CURVA"
        case .dangerousIntersection: return "CRUCE"
        case .railroadCrossing: return "TREN"
        case .raisedCrosswalk: return "CEBRA"
        case .narrowBridge: return "PUENTE"
        case .hazard: return "PELIGRO"
        case .urbanZone: return "URBANA"
        case .animalCrossing: return "ANIMALES"
        case .tollBooth: return "PEAJE"
        case .schoolZone: return "ESCUELA"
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
        case .speedBump: return "reductor de velocidad"
        case .sharpCurve: return "curva peligrosa"
        case .dangerousIntersection: return "cruce peligroso"
        case .railroadCrossing: return "paso a nivel"
        case .raisedCrosswalk: return "paso peatonal elevado"
        case .narrowBridge: return "puente estrecho"
        case .hazard: return "peligro en la vía"
        case .urbanZone: return "zona urbana"
        case .animalCrossing: return "cruce de animales"
        case .tollBooth: return "peaje"
        case .schoolZone: return "zona escolar"
        case .fuel: return "estación de combustible"
        }
    }

    var mapBadgeGlyph: String {
        switch self {
        case .fixedRadar, .mobileRadar, .sectionRadar, .redLightCamera, .policeControl:
            return "R"
        case .speedBump, .sharpCurve, .dangerousIntersection, .railroadCrossing, .raisedCrosswalk, .narrowBridge, .hazard:
            return "!"
        case .urbanZone:
            return "U"
        case .animalCrossing:
            return "A"
        case .tollBooth:
            return "P"
        case .schoolZone:
            return "E"
        case .fuel:
            return "N"
        }
    }

    var systemImage: String {
        switch self {
        case .fixedRadar: return "camera.metering.spot"
        case .mobileRadar: return "wave.3.right.circle.fill"
        case .sectionRadar: return "speedometer"
        case .redLightCamera: return "light.beacon.max.fill"
        case .policeControl: return "shield.lefthalf.filled"
        case .speedBump: return "road.lanes.curved.right"
        case .sharpCurve: return "arrow.turn.up.right"
        case .dangerousIntersection: return "arrow.triangle.branch"
        case .railroadCrossing: return "tram.fill"
        case .raisedCrosswalk: return "figure.walk"
        case .narrowBridge: return "road.lanes"
        case .hazard: return "exclamationmark.triangle.fill"
        case .urbanZone: return "building.2.fill"
        case .animalCrossing: return "pawprint.fill"
        case .tollBooth: return "creditcard.fill"
        case .schoolZone: return "figure.2.and.child.holdinghands"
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
        case .speedBump: return "#FFD60A"
        case .sharpCurve: return "#FF9F0A"
        case .dangerousIntersection: return "#FF9F0A"
        case .railroadCrossing: return "#FF6B00"
        case .raisedCrosswalk: return "#FFD60A"
        case .narrowBridge: return "#FF9F0A"
        case .hazard: return "#F5A623"
        case .urbanZone: return "#38BDF8"
        case .animalCrossing: return "#A855F7"
        case .tollBooth: return "#00D4FF"
        case .schoolZone: return "#60A5FA"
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
        category == .radar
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
