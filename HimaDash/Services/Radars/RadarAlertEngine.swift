import Foundation
import CoreLocation

struct CameraCandidate: Sendable {
    let id: UUID
    let name: String
    let kind: CameraKind
    let latitude: Double
    let longitude: Double
    let speedLimitKmh: Int?
    let directionDegrees: Double?
    let isEnabled: Bool
}

struct RadarEvaluationConfig: Sendable {
    var baseWarningMeters: Double = 550.0
    var imminentMeters: Double = 220.0
    var overspeedToleranceKmh: Double = 5.0
    var maxForwardConeDegrees: Double = 52.0
    var maxCameraDirectionDiffDegrees: Double = 70.0
}

enum RadarProximityEvaluator {
    static func adaptiveWarningRadius(speedKmh: Double, baseWarningMeters: Double) -> Double {
        let speedMps = max(0, speedKmh) / 3.6
        return max(baseWarningMeters, speedMps * 24.0)
    }

    static func evaluate(
        riderLocation: CLLocationCoordinate2D,
        riderCourseDegrees: Double,
        riderSpeedKmh: Double,
        cameras: [CameraCandidate],
        config: RadarEvaluationConfig = RadarEvaluationConfig()
    ) -> (alert: ActiveRadarAlert?, nearestDistanceMeters: Double?) {
        let warningRadius = adaptiveWarningRadius(speedKmh: riderSpeedKmh, baseWarningMeters: config.baseWarningMeters)

        var bestAlert: ActiveRadarAlert?
        var bestDistance = Double.infinity
        var nearestAny = Double.infinity

        for cam in cameras where cam.isEnabled {
            let dist = GeoMath.haversineDistance(
                lat1: riderLocation.latitude, lon1: riderLocation.longitude,
                lat2: cam.latitude, lon2: cam.longitude
            )
            if dist < nearestAny {
                nearestAny = dist
            }
            guard dist <= warningRadius else { continue }

            // Check forward bearing cone when moving (> 12 km/h)
            if riderSpeedKmh >= 12.0 && dist > 65.0 {
                let bearingToCam = GeoMath.bearingDegrees(
                    fromLat: riderLocation.latitude, fromLon: riderLocation.longitude,
                    toLat: cam.latitude, toLon: cam.longitude
                )
                let coneDiff = GeoMath.angularDifference(riderCourseDegrees, bearingToCam)
                if coneDiff > config.maxForwardConeDegrees {
                    continue
                }
            }

            // Optional camera facing direction filter
            if let camDir = cam.directionDegrees, riderSpeedKmh >= 12.0 {
                let dirDiff = GeoMath.angularDifference(riderCourseDegrees, camDir)
                if dirDiff > config.maxCameraDirectionDiffDegrees {
                    continue
                }
            }

            if dist < bestDistance {
                bestDistance = dist
                let isOverspeed: Bool
                if let limit = cam.speedLimitKmh {
                    isOverspeed = riderSpeedKmh > (Double(limit) + config.overspeedToleranceKmh)
                } else {
                    isOverspeed = false
                }

                let severity: AlertSeverity
                if isOverspeed {
                    severity = .overspeed
                } else if dist <= config.imminentMeters {
                    severity = .imminent
                } else {
                    severity = .early
                }

                bestAlert = ActiveRadarAlert(
                    cameraID: cam.id,
                    name: cam.name,
                    kind: cam.kind,
                    distanceMeters: dist,
                    speedLimitKmh: cam.speedLimitKmh,
                    currentSpeedKmh: riderSpeedKmh,
                    isOverspeeding: isOverspeed,
                    severity: severity
                )
            }
        }

        let nearest = nearestAny.isFinite ? nearestAny : nil
        return (bestAlert, nearest)
    }

    static func countRadarsAlongPolyline(
        coords: [CLLocationCoordinate2D],
        cameras: [CameraCandidate],
        corridorMeters: Double = 55.0
    ) -> Int {
        guard coords.count >= 2, !cameras.isEmpty else { return 0 }

        var minLat = coords[0].latitude
        var maxLat = minLat
        var minLon = coords[0].longitude
        var maxLon = minLon
        for c in coords {
            if c.latitude < minLat { minLat = c.latitude }
            if c.latitude > maxLat { maxLat = c.latitude }
            if c.longitude < minLon { minLon = c.longitude }
            if c.longitude > maxLon { maxLon = c.longitude }
        }
        let pad = 0.01 // ~1.1 km
        var count = 0
        for cam in cameras where cam.isEnabled && cam.kind.isEnforcedSpeedAlert {
            guard cam.latitude >= minLat - pad, cam.latitude <= maxLat + pad,
                  cam.longitude >= minLon - pad, cam.longitude <= maxLon + pad else {
                continue
            }
            let pt = CLLocationCoordinate2D(latitude: cam.latitude, longitude: cam.longitude)
            if GeoMath.distanceToPolylineMeters(point: pt, polyline: coords) <= corridorMeters {
                count += 1
            }
        }
        return count
    }
}

