import Foundation
import MapKit
import CoreLocation
import SwiftUI

enum ManeuverType: String, Codable, Sendable {
    case straight
    case slightLeft
    case slightRight
    case turnLeft
    case turnRight
    case sharpLeft
    case sharpRight
    case uTurn
    case roundabout
    case merge
    case arrive

    var systemImage: String {
        switch self {
        case .straight: return "arrow.up"
        case .slightLeft: return "arrow.up.left"
        case .slightRight: return "arrow.up.right"
        case .turnLeft: return "arrow.turn.up.left"
        case .turnRight: return "arrow.turn.up.right"
        case .sharpLeft: return "arrow.turn.down.left"
        case .sharpRight: return "arrow.turn.down.right"
        case .uTurn: return "arrow.uturn.down"
        case .roundabout: return "arrow.triangle.2.circlepath"
        case .merge: return "arrow.merge"
        case .arrive: return "flag.checkered"
        }
    }

    /// Glyph code used inside real Royal Enfield Tripper Dash K1G TLV packets (05 02 00 01 XX).
    var k1gCode: UInt8 {
        switch self {
        case .straight: return 0x09
        case .slightLeft: return 0x18
        case .slightRight: return 0x19
        case .turnLeft: return 0x14
        case .turnRight: return 0x15
        case .sharpLeft: return 0x16
        case .sharpRight: return 0x17
        case .uTurn: return 0x3D
        case .roundabout: return 0x31
        case .merge: return 0x03
        case .arrive: return 0x00
        }
    }

    static func parse(from instruction: String) -> ManeuverType {
        let lower = instruction.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        if lower.contains("destino") || lower.contains("llegaste") || lower.contains("arrive") || lower.contains("destination") {
            return .arrive
        }
        if lower.contains("rotonda") || lower.contains("roundabout") || lower.contains("glorieta") {
            return .roundabout
        }
        if lower.contains("giro en u") || lower.contains("vuelta en u") || lower.contains("dobla en u") || lower.contains("gira en u") || lower.contains("cambio de sentido") || lower.contains("u-turn") || lower.contains("retorn") || lower.range(of: #"\ben\s+u\b"#, options: .regularExpression) != nil {
            return .uTurn
        }
        if lower.contains("cerrada a la izquierda") || lower.contains("sharp left") {
            return .sharpLeft
        }
        if lower.contains("cerrada a la derecha") || lower.contains("sharp right") {
            return .sharpRight
        }
        if lower.contains("levemente a la izquierda") || lower.contains("ligeramente a la izquierda") || lower.contains("slight left") || lower.contains("bear left") || lower.contains("mantente a la izquierda") || lower.contains("mantene a la izquierda") || lower.contains("manten a la izquierda") || lower.contains("keep left") {
            return .slightLeft
        }
        if lower.contains("levemente a la derecha") || lower.contains("ligeramente a la derecha") || lower.contains("slight right") || lower.contains("bear right") || lower.contains("mantente a la derecha") || lower.contains("mantene a la derecha") || lower.contains("manten a la derecha") || lower.contains("keep right") {
            return .slightRight
        }
        if lower.contains("izquierda") || lower.contains("left") {
            return .turnLeft
        }
        if lower.contains("derecha") || lower.contains("right") {
            return .turnRight
        }
        if lower.contains("incorpor") || lower.contains("merge") {
            return .merge
        }
        return .straight
    }
}

struct RouteWaypoint: Identifiable, Hashable, Sendable {
    let id: UUID
    var name: String
    var latitude: Double
    var longitude: Double

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    init(id: UUID = UUID(), name: String, coordinate: CLLocationCoordinate2D) {
        self.id = id
        self.name = name
        self.latitude = coordinate.latitude
        self.longitude = coordinate.longitude
    }
}

enum MapDisplayTheme: String, CaseIterable, Codable, Identifiable, Sendable {
    case dark
    case daySun
    case auto

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .dark: return "Oscuro"
        case .daySun: return "Sol Día"
        case .auto: return "Auto"
        }
    }

    var systemImage: String {
        switch self {
        case .dark: return "moon.fill"
        case .daySun: return "sun.max.fill"
        case .auto: return "circle.lefthalf.filled"
        }
    }

    var next: MapDisplayTheme {
        switch self {
        case .dark: return .daySun
        case .daySun: return .auto
        case .auto: return .dark
        }
    }

    func isDaylightActive(at date: Date = Date(), calendar: Calendar = .current) -> Bool {
        switch self {
        case .dark: return false
        case .daySun: return true
        case .auto:
            let hour = calendar.component(.hour, from: date)
            return (7..<20).contains(hour)
        }
    }
}

struct RouteFuelStop: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let latitude: Double
    let longitude: Double
    let distanceAheadMeters: Double
    let detourMeters: Double

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

