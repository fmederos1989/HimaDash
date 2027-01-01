import XCTest
import CoreLocation
@testable import HimaDash

final class RadarAlertEngineTests: XCTestCase {
    func testForwardRadarTriggersAlertAndOverspeed() {
        let cam = CameraCandidate(
            id: UUID(),
            name: "Radar Norte",
            kind: .fixedRadar,
            latitude: -34.5970, // ~330m north of rider
            longitude: -58.3800,
            speedLimitKmh: 60,
            directionDegrees: 0,
            isEnabled: true
        )
        let rider = CLLocationCoordinate2D(latitude: -34.6000, longitude: -58.3800)

        let res = RadarProximityEvaluator.evaluate(
            riderLocation: rider,
            riderCourseDegrees: 0, // Heading north towards camera
            riderSpeedKmh: 78,     // Overspeeding (> 60 + 5)
            cameras: [cam]
        )

        XCTAssertNotNil(res.alert)
        XCTAssertTrue(res.alert!.isOverspeeding)
        XCTAssertEqual(res.alert!.severity, .overspeed)
    }

    func testBehindRadarIsIgnoredWhileMoving() {
        let cam = CameraCandidate(
            id: UUID(),
            name: "Radar Atrás",
            kind: .fixedRadar,
            latitude: -34.6030, // ~330m south of rider
            longitude: -58.3800,
            speedLimitKmh: 60,
            directionDegrees: nil,
            isEnabled: true
        )
        let rider = CLLocationCoordinate2D(latitude: -34.6000, longitude: -58.3800)

        let res = RadarProximityEvaluator.evaluate(
            riderLocation: rider,
            riderCourseDegrees: 0, // Heading north AWAY from camera
            riderSpeedKmh: 70,
            cameras: [cam]
        )

        XCTAssertNil(res.alert)
    }

    func testSpeedAdaptiveRadiusScalesUpAtHighwaySpeed() {
        let cityRadius = RadarProximityEvaluator.adaptiveWarningRadius(speedKmh: 40, baseWarningMeters: 500)
        let highwayRadius = RadarProximityEvaluator.adaptiveWarningRadius(speedKmh: 120, baseWarningMeters: 500)
        XCTAssertEqual(cityRadius, 500, accuracy: 1.0)
        XCTAssertGreaterThan(highwayRadius, 750)
    }

    func testCountRadarsAlongPolyline() {
        let line = [
            CLLocationCoordinate2D(latitude: -34.6000, longitude: -58.3800),
            CLLocationCoordinate2D(latitude: -34.5900, longitude: -58.3800)
        ]
        let onRoute = CameraCandidate(id: UUID(), name: "En ruta", kind: .fixedRadar, latitude: -34.5950, longitude: -58.3801, speedLimitKmh: 80, directionDegrees: nil, isEnabled: true)
        let farAway = CameraCandidate(id: UUID(), name: "Lejos", kind: .fixedRadar, latitude: -34.5950, longitude: -58.4100, speedLimitKmh: 80, directionDegrees: nil, isEnabled: true)
        let fuel = CameraCandidate(id: UUID(), name: "Nafta", kind: .fuel, latitude: -34.5950, longitude: -58.3800, speedLimitKmh: nil, directionDegrees: nil, isEnabled: true)

        let count = RadarProximityEvaluator.countRadarsAlongPolyline(coords: line, cameras: [onRoute, farAway, fuel])
        XCTAssertEqual(count, 1)
    }

    func testRoadSpeedLimitParserAndEffectiveLimit() {
        XCTAssertEqual(RoadSpeedLimitMatcher.parseMaxSpeed("75"), 75)
        XCTAssertEqual(RoadSpeedLimitMatcher.parseMaxSpeed("60 km/h"), 60)
        XCTAssertEqual(RoadSpeedLimitMatcher.parseMaxSpeed("UY:urban"), 45)
        XCTAssertEqual(RoadSpeedLimitMatcher.parseMaxSpeed("UY:rural"), 90)
        XCTAssertEqual(RoadSpeedLimitMatcher.parseMaxSpeed("50 mph"), 80)

        XCTAssertEqual(RoadSpeedLimitMatcher.effectiveLimit(roadLimit: 75, radarLimit: 60), 60)
        XCTAssertEqual(RoadSpeedLimitMatcher.effectiveLimit(roadLimit: 45, radarLimit: 60), 45)
        XCTAssertEqual(RoadSpeedLimitMatcher.effectiveLimit(roadLimit: 75, radarLimit: nil), 75)
        XCTAssertNil(RoadSpeedLimitMatcher.effectiveLimit(roadLimit: nil, radarLimit: nil))
    }

