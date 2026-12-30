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
    var maxForwardConeDegrees: Double = 48.0
    var maxCloseLateralMeters: Double = 40.0
    var maxCameraDirectionDiffDegrees: Double = 55.0
    var routeCorridorMeters: Double = 45.0
    var passedBehindThresholdMeters: Double = 0.0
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
        config: RadarEvaluationConfig = RadarEvaluationConfig(),
        routeCoordinates: [CLLocationCoordinate2D] = [],
        ignoredCameraIDs: Set<UUID> = []
    ) -> (alert: ActiveRadarAlert?, nearestDistanceMeters: Double?) {
        let warningRadius = adaptiveWarningRadius(speedKmh: riderSpeedKmh, baseWarningMeters: config.baseWarningMeters)
        let hasActiveRoute = routeCoordinates.count >= 2
        let riderRouteProgress = hasActiveRoute
            ? GeoMath.remainingDistanceAlongPolyline(from: riderLocation, polyline: routeCoordinates)
            : nil
        let routeFilterActive = (riderRouteProgress?.closestDistanceMeters ?? .infinity) <= 70.0

        var bestAlert: ActiveRadarAlert?
        var bestDistance = Double.infinity
        var nearestAny = Double.infinity

        for cam in cameras where cam.isEnabled && !ignoredCameraIDs.contains(cam.id) {
            let camCoord = CLLocationCoordinate2D(latitude: cam.latitude, longitude: cam.longitude)
            let dist = GeoMath.haversineDistance(
                lat1: riderLocation.latitude, lon1: riderLocation.longitude,
                lat2: cam.latitude, lon2: cam.longitude
            )
            let rel = GeoMath.relativeForwardAndLateralMeters(
                from: riderLocation,
                headingDegrees: riderCourseDegrees,
                to: camCoord
            )

            // Direction & ahead filtering
            if riderSpeedKmh >= 5.0 {
                if rel.forward <= config.passedBehindThresholdMeters {
                    continue
                }
                if dist > 40.0 {
                    let bearingToCam = GeoMath.bearingDegrees(
                        fromLat: riderLocation.latitude, fromLon: riderLocation.longitude,
                        toLat: cam.latitude, toLon: cam.longitude
                    )
                    let coneDiff = GeoMath.angularDifference(riderCourseDegrees, bearingToCam)
                    if coneDiff > config.maxForwardConeDegrees {
                        continue
                    }
                    if dist <= 120.0 && rel.lateral > config.maxCloseLateralMeters {
                        continue
                    }
                } else {
                    if rel.lateral > config.maxCloseLateralMeters {
                        continue
                    }
                }
                if let camDir = cam.directionDegrees {
                    let dirDiff = GeoMath.angularDifference(riderCourseDegrees, camDir)
                    if dirDiff > config.maxCameraDirectionDiffDegrees {
                        continue
                    }
                }
            } else {
                if rel.forward < -10.0 {
                    continue
                }
                if let camDir = cam.directionDegrees {
                    let dirDiff = GeoMath.angularDifference(riderCourseDegrees, camDir)
                    if dirDiff > config.maxCameraDirectionDiffDegrees {
                        continue
                    }
                }
            }

            // Active route corridor filtering (only when rider is actually on the active route)
            if routeFilterActive, let riderProg = riderRouteProgress, dist <= warningRadius {
                let camRoute = GeoMath.remainingDistanceAlongPolyline(from: camCoord, polyline: routeCoordinates)
                guard camRoute.closestDistanceMeters <= config.routeCorridorMeters,
                      camRoute.remainingMeters <= riderProg.remainingMeters + 15.0 else {
                    continue
                }
            }

            // Track nearest qualifying radar strictly ahead in our direction
            if dist < nearestAny {
                nearestAny = dist
            }
            guard dist <= warningRadius else { continue }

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
    @Published var config = RadarEvaluationConfig() {
        didSet {
            UserDefaults.standard.set(config.overspeedToleranceKmh, forKey: Self.toleranceKey)
            UserDefaults.standard.set(config.baseWarningMeters, forKey: Self.warningMetersKey)
        }
    }

    private static let toleranceKey = "com.himadash.radar.overspeedToleranceKmh"
    private static let warningMetersKey = "com.himadash.radar.baseWarningMeters"

    private var announcedStages: [UUID: Set<AlertSeverity>] = [:]
    private var closestApproachedMeters: [UUID: Double] = [:]
    private var passedCameras: [UUID: Date] = [:]
    private var voiceService: VoiceAlertService?
    private var sectionEntryTime: Date?
    private var sectionDistanceMeters: Double = 0
    private var sectionLastLocation: CLLocation?
    private var activeSectionID: UUID?

    init() {
        var loaded = RadarEvaluationConfig()
        if UserDefaults.standard.object(forKey: Self.toleranceKey) != nil {
            loaded.overspeedToleranceKmh = UserDefaults.standard.double(forKey: Self.toleranceKey)
        }
        if UserDefaults.standard.object(forKey: Self.warningMetersKey) != nil {
            loaded.baseWarningMeters = max(300.0, UserDefaults.standard.double(forKey: Self.warningMetersKey))
        }
        self.config = loaded
    }

    func attach(voiceService: VoiceAlertService) {
        self.voiceService = voiceService
    }

    func update(
        location: CLLocation,
        speedKmh: Double,
        courseDegrees: Double,
        cameras: [SpeedCamera],
        routeCoordinates: [CLLocationCoordinate2D] = []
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
        let candidatesByID = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0) })

        // Prune passedCameras older than 45s or farther than 150m away
        passedCameras = passedCameras.filter { id, passedAt in
            guard location.timestamp.timeIntervalSince(passedAt) <= 45.0,
                  let cam = candidatesByID[id] else {
                return false
            }
            let dist = GeoMath.haversineDistance(
                lat1: location.coordinate.latitude, lon1: location.coordinate.longitude,
                lat2: cam.latitude, lon2: cam.longitude
            )
            return dist <= 150.0
        }

        // Detect cameras we just passed
        var trackedIDs = Set(closestApproachedMeters.keys)
        if let activeID = activeAlert?.cameraID {
            trackedIDs.insert(activeID)
        }
        for id in trackedIDs {
            guard let cam = candidatesByID[id] else {
                closestApproachedMeters.removeValue(forKey: id)
                announcedStages.removeValue(forKey: id)
                continue
            }
            let camCoord = CLLocationCoordinate2D(latitude: cam.latitude, longitude: cam.longitude)
            let dist = GeoMath.haversineDistance(location.coordinate, camCoord)
            let rel = GeoMath.relativeForwardAndLateralMeters(
                from: location.coordinate,
                headingDegrees: courseDegrees,
                to: camCoord
            )
            let minDist = closestApproachedMeters[id]
            let crossedBehind = speedKmh >= 5.0 && rel.forward <= 0.0
            let recedingAfterCloseApproach = minDist.map { $0 < 45.0 && dist > $0 + 12.0 } ?? false
            if crossedBehind || recedingAfterCloseApproach {
                passedCameras[id] = location.timestamp
                closestApproachedMeters.removeValue(forKey: id)
                announcedStages.removeValue(forKey: id)
            }
        }

        let result = RadarProximityEvaluator.evaluate(
            riderLocation: location.coordinate,
            riderCourseDegrees: courseDegrees,
            riderSpeedKmh: speedKmh,
            cameras: candidates,
            config: config,
            routeCoordinates: routeCoordinates,
            ignoredCameraIDs: Set(passedCameras.keys)
        )

        nearestRadarDistanceMeters = result.nearestDistanceMeters
        activeAlert = result.alert

        // Track closest approach for active alert
        if let alert = result.alert {
            let prevMin = closestApproachedMeters[alert.cameraID] ?? .infinity
            closestApproachedMeters[alert.cameraID] = min(prevMin, alert.distanceMeters)
        }

        // Prune announcedStages & closestApproachedMeters for cameras no longer near warning radius
        let warningRadius = RadarProximityEvaluator.adaptiveWarningRadius(
            speedKmh: speedKmh,
            baseWarningMeters: config.baseWarningMeters
        )
        let keepThreshold = result.alert == nil ? 200.0 : (warningRadius + 200.0)
        let staleIDs = Set(announcedStages.keys).union(closestApproachedMeters.keys).filter { id in
            guard let cam = candidatesByID[id] else { return true }
            let dist = GeoMath.haversineDistance(
                lat1: location.coordinate.latitude, lon1: location.coordinate.longitude,
                lat2: cam.latitude, lon2: cam.longitude
            )
            return dist > keepThreshold
        }
        for id in staleIDs {
            announcedStages.removeValue(forKey: id)
            closestApproachedMeters.removeValue(forKey: id)
        }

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
        closestApproachedMeters.removeAll()
        passedCameras.removeAll()
        activeAlert = nil
    }
}