enum RouteFuelAdvisor {
    static func needsFuelForRoute(
        remainingRangeKm: Double,
        routeDistanceMeters: Double,
        hasFuelBaseline: Bool,
        safetyReserveKm: Double = 20.0
    ) -> Bool {
        guard hasFuelBaseline,
              remainingRangeKm.isFinite,
              routeDistanceMeters.isFinite,
              routeDistanceMeters > 0 else {
            return false
        }
        return (routeDistanceMeters / 1000.0) + safetyReserveKm > remainingRangeKm
    }

    static func selectFuelStopsAlongRoute(
        candidates: [(name: String, coordinate: CLLocationCoordinate2D)],
        routeCoordinates: [CLLocationCoordinate2D],
        riderCoordinate: CLLocationCoordinate2D,
        maxCorridorMeters: Double = 1800.0
    ) -> [RouteFuelStop] {
        guard routeCoordinates.count >= 2, !candidates.isEmpty else { return [] }
        let riderProg = GeoMath.remainingDistanceAlongPolyline(from: riderCoordinate, polyline: routeCoordinates)
        var rawStops: [RouteFuelStop] = []

        for (idx, cand) in candidates.enumerated() {
            guard cand.coordinate.latitude.isFinite, cand.coordinate.longitude.isFinite else { continue }
            let candProg = GeoMath.remainingDistanceAlongPolyline(from: cand.coordinate, polyline: routeCoordinates)
            guard candProg.closestDistanceMeters <= maxCorridorMeters,
                  candProg.remainingMeters < riderProg.remainingMeters - 100.0 else {
                continue
            }
            let ahead = max(0.0, riderProg.remainingMeters - candProg.remainingMeters)
            rawStops.append(
                RouteFuelStop(
                    id: "\(idx)-\(String(format: "%.4f", cand.coordinate.latitude))-\(String(format: "%.4f", cand.coordinate.longitude))",
                    name: cand.name,
                    latitude: cand.coordinate.latitude,
                    longitude: cand.coordinate.longitude,
                    distanceAheadMeters: ahead,
                    detourMeters: candProg.closestDistanceMeters
                )
            )
        }

        let sorted = rawStops.sorted { $0.distanceAheadMeters < $1.distanceAheadMeters }
        var kept: [RouteFuelStop] = []
        for stop in sorted {
            let duplicate = kept.contains { GeoMath.haversineDistance($0.coordinate, stop.coordinate) < 150.0 }
            if !duplicate {
                kept.append(stop)
            }
        }
        return kept
    }
}

struct ScenicUruguayPreset: Identifiable, Sendable {
    let id: String
    let name: String
    let subtitle: String
    let latitude: Double
    let longitude: Double

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    static let all: [ScenicUruguayPreset] = [
        ScenicUruguayPreset(id: "villa-serrana", name: "Sierras de Minas – Villa Serrana", subtitle: "Ruta 8 / Ruta 81 • Sierras", latitude: -34.3247, longitude: -54.9822),
        ScenicUruguayPreset(id: "ruta-12", name: "Ruta 12 – Abra de Perdomo", subtitle: "Curvas de Maldonado", latitude: -34.6775, longitude: -55.0258),
        ScenicUruguayPreset(id: "ruta-60", name: "Ruta 60 – Pan de Azúcar → Minas", subtitle: "Cuestas y paisajes", latitude: -34.5580, longitude: -55.2220),
        ScenicUruguayPreset(id: "cerro-san-antonio", name: "Piriápolis – Cerro San Antonio", subtitle: "Rambla y subida", latitude: -34.8725, longitude: -55.2764),
        ScenicUruguayPreset(id: "pueblo-eden", name: "Pueblo Edén (Ruta 12)", subtitle: "Asfalto escénico", latitude: -34.6119, longitude: -55.0542)
    ]
}

struct RouteOption: Identifiable {
    let id = UUID()
    let label: String
    let subtitle: String
    let route: MKRoute
    let radarsOnRouteCount: Int
    let avoidsTolls: Bool
    let avoidsHighways: Bool
    let coordinates: [CLLocationCoordinate2D]
    let tollsOnRoute: [UruguayTollBooth]
    let legRoutes: [MKRoute]
    let totalDistanceMeters: Double
    let totalTravelTimeSeconds: TimeInterval
    let curviness: GeoMath.CurvinessMetrics