    func testRoadSpeedLimitMatchClosest() {
        let seg = RoadSpeedSegment(
            id: "av-italia",
            name: "Av. Italia",
            speedLimitKmh: 75,
            coords: [
                CoordinatePoint(lat: -34.8837, lon: -56.0856),
                CoordinatePoint(lat: -34.8891, lon: -56.1074)
            ],
            isFromOSM: false
        )
        let onRoad = CLLocationCoordinate2D(latitude: -34.8864, longitude: -56.0965)
        let farOff = CLLocationCoordinate2D(latitude: -34.9100, longitude: -56.1800)

        XCTAssertEqual(RoadSpeedLimitMatcher.matchClosest(at: onRoad, segments: [seg])?.speedLimitKmh, 75)
        XCTAssertNil(RoadSpeedLimitMatcher.matchClosest(at: farOff, segments: [seg]))
    }

    func testJustPassedRadarClearsAlertAndNearestImmediately() {
        let cam = CameraCandidate(
            id: UUID(),
            name: "Radar Pasado",
            kind: .fixedRadar,
            latitude: -34.6001, // ~11m south (behind) rider heading north
            longitude: -58.3800,
            speedLimitKmh: 60,
            directionDegrees: 0,
            isEnabled: true
        )
        let rider = CLLocationCoordinate2D(latitude: -34.6000, longitude: -58.3800)

        let res = RadarProximityEvaluator.evaluate(
            riderLocation: rider,
            riderCourseDegrees: 0,
            riderSpeedKmh: 50,
            cameras: [cam]
        )

        XCTAssertNil(res.alert)
        XCTAssertNil(res.nearestDistanceMeters)
    }

    func testOppositeAndCrossDirectionCamerasAreIgnored() {
        let rider = CLLocationCoordinate2D(latitude: -34.6000, longitude: -58.3800)
        let opposite = CameraCandidate(
            id: UUID(),
            name: "Radar Contrario",
            kind: .fixedRadar,
            latitude: -34.5975,
            longitude: -58.3800,
            speedLimitKmh: 60,
            directionDegrees: 180,
            isEnabled: true
        )
        let crossStreet = CameraCandidate(
            id: UUID(),
            name: "Radar Transversal",
            kind: .fixedRadar,
            latitude: -34.5975,
            longitude: -58.3800,
            speedLimitKmh: 60,
            directionDegrees: 90,
            isEnabled: true
        )

        let res = RadarProximityEvaluator.evaluate(
            riderLocation: rider,
            riderCourseDegrees: 0,
            riderSpeedKmh: 55,
            cameras: [opposite, crossStreet]
        )

        XCTAssertNil(res.alert)
        XCTAssertNil(res.nearestDistanceMeters)
    }

    func testParallelStreetCameraIsIgnored() {
        let rider = CLLocationCoordinate2D(latitude: -34.6000, longitude: -58.3800)
        // ~67m north and ~60m east (~90m total distance, lateral > 40m)
        let parallel = CameraCandidate(
            id: UUID(),
            name: "Radar Paralela",
            kind: .fixedRadar,
            latitude: -34.5994,
            longitude: -58.37935,
            speedLimitKmh: 60,
            directionDegrees: 0,
            isEnabled: true
        )

        let res = RadarProximityEvaluator.evaluate(
            riderLocation: rider,
            riderCourseDegrees: 0,
            riderSpeedKmh: 65,
            cameras: [parallel]
        )

        XCTAssertNil(res.alert)
        XCTAssertNil(res.nearestDistanceMeters)
    }

