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

enum RadarVoiceStage: String, Hashable, Sendable {
    case far
    case close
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
    var silenceRadarVoiceBelowLimit: Bool = true
    var enableRoadHazardAlerts: Bool = true
    var enableAttentionPointAlerts: Bool = true
}

enum RadarProximityEvaluator {
    static func adaptiveWarningRadius(speedKmh: Double, baseWarningMeters: Double) -> Double {
        let speedMps = max(0, speedKmh) / 3.6
        return max(baseWarningMeters, speedMps * 24.0)
    }

    static func warningRadius(for category: AlertCategory, speedKmh: Double, baseWarningMeters: Double) -> Double {
        let radarRadius = adaptiveWarningRadius(speedKmh: speedKmh, baseWarningMeters: baseWarningMeters)
        let speedMps = max(0, speedKmh) / 3.6
        switch category {
        case .radar:
            return radarRadius
        case .roadHazard:
            return min(radarRadius, max(240.0, speedMps * 13.0))
        case .attentionPoint:
            return min(radarRadius, max(350.0, speedMps * 16.0))
        }
    }

    static func voiceStage(for alert: ActiveRadarAlert, config: RadarEvaluationConfig) -> RadarVoiceStage {
        alert.distanceMeters <= config.imminentMeters ? .close : .far
    }

    static func shouldSpeakAlert(
        _ alert: ActiveRadarAlert,
        stage: RadarVoiceStage,
        announcedStages: Set<RadarVoiceStage>,
        config: RadarEvaluationConfig
    ) -> Bool {
        guard !announcedStages.contains(stage) else { return false }
        switch alert.kind.category {
        case .radar:
            if alert.speedLimitKmh != nil && config.silenceRadarVoiceBelowLimit && !alert.isOverspeeding {
                return false
            }
            return true
        case .roadHazard:
            return config.enableRoadHazardAlerts && announcedStages.isEmpty && alert.currentSpeedKmh >= 12.0
        case .attentionPoint:
            return config.enableAttentionPointAlerts && announcedStages.isEmpty && alert.currentSpeedKmh >= 12.0
        }
    }

    private static func categoryRank(_ category: AlertCategory) -> Int {
        switch category {
        case .radar: return 2
        case .roadHazard: return 1
        case .attentionPoint: return 0
        }
    }

    private static func severityRank(_ severity: AlertSeverity) -> Int {
        switch severity {
        case .overspeed: return 2
        case .imminent: return 1
        case .early: return 0
        }
    }

    private static func isHigherPriority(_ lhs: ActiveRadarAlert, than rhs: ActiveRadarAlert) -> Bool {
        if lhs.isOverspeeding != rhs.isOverspeeding {
            return lhs.isOverspeeding
        }
        let lc = categoryRank(lhs.kind.category)
        let rc = categoryRank(rhs.kind.category)
        if lc != rc {
            return lc > rc
        }
        let lRank = severityRank(lhs.severity)
        let rRank = severityRank(rhs.severity)
        if lRank != rRank {
            return lRank > rRank
        }
        return lhs.distanceMeters < rhs.distanceMeters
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
        let hasActiveRoute = routeCoordinates.count >= 2
        let riderRouteProgress = hasActiveRoute
            ? GeoMath.remainingDistanceAlongPolyline(from: riderLocation, polyline: routeCoordinates)
            : nil
        let routeFilterActive = (riderRouteProgress?.closestDistanceMeters ?? .infinity) <= 70.0

        var bestAlert: ActiveRadarAlert?
        var nearestAny = Double.infinity

        for cam in cameras where cam.isEnabled && !ignoredCameraIDs.contains(cam.id) {
            if cam.kind.category == .roadHazard && !config.enableRoadHazardAlerts { continue }
            if cam.kind.category == .attentionPoint && !config.enableAttentionPointAlerts { continue }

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

            if let camDir = cam.directionDegrees {
                let dirDiff = GeoMath.angularDifference(riderCourseDegrees, camDir)
                if dirDiff > config.maxCameraDirectionDiffDegrees {
                    continue
                }
            }

            // Active route corridor filtering (evaluated before the straight-line cone so cameras
            // around curves stay visible and off-route cameras beyond warningRadius never pollute nearestAny)
            if routeFilterActive, let riderProg = riderRouteProgress {
                if riderSpeedKmh >= 5.0 && dist < 35.0 && rel.forward <= config.passedBehindThresholdMeters {
                    continue
                }
                if riderSpeedKmh < 5.0 && rel.forward < -10.0 {
                    continue
                }
                let camRoute = GeoMath.remainingDistanceAlongPolyline(from: camCoord, polyline: routeCoordinates)
                guard camRoute.closestDistanceMeters <= config.routeCorridorMeters,
                      camRoute.remainingMeters <= riderProg.remainingMeters + 15.0 else {
                    continue
                }
            } else {
                // Direction & ahead filtering when riding free (no active route)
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
                    } else if rel.lateral > config.maxCloseLateralMeters {
                        continue
                    }
                } else if rel.forward < -10.0 {
                    continue
                }
            }