    init(
        label: String,
        subtitle: String,
        route: MKRoute,
        radarsOnRouteCount: Int,
        avoidsTolls: Bool,
        avoidsHighways: Bool,
        coordinates: [CLLocationCoordinate2D]? = nil,
        tollsOnRoute: [UruguayTollBooth] = [],
        legRoutes: [MKRoute] = [],
        totalDistanceMeters: Double? = nil,
        totalTravelTimeSeconds: TimeInterval? = nil
    ) {
        self.label = label
        self.subtitle = subtitle
        self.route = route
        self.radarsOnRouteCount = radarsOnRouteCount
        self.avoidsTolls = avoidsTolls
        self.avoidsHighways = avoidsHighways
        self.tollsOnRoute = tollsOnRoute
        self.legRoutes = legRoutes
        self.totalDistanceMeters = totalDistanceMeters ?? route.distance
        self.totalTravelTimeSeconds = totalTravelTimeSeconds ?? route.expectedTravelTime
        let resolvedCoords: [CLLocationCoordinate2D]
        if let coordinates {
            resolvedCoords = coordinates
        } else {
            let count = route.polyline.pointCount
            var coords = Array(repeating: kCLLocationCoordinate2DInvalid, count: count)
            route.polyline.getCoordinates(&coords, range: NSRange(location: 0, length: count))
            resolvedCoords = coords
        }
        self.coordinates = resolvedCoords
        self.curviness = GeoMath.computeCurviness(along: resolvedCoords)
    }
}

enum AlertSeverity: String, Sendable {
    case early
    case imminent
    case overspeed
}

struct ActiveRadarAlert: Identifiable, Equatable, Sendable {
    var id: UUID { cameraID }
    let cameraID: UUID
    let name: String
    let kind: CameraKind
    let distanceMeters: Double
    let speedLimitKmh: Int?
    let currentSpeedKmh: Double
    let isOverspeeding: Bool
    let severity: AlertSeverity
}

enum DashDisplayMode: String, CaseIterable, Identifiable, Sendable {
    case map3D
    case turnFocus
    case compassOffroad
    case telemetryRadar

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .map3D: return "Mapa"
        case .turnFocus: return "Giros"
        case .compassOffroad: return "Brújula"
        case .telemetryRadar: return "Radar"
        }
    }

    var systemImage: String {
        switch self {
        case .map3D: return "map.fill"
        case .turnFocus: return "arrow.turn.up.right"
        case .compassOffroad: return "safari.fill"
        case .telemetryRadar: return "speedometer"
        }
    }

    var next: DashDisplayMode {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .map3D }
        return all[(idx + 1) % all.count]
    }

    var previous: DashDisplayMode {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .map3D }
        return all[(idx - 1 + all.count) % all.count]
    }
}

enum DashJoystickEvent: String, Sendable {
    case up
    case down
    case left
    case right
    case click
    case longRight
}

enum TripperConnectionState: Equatable, Sendable {
    case disconnected
    case searchingWiFi
    case handshaking
    case connected
    case projecting
    case error(String)

    var displayText: String {
        switch self {
        case .disconnected: return "Desconectado"
        case .searchingWiFi: return "Buscando Wi-Fi RE…"
        case .handshaking: return "Handshake K1G…"
        case .connected: return "Conectado"
        case .projecting: return "Proyectando en TFT"
        case .error(let msg): return "Error: \(msg)"
        }
    }

    var isActive: Bool {
        switch self {
        case .handshaking, .connected, .projecting: return true
        default: return false
        }
    }

    var badgeColor: Color {
        switch self {
        case .projecting: return HimaTheme.safeGreen
        case .connected: return HimaTheme.routeCyan
        case .searchingWiFi, .handshaking: return HimaTheme.amber
        case .error: return HimaTheme.alertRed
        case .disconnected: return HimaTheme.textSecondary
        }
    }
}

struct NavigationDisplayState: Sendable {
    var isNavigating: Bool = false
    var destinationName: String = ""
    var currentInstruction: String = ""
    var maneuver: ManeuverType = .straight
    var distanceToNextTurnMeters: Double = 0
    var remainingDistanceMeters: Double = 0
    var remainingTimeSeconds: TimeInterval = 0
    var currentStreetName: String = ""
    var speedLimitKmh: Int? = nil
    var isOverspeeding: Bool = false
    var speedKmh: Double = 0
    var courseDegrees: Double = 0
    var altitudeMeters: Double = 0
    var latitude: Double = 0
    var longitude: Double = 0
    var isRecording: Bool = false
    var recordedDistanceMeters: Double = 0
    var recordedDurationSeconds: TimeInterval = 0
    var activeRadarAlert: ActiveRadarAlert? = nil
    var nearestRadarDistanceMeters: Double? = nil
    var displayMode: DashDisplayMode = .map3D
    var mapZoomSpanLevel: Int = 1 // 0 close, 1 medium, 2 wide, 3 extra-wide
    var suppressLocalTurnCard: Bool = false
    var mapSnapshotIncludesRider: Bool = false
    var isDaySunMode: Bool = false
    var dashMapStyle: DashMapStyle = .waze3D
}