    func testActiveRouteCorridorFiltering() {
        let route = [
            CLLocationCoordinate2D(latitude: -34.6050, longitude: -58.3800),
            CLLocationCoordinate2D(latitude: -34.5900, longitude: -58.3800)
        ]
        let rider = CLLocationCoordinate2D(latitude: -34.6000, longitude: -58.3800)
        let onRouteAhead = CameraCandidate(
            id: UUID(),
            name: "En Ruta",
            kind: .fixedRadar,
            latitude: -34.5970,
            longitude: -58.3800,
            speedLimitKmh: 60,
            directionDegrees: nil,
            isEnabled: true
        )
        let offRouteParallel = CameraCandidate(
            id: UUID(),
            name: "Otra Calle",
            kind: .fixedRadar,
            latitude: -34.5980,
            longitude: -58.3790, // ~92m east of route corridor
            speedLimitKmh: 60,
            directionDegrees: nil,
            isEnabled: true
        )
        let behindAlongRoute = CameraCandidate(
            id: UUID(),
            name: "Atrás en Ruta",
            kind: .fixedRadar,
            latitude: -34.6020,
            longitude: -58.3800,
            speedLimitKmh: 60,
            directionDegrees: nil,
            isEnabled: true
        )

        let onRes = RadarProximityEvaluator.evaluate(
            riderLocation: rider,
            riderCourseDegrees: 0,
            riderSpeedKmh: 60,
            cameras: [onRouteAhead, offRouteParallel, behindAlongRoute],
            routeCoordinates: route
        )
        XCTAssertEqual(onRes.alert?.cameraID, onRouteAhead.id)

        let offOnlyRes = RadarProximityEvaluator.evaluate(
            riderLocation: rider,
            riderCourseDegrees: 0,
            riderSpeedKmh: 60,
            cameras: [offRouteParallel, behindAlongRoute],
            routeCoordinates: route
        )
        XCTAssertNil(offOnlyRes.alert)
        XCTAssertNil(offOnlyRes.nearestDistanceMeters)
    }

    func testRemainingDistanceAlongPolylineAndOffsetCoordinate() {
        let start = CLLocationCoordinate2D(latitude: -34.6000, longitude: -58.3800)
        let mid = GeoMath.offsetCoordinate(from: start, distanceMeters: 500, bearingDegrees: 0)
        let end = GeoMath.offsetCoordinate(from: mid, distanceMeters: 500, bearingDegrees: 0)
        let rider = GeoMath.offsetCoordinate(from: start, distanceMeters: 200, bearingDegrees: 0)

        let progress = GeoMath.remainingDistanceAlongPolyline(from: rider, polyline: [start, mid, end])
        XCTAssertEqual(progress.closestSegmentIndex, 0)
        XCTAssertEqual(progress.closestDistanceMeters, 0, accuracy: 2.0)
        XCTAssertEqual(progress.remainingMeters, 800, accuracy: 5.0)
    }

    func testEffectiveLimitPrefersRadarOverEstimatedUrbanFallback() {
        XCTAssertEqual(RoadSpeedLimitMatcher.effectiveLimit(roadLimit: 45, radarLimit: 80, isRoadLimitEstimated: true), 80)
        XCTAssertEqual(RoadSpeedLimitMatcher.effectiveLimit(roadLimit: 45, radarLimit: 80, isRoadLimitEstimated: false), 45)
        XCTAssertEqual(RoadSpeedLimitMatcher.effectiveLimit(roadLimit: 45, radarLimit: nil, isRoadLimitEstimated: true), 45)
    }

    func testRadarPriorityPrefersEnforcedOverspeedOverCloserFuel() {
        let rider = CLLocationCoordinate2D(latitude: -34.9000, longitude: -56.1600)
        let fuelCoord = GeoMath.offsetCoordinate(from: rider, distanceMeters: 150, bearingDegrees: 0)
        let radarCoord = GeoMath.offsetCoordinate(from: rider, distanceMeters: 320, bearingDegrees: 0)

        let fuel = CameraCandidate(id: UUID(), name: "ANCAP", kind: .fuel, latitude: fuelCoord.latitude, longitude: fuelCoord.longitude, speedLimitKmh: nil, directionDegrees: nil, isEnabled: true)
        let radar = CameraCandidate(id: UUID(), name: "Radar 60", kind: .fixedRadar, latitude: radarCoord.latitude, longitude: radarCoord.longitude, speedLimitKmh: 60, directionDegrees: 0, isEnabled: true)

        let res = RadarProximityEvaluator.evaluate(
            riderLocation: rider,
            riderCourseDegrees: 0,
            riderSpeedKmh: 80,
            cameras: [fuel, radar]
        )
        XCTAssertEqual(res.alert?.cameraID, radar.id)
        XCTAssertTrue(res.alert?.isOverspeeding == true)
    }

    func testCurvedActiveRouteRetainsAheadCameraBeyondForwardCone() {
        let start = CLLocationCoordinate2D(latitude: -34.9000, longitude: -56.1600)
        let corner = GeoMath.offsetCoordinate(from: start, distanceMeters: 100, bearingDegrees: 0)
        let eastEnd = GeoMath.offsetCoordinate(from: corner, distanceMeters: 400, bearingDegrees: 90)
        let camCoord = GeoMath.offsetCoordinate(from: corner, distanceMeters: 250, bearingDegrees: 90)

        let cam = CameraCandidate(
            id: UUID(),
            name: "Radar Curva",
            kind: .fixedRadar,
            latitude: camCoord.latitude,
            longitude: camCoord.longitude,
            speedLimitKmh: 60,
            directionDegrees: nil,
            isEnabled: true
        )

        let res = RadarProximityEvaluator.evaluate(
            riderLocation: start,
            riderCourseDegrees: 0,
            riderSpeedKmh: 50,
            cameras: [cam],
            routeCoordinates: [start, corner, eastEnd]
        )
        XCTAssertEqual(res.alert?.cameraID, cam.id)
    }