            // Track nearest qualifying radar strictly ahead in our direction
            if cam.kind.category == .radar && dist < nearestAny {
                nearestAny = dist
            }
            let itemWarningRadius = warningRadius(
                for: cam.kind.category,
                speedKmh: riderSpeedKmh,
                baseWarningMeters: config.baseWarningMeters
            )
            guard dist <= itemWarningRadius else { continue }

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

            let candidateAlert = ActiveRadarAlert(
                cameraID: cam.id,
                name: cam.name,
                kind: cam.kind,
                distanceMeters: dist,
                speedLimitKmh: cam.speedLimitKmh,
                currentSpeedKmh: riderSpeedKmh,
                isOverspeeding: isOverspeed,
                severity: severity
            )
            if let currentBest = bestAlert {
                if isHigherPriority(candidateAlert, than: currentBest) {
                    bestAlert = candidateAlert
                }
            } else {
                bestAlert = candidateAlert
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
            UserDefaults.standard.set(config.silenceRadarVoiceBelowLimit, forKey: Self.silenceBelowLimitKey)
            UserDefaults.standard.set(config.enableRoadHazardAlerts, forKey: Self.roadHazardsEnabledKey)
            UserDefaults.standard.set(config.enableAttentionPointAlerts, forKey: Self.attentionPointsEnabledKey)
        }
    }

    private static let toleranceKey = "com.himadash.radar.overspeedToleranceKmh"
    private static let warningMetersKey = "com.himadash.radar.baseWarningMeters"
    private static let silenceBelowLimitKey = "com.himadash.radar.silenceVoiceBelowLimit"
    private static let roadHazardsEnabledKey = "com.himadash.radar.roadHazardsEnabled"
    private static let attentionPointsEnabledKey = "com.himadash.radar.attentionPointsEnabled"

    private var announcedStages: [UUID: Set<RadarVoiceStage>] = [:]
    private var closestApproachedMeters: [UUID: Double] = [:]
    private var passedCameras: [UUID: Date] = [:]
    private var sessionDismissedCameraIDs: Set<UUID> = []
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
        if UserDefaults.standard.object(forKey: Self.silenceBelowLimitKey) != nil {
            loaded.silenceRadarVoiceBelowLimit = UserDefaults.standard.bool(forKey: Self.silenceBelowLimitKey)
        }
        if UserDefaults.standard.object(forKey: Self.roadHazardsEnabledKey) != nil {
            loaded.enableRoadHazardAlerts = UserDefaults.standard.bool(forKey: Self.roadHazardsEnabledKey)
        }
        if UserDefaults.standard.object(forKey: Self.attentionPointsEnabledKey) != nil {
            loaded.enableAttentionPointAlerts = UserDefaults.standard.bool(forKey: Self.attentionPointsEnabledKey)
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
        guard location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 65.0 else { return }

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
        let candidatesByID = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        // Prune passedCameras older than 180s or farther than 150m away
        passedCameras = passedCameras.filter { id, passedAt in
            guard location.timestamp.timeIntervalSince(passedAt) <= 180.0,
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
        var newlyPassedSectionIDs: [UUID] = []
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
                if cam.kind == .sectionRadar {
                    newlyPassedSectionIDs.append(id)
                }
            }
        }

        let result = RadarProximityEvaluator.evaluate(
            riderLocation: location.coordinate,
            riderCourseDegrees: courseDegrees,
            riderSpeedKmh: speedKmh,
            cameras: candidates,
            config: config,
            routeCoordinates: routeCoordinates,
            ignoredCameraIDs: Set(passedCameras.keys).union(sessionDismissedCameraIDs)
        )

        nearestRadarDistanceMeters = result.nearestDistanceMeters
        activeAlert = result.alert

        // Track closest approach for active alert
        if let alert = result.alert {
            let prevMin = closestApproachedMeters[alert.cameraID] ?? .infinity
            closestApproachedMeters[alert.cameraID] = min(prevMin, alert.distanceMeters)
        }

        // Prune announcedStages & closestApproachedMeters using a stable threshold so brief
        // alert dropouts do not wipe already-announced stages and re-trigger duplicate speech.
        let warningRadius = RadarProximityEvaluator.adaptiveWarningRadius(
            speedKmh: speedKmh,
            baseWarningMeters: config.baseWarningMeters
        )
        let keepThreshold = warningRadius + 250.0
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

        // Track live average speed for section-radar zones (e.g. MTOP Interbalnearia)
        if let passedSecID = newlyPassedSectionIDs.first {
            if let currentSecID = activeSectionID, passedSecID != currentSecID, sectionDistanceMeters > 200 {
                clearSectionState()
            } else if activeSectionID == nil, let cam = candidatesByID[passedSecID] {
                activeSectionID = cam.id
                activeSectionLimitKmh = cam.speedLimitKmh
                activeSectionName = cam.name
                sectionEntryTime = location.timestamp
                sectionDistanceMeters = 0
                sectionLastLocation = location
            }
        } else if let alert = result.alert, alert.kind == .sectionRadar, alert.distanceMeters < 40, activeSectionID == nil {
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
            if sectionDistanceMeters >= 5000 || elapsed >= 300 {
                clearSectionState()
            }
        }

        guard let alert = result.alert else {
            return
        }

        var stages = announcedStages[alert.cameraID] ?? []
        let stage = RadarProximityEvaluator.voiceStage(for: alert, config: config)
        if RadarProximityEvaluator.shouldSpeakAlert(alert, stage: stage, announcedStages: stages, config: config) {
            let didAnnounce = (voiceService == nil) || (voiceService?.announceRadarAlert(alert, stage: stage) == true)
            if didAnnounce {
                if alert.kind.category == .radar {
                    stages.insert(stage)
                    // Avoid firing .far after .close if GPS briefly bounces over imminentMeters
                    if stage == .close {
                        stages.insert(.far)
                    }
                } else {
                    // Road hazards and attention points announce at most once per approach
                    stages.insert(.far)
                    stages.insert(.close)
                }
                announcedStages[alert.cameraID] = stages
            }
        }
    }

    private func clearSectionState() {
        activeSectionID = nil
        activeSectionAvgSpeedKmh = nil
        activeSectionLimitKmh = nil
        activeSectionName = nil
        sectionEntryTime = nil
        sectionDistanceMeters = 0
        sectionLastLocation = nil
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

    func dismissCameraForSession(id: UUID) {
        sessionDismissedCameraIDs.insert(id)
        announcedStages.removeValue(forKey: id)
        closestApproachedMeters.removeValue(forKey: id)
        if activeAlert?.cameraID == id {
            activeAlert = nil
        }
        if activeSectionID == id {
            clearSectionState()
        }
    }

    func resetCooldowns() {
        announcedStages.removeAll()
        closestApproachedMeters.removeAll()
        passedCameras.removeAll()
        sessionDismissedCameraIDs.removeAll()
        activeAlert = nil
        clearSectionState()
    }
}
