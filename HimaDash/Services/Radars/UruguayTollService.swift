import Foundation
import CoreLocation
import Combine

struct UruguayTollBooth: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let routeName: String
    let kmMarker: Double
    let latitude: Double
    let longitude: Double

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var formattedKm: String {
        if kmMarker.truncatingRemainder(dividingBy: 1) == 0 {
            return "km \(Int(kmMarker))"
        }
        return String(format: "km %.1f", kmMarker)
    }
}

enum UruguayTollCatalog {
    /// The 15 MTOP Uruguay toll plazas (Telepeaje).
    static let allBooths: [UruguayTollBooth] = [
        UruguayTollBooth(id: "mtop-pando", name: "Pando", routeName: "Ruta Interbalnearia", kmMarker: 32.5, latitude: -34.7658, longitude: -55.8705),
        UruguayTollBooth(id: "mtop-solis", name: "Solís", routeName: "Ruta Interbalnearia", kmMarker: 81.0, latitude: -34.7867, longitude: -55.3983),
        UruguayTollBooth(id: "mtop-garzon", name: "Garzón", routeName: "Ruta 9", kmMarker: 177.5, latitude: -34.6820, longitude: -54.5250),
        UruguayTollBooth(id: "mtop-barra-santa-lucia", name: "Barra Santa Lucía", routeName: "Ruta 1", kmMarker: 23.5, latitude: -34.7897, longitude: -56.3944),
        UruguayTollBooth(id: "mtop-cufre", name: "Cufré", routeName: "Ruta 1", kmMarker: 107.5, latitude: -34.4050, longitude: -57.1490),
        UruguayTollBooth(id: "mtop-mendoza", name: "Mendoza", routeName: "Ruta 5", kmMarker: 67.7, latitude: -34.2740, longitude: -56.2350),
        UruguayTollBooth(id: "mtop-centenario", name: "Centenario", routeName: "Ruta 5", kmMarker: 246.4, latitude: -32.8160, longitude: -56.4940),
        UruguayTollBooth(id: "mtop-manuel-diaz", name: "Manuel Díaz", routeName: "Ruta 5", kmMarker: 423.2, latitude: -31.4940, longitude: -55.6630),
        UruguayTollBooth(id: "mtop-paso-del-puerto", name: "Paso del Puerto", routeName: "Ruta 3", kmMarker: 245.2, latitude: -33.1510, longitude: -57.1430),
        UruguayTollBooth(id: "mtop-queguay", name: "Queguay", routeName: "Ruta 3", kmMarker: 392.7, latitude: -32.1640, longitude: -58.0370),
        UruguayTollBooth(id: "mtop-soca", name: "Soca", routeName: "Ruta 8", kmMarker: 50.5, latitude: -34.6835, longitude: -55.7020),
        UruguayTollBooth(id: "mtop-cebollati", name: "Cebollatí", routeName: "Ruta 8", kmMarker: 206.2, latitude: -33.6610, longitude: -54.6960),
        UruguayTollBooth(id: "mtop-capilla-de-cella", name: "Capilla de Cella", routeName: "Ruta 9", kmMarker: 79.5, latitude: -34.6980, longitude: -55.4140),
        UruguayTollBooth(id: "mtop-mercedes", name: "Mercedes", routeName: "Ruta 2", kmMarker: 284.4, latitude: -33.2490, longitude: -58.0320),
        UruguayTollBooth(id: "mtop-santa-lucia", name: "Santa Lucía", routeName: "Ruta 11", kmMarker: 81.0, latitude: -34.4550, longitude: -56.3930)
    ]
}

enum UruguayTollMatcher {
    static func tollsAlongRoute(
        _ coordinates: [CLLocationCoordinate2D],
        corridorMeters: Double = 120.0,
        booths: [UruguayTollBooth] = UruguayTollCatalog.allBooths
    ) -> [UruguayTollBooth] {
        guard coordinates.count >= 2 else { return [] }
        var matched: [(booth: UruguayTollBooth, segIndex: Int, remaining: Double)] = []
        for booth in booths {
            let info = GeoMath.remainingDistanceAlongPolyline(from: booth.coordinate, polyline: coordinates)
            if info.closestDistanceMeters <= corridorMeters {
                matched.append((booth: booth, segIndex: info.closestSegmentIndex, remaining: info.remainingMeters))
            }
        }
        return matched
            .sorted {
                if $0.segIndex != $1.segIndex {
                    return $0.segIndex < $1.segIndex
                }
                return $0.remaining > $1.remaining
            }
            .map(\.booth)
    }

    static func approachingToll(
        from origin: CLLocationCoordinate2D,
        courseDegrees: Double,
        routeCoordinates: [CLLocationCoordinate2D] = [],
        warningMeters: Double = 850.0,
        booths: [UruguayTollBooth] = UruguayTollCatalog.allBooths
    ) -> (booth: UruguayTollBooth, distanceMeters: Double)? {
        guard origin.latitude.isFinite, origin.longitude.isFinite else { return nil }
        var best: (booth: UruguayTollBooth, distanceMeters: Double)?
        for booth in booths {
            let dist = GeoMath.haversineDistance(origin, booth.coordinate)
            guard dist <= warningMeters else { continue }
            let rel = GeoMath.relativeForwardAndLateralMeters(
                from: origin,
                headingDegrees: courseDegrees,
                to: booth.coordinate
            )
            guard rel.forward > 15.0 else { continue }
            let onRoute = routeCoordinates.count >= 2 &&
                GeoMath.distanceToPolylineMeters(point: booth.coordinate, polyline: routeCoordinates) <= 120.0
            let bearing = GeoMath.bearingDegrees(from: origin, to: booth.coordinate)
            let angleDiff = GeoMath.angularDifference(courseDegrees, bearing)
            if onRoute || rel.lateral <= 120.0 || angleDiff <= 45.0 {
                if let currentBest = best {
                    if dist < currentBest.distanceMeters {
                        best = (booth, dist)
                    }
                } else {
                    best = (booth, dist)
                }
            }
        }
        return best
    }
}

@MainActor
final class TollAlertMonitor: ObservableObject {
    private static let enabledKey = "com.himadash.tolls.alertsEnabled"

    @Published var tollAlertsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(tollAlertsEnabled, forKey: Self.enabledKey)
            if !tollAlertsEnabled {
                activeApproachingToll = nil
            }
        }
    }
    @Published var activeApproachingToll: (booth: UruguayTollBooth, distanceMeters: Double)?

    private var spokenTollAt: [String: Date] = [:]

    init() {
        if UserDefaults.standard.object(forKey: Self.enabledKey) != nil {
            self.tollAlertsEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        } else {
            self.tollAlertsEnabled = true
        }
    }

    func update(
        location: CLLocationCoordinate2D,
        courseDegrees: Double,
        speedKmh: Double,
        routeCoordinates: [CLLocationCoordinate2D],
        voiceService: VoiceAlertService?,
        suppressVoice: Bool = false
    ) {
        guard tollAlertsEnabled else {
            activeApproachingToll = nil
            return
        }
        let match = UruguayTollMatcher.approachingToll(
            from: location,
            courseDegrees: courseDegrees,
            routeCoordinates: routeCoordinates
        )
        activeApproachingToll = match

        guard !suppressVoice, let match, speedKmh >= 15.0 else { return }
        let now = Date()
        if let last = spokenTollAt[match.booth.id], now.timeIntervalSince(last) < 180.0 {
            return
        }
        spokenTollAt[match.booth.id] = now
        voiceService?.speak("Peaje \(match.booth.name) en \(GeoMath.formatDistance(match.distanceMeters)).")
    }
}