    func testRadarVoiceSilencedBelowLimitAndMaxTwoStagesWhenOverspeeding() {
        let cfg = RadarEvaluationConfig()
        let camID = UUID()

        let farWithinLimit = ActiveRadarAlert(
            cameraID: camID,
            name: "Radar Av. Italia",
            kind: .fixedRadar,
            distanceMeters: 420,
            speedLimitKmh: 60,
            currentSpeedKmh: 60,
            isOverspeeding: false,
            severity: .early
        )
        let closeWithinLimit = ActiveRadarAlert(
            cameraID: camID,
            name: "Radar Av. Italia",
            kind: .fixedRadar,
            distanceMeters: 150,
            speedLimitKmh: 60,
            currentSpeedKmh: 64,
            isOverspeeding: false,
            severity: .imminent
        )

        XCTAssertEqual(RadarProximityEvaluator.voiceStage(for: farWithinLimit, config: cfg), .far)
        XCTAssertEqual(RadarProximityEvaluator.voiceStage(for: closeWithinLimit, config: cfg), .close)
        XCTAssertFalse(RadarProximityEvaluator.shouldSpeakAlert(farWithinLimit, stage: .far, announcedStages: [], config: cfg))
        XCTAssertFalse(RadarProximityEvaluator.shouldSpeakAlert(closeWithinLimit, stage: .close, announcedStages: [], config: cfg))

        let farOver = ActiveRadarAlert(
            cameraID: camID,
            name: "Radar Av. Italia",
            kind: .fixedRadar,
            distanceMeters: 420,
            speedLimitKmh: 60,
            currentSpeedKmh: 72,
            isOverspeeding: true,
            severity: .overspeed
        )
        let closeOver = ActiveRadarAlert(
            cameraID: camID,
            name: "Radar Av. Italia",
            kind: .fixedRadar,
            distanceMeters: 150,
            speedLimitKmh: 60,
            currentSpeedKmh: 72,
            isOverspeeding: true,
            severity: .overspeed
        )

        XCTAssertTrue(RadarProximityEvaluator.shouldSpeakAlert(farOver, stage: .far, announcedStages: [], config: cfg))
        XCTAssertFalse(RadarProximityEvaluator.shouldSpeakAlert(farOver, stage: .far, announcedStages: [.far], config: cfg))
        XCTAssertTrue(RadarProximityEvaluator.shouldSpeakAlert(closeOver, stage: .close, announcedStages: [.far], config: cfg))
        XCTAssertFalse(RadarProximityEvaluator.shouldSpeakAlert(closeOver, stage: .close, announcedStages: [.far, .close], config: cfg))

        var verboseCfg = RadarEvaluationConfig()
        verboseCfg.silenceRadarVoiceBelowLimit = false
        XCTAssertTrue(RadarProximityEvaluator.shouldSpeakAlert(farWithinLimit, stage: .far, announcedStages: [], config: verboseCfg))
        XCTAssertTrue(RadarProximityEvaluator.shouldSpeakAlert(closeWithinLimit, stage: .close, announcedStages: [.far], config: verboseCfg))
    }

