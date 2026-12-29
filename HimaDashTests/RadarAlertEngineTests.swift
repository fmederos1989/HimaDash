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
}