@MainActor
final class RadarAlertEngine: ObservableObject {
    @Published var activeAlert: ActiveRadarAlert?
    @Published var nearestRadarDistanceMeters: Double?
    @Published var activeSectionAvgSpeedKmh: Double?
    @Published var activeSectionLimitKmh: Int?
    @Published var activeSectionName: String?
    @Published var config = RadarEvaluationConfig()

    private var announcedStages: [UUID: Set<AlertSeverity>] = [:]
    private var voiceService: VoiceAlertService?
    private var sectionEntryTime: Date?
    private var sectionDistanceMeters: Double = 0
    private var sectionLastLocation: CLLocation?
    private var activeSectionID: UUID?

    func attach(voiceService: VoiceAlertService) {
        self.voiceService = voiceService
    }

    func update(
        location: CLLocation,
        speedKmh: Double,
        courseDegrees: Double,
        cameras: [SpeedCamera]
    ) {
        let candidates = cameras.map {
            CameraCandidate(
                id: $0.id,
                name: $0.name,
                kind: $0.kind,
                latitude: $0.latitude,
                longitude: $0.longitude,
                speedLimitKmh: $0.speedLimitKmh,
                directionDegrees: $0.directionDegrees,
                isEnabled: $0.isEnabled
            )
        }

        let result = RadarProximityEvaluator.evaluate(
            riderLocation: location.coordinate,
            riderCourseDegrees: courseDegrees,
            riderSpeedKmh: speedKmh,
            cameras: candidates,
            config: config
        )

        nearestRadarDistanceMeters = result.nearestDistanceMeters
        activeAlert = result.alert

        // Track live average speed when entering a section-radar zone (e.g. MTOP Interbalnearia)
        if let alert = result.alert, alert.kind == .sectionRadar, alert.distanceMeters < 180, activeSectionID == nil {
            activeSectionID = alert.cameraID
            activeSectionLimitKmh = alert.speedLimitKmh
            activeSectionName = alert.name
            sectionEntryTime = location.timestamp
            sectionDistanceMeters = 0
            sectionLastLocation = location
        }
        if let entry = sectionEntryTime, let prev = sectionLastLocation {
            let delta = location.distance(from: prev)
            if delta > 0.5 && delta < 300 {
                sectionDistanceMeters += delta
            }
            sectionLastLocation = location
            let elapsed = location.timestamp.timeIntervalSince(entry)
            if elapsed >= 2.0 {
                activeSectionAvgSpeedKmh = (sectionDistanceMeters / elapsed) * 3.6
            }
            if sectionDistanceMeters >= 2000 || elapsed >= 180 {
                activeSectionID = nil
                activeSectionAvgSpeedKmh = nil
                activeSectionLimitKmh = nil
                activeSectionName = nil
                sectionEntryTime = nil
                sectionLastLocation = nil
            }
        }

        guard let alert = result.alert else {
            // Prune stale stage tracking when no alert is active
            if announcedStages.count > 20 {
                announcedStages.removeAll()
            }
            return
        }

        var stages = announcedStages[alert.cameraID] ?? []
        if !stages.contains(alert.severity) {
            stages.insert(alert.severity)
            announcedStages[alert.cameraID] = stages
            voiceService?.announceRadarAlert(alert)
        }
    }

    func countRadars(along coords: [CLLocationCoordinate2D], cameras: [SpeedCamera]) -> Int {
        let candidates = cameras.map {
            CameraCandidate(
                id: $0.id,
                name: $0.name,
                kind: $0.kind,
                latitude: $0.latitude,
                longitude: $0.longitude,
                speedLimitKmh: $0.speedLimitKmh,
                directionDegrees: $0.directionDegrees,
                isEnabled: $0.isEnabled
            )
        }
        return RadarProximityEvaluator.countRadarsAlongPolyline(coords: coords, cameras: candidates)
    }

    func resetCooldowns() {
        announcedStages.removeAll()
        activeAlert = nil
    }
}