    func testRoadHazardAndAttentionPointSpeakOnceAndRespectCategoryToggles() {
        let cfg = RadarEvaluationConfig()
        let hazardAlert = ActiveRadarAlert(
            cameraID: UUID(),
            name: "Reductor",
            kind: .speedBump,
            distanceMeters: 180,
            speedLimitKmh: 30,
            currentSpeedKmh: 45,
            isOverspeeding: true,
            severity: .overspeed
        )
        let slowHazardAlert = ActiveRadarAlert(
            cameraID: hazardAlert.cameraID,
            name: "Reductor",
            kind: .speedBump,
            distanceMeters: 180,
            speedLimitKmh: 30,
            currentSpeedKmh: 8,
            isOverspeeding: false,
            severity: .imminent
        )

        XCTAssertTrue(RadarProximityEvaluator.shouldSpeakAlert(hazardAlert, stage: .close, announcedStages: [], config: cfg))
        XCTAssertFalse(RadarProximityEvaluator.shouldSpeakAlert(hazardAlert, stage: .close, announcedStages: [.far, .close], config: cfg))
        XCTAssertFalse(RadarProximityEvaluator.shouldSpeakAlert(hazardAlert, stage: .close, announcedStages: [.far], config: cfg))
        XCTAssertFalse(RadarProximityEvaluator.shouldSpeakAlert(slowHazardAlert, stage: .close, announcedStages: [], config: cfg))

        let rider = CLLocationCoordinate2D(latitude: -34.9000, longitude: -56.1600)
        let hazardCoord = GeoMath.offsetCoordinate(from: rider, distanceMeters: 150, bearingDegrees: 0)
        let tollCoord = GeoMath.offsetCoordinate(from: rider, distanceMeters: 220, bearingDegrees: 0)

        let bump = CameraCandidate(id: UUID(), name: "Lomo", kind: .speedBump, latitude: hazardCoord.latitude, longitude: hazardCoord.longitude, speedLimitKmh: nil, directionDegrees: nil, isEnabled: true)
        let toll = CameraCandidate(id: UUID(), name: "Peaje Pando", kind: .tollBooth, latitude: tollCoord.latitude, longitude: tollCoord.longitude, speedLimitKmh: nil, directionDegrees: nil, isEnabled: true)

        var noHazards = RadarEvaluationConfig()
        noHazards.enableRoadHazardAlerts = false
        let resNoHazard = RadarProximityEvaluator.evaluate(riderLocation: rider, riderCourseDegrees: 0, riderSpeedKmh: 50, cameras: [bump, toll], config: noHazards)
        XCTAssertEqual(resNoHazard.alert?.cameraID, toll.id)
        XCTAssertNil(resNoHazard.nearestDistanceMeters)

        var noAttention = RadarEvaluationConfig()
        noAttention.enableAttentionPointAlerts = false
        let resNoAttention = RadarProximityEvaluator.evaluate(riderLocation: rider, riderCourseDegrees: 0, riderSpeedKmh: 50, cameras: [toll], config: noAttention)
        XCTAssertNil(resNoAttention.alert)
    }

    func testAlertCategoryPriorityRadarBeatsHazardBeatsAttention() {
        let rider = CLLocationCoordinate2D(latitude: -34.9000, longitude: -56.1600)
        let urbanCoord = GeoMath.offsetCoordinate(from: rider, distanceMeters: 110, bearingDegrees: 0)
        let curveCoord = GeoMath.offsetCoordinate(from: rider, distanceMeters: 190, bearingDegrees: 0)
        let radarCoord = GeoMath.offsetCoordinate(from: rider, distanceMeters: 300, bearingDegrees: 0)

        let urban = CameraCandidate(id: UUID(), name: "Zona Urbana", kind: .urbanZone, latitude: urbanCoord.latitude, longitude: urbanCoord.longitude, speedLimitKmh: nil, directionDegrees: nil, isEnabled: true)
        let curve = CameraCandidate(id: UUID(), name: "Curva Cerrada", kind: .sharpCurve, latitude: curveCoord.latitude, longitude: curveCoord.longitude, speedLimitKmh: nil, directionDegrees: nil, isEnabled: true)
        let radar = CameraCandidate(id: UUID(), name: "Radar 60", kind: .fixedRadar, latitude: radarCoord.latitude, longitude: radarCoord.longitude, speedLimitKmh: 60, directionDegrees: 0, isEnabled: true)

        let allThree = RadarProximityEvaluator.evaluate(riderLocation: rider, riderCourseDegrees: 0, riderSpeedKmh: 55, cameras: [urban, curve, radar])
        XCTAssertEqual(allThree.alert?.cameraID, radar.id)
        XCTAssertEqual(allThree.nearestDistanceMeters ?? -1, 300, accuracy: 8.0)

        let hazardAndAttention = RadarProximityEvaluator.evaluate(riderLocation: rider, riderCourseDegrees: 0, riderSpeedKmh: 55, cameras: [urban, curve])
        XCTAssertEqual(hazardAndAttention.alert?.cameraID, curve.id)
        XCTAssertNil(hazardAndAttention.nearestDistanceMeters)

        let attentionOnly = RadarProximityEvaluator.evaluate(riderLocation: rider, riderCourseDegrees: 0, riderSpeedKmh: 55, cameras: [urban])
        XCTAssertEqual(attentionOnly.alert?.cameraID, urban.id)
        XCTAssertNil(attentionOnly.nearestDistanceMeters)
    }
}
