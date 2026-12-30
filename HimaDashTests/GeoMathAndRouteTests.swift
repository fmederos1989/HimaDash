import XCTest
@testable import HimaDash

final class GeoMathAndRouteTests: XCTestCase {
    func testHaversineKnownDistance() {
        // Obelisco to Plaza de Mayo ~1.03 km
        let dist = GeoMath.haversineDistance(
            lat1: -34.603722, lon1: -58.381592,
            lat2: -34.608418, lon2: -58.373161
        )
        XCTAssertGreaterThan(dist, 850)
        XCTAssertLessThan(dist, 1200)
    }

    func testBearingNorthAndEast() {
        let north = GeoMath.bearingDegrees(fromLat: -34.60, fromLon: -58.38, toLat: -34.50, toLon: -58.38)
        XCTAssertEqual(north, 0.0, accuracy: 0.5)

        let east = GeoMath.bearingDegrees(fromLat: -34.60, fromLon: -58.38, toLat: -34.60, toLon: -58.28)
        XCTAssertEqual(east, 90.0, accuracy: 0.5)
    }

    func testAngularDifferenceWrapAround() {
        XCTAssertEqual(GeoMath.angularDifference(350, 10), 20.0, accuracy: 0.001)
        XCTAssertEqual(GeoMath.angularDifference(10, 350), 20.0, accuracy: 0.001)
        XCTAssertEqual(GeoMath.angularDifference(0, 180), 180.0, accuracy: 0.001)
    }

    func testDouglasPeuckerSimplification() {
        var line: [CoordinatePoint] = []
        for i in 0..<50 {
            // Nearly straight line with negligible jitter
            line.append(CoordinatePoint(lat: -34.60 + Double(i) * 0.001, lon: -58.38 + (i % 2 == 0 ? 0.0 : 0.00001)))
        }
        let simplified = GeoMath.douglasPeuckerSimplify(line, toleranceMeters: 15.0)
        XCTAssertLessThan(simplified.count, 5)
        XCTAssertEqual(simplified.first, line.first)
        XCTAssertEqual(simplified.last, line.last)
    }

    func testTrackCodecLZFSERoundTrip() {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let points = (0..<200).map { i in
            TrackPoint(
                lat: -34.60 + Double(i) * 0.0005,
                lon: -58.38 + Double(i) * 0.0004,
                altitude: 25.0 + Double(i) * 0.2,
                speedKmh: 75.0,
                course: 45.0,
                horizontalAccuracy: 5.0,
                timestamp: baseDate.addingTimeInterval(Double(i) * 2.0)
            )
        }
        let encoded = TrackCodec.encodePoints(points)
        let decoded = TrackCodec.decodePoints(from: encoded)
        XCTAssertEqual(decoded.count, points.count)
        XCTAssertEqual(decoded.first!.lat, points.first!.lat, accuracy: 1e-6)
        XCTAssertEqual(decoded.last!.speedKmh, points.last!.speedKmh, accuracy: 1e-4)
    }

    func testManeuverTypeParseUruguayNotUTurnAndKeepLane() {
        XCTAssertEqual(ManeuverType.parse(from: "Continuá en Uruguay"), .straight)
        XCTAssertEqual(ManeuverType.parse(from: "Giro en U en Av. Italia"), .uTurn)
        XCTAssertEqual(ManeuverType.parse(from: "Cambio de sentido más adelante"), .uTurn)
        XCTAssertEqual(ManeuverType.parse(from: "Mantén a la izquierda"), .slightLeft)
        XCTAssertEqual(ManeuverType.parse(from: "Mantén a la derecha"), .slightRight)
    }

    func testFormatDistanceCompactBoundaryAndNonFinite() {
        XCTAssertEqual(GeoMath.formatDistanceCompact(996), "1.0km")
        XCTAssertEqual(GeoMath.formatDistanceCompact(940), "940m")
        XCTAssertEqual(GeoMath.formatDistanceCompact(.nan), "--")
        XCTAssertEqual(GeoMath.formatChrono(.nan), "00:00")
        XCTAssertEqual(GeoMath.formatETA(remainingSeconds: .nan), "--:--")
    }
}
