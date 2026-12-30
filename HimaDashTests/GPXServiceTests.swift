import XCTest
@testable import HimaDash

final class GPXServiceTests: XCTestCase {
    func testGPXWaypointImportExtractsSpeedAndKind() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1">
          <wpt lat="-34.5528" lon="-58.4789">
            <name>Radar Gral Paz @80</name>
            <desc>Fotomulta fija 80 km/h</desc>
          </wpt>
          <wpt lat="-34.6144" lon="-58.3742">
            <name>Semáforo 9 de Julio @60</name>
            <desc>Control de semáforo rojo</desc>
          </wpt>
          <wpt lat="-31.4309" lon="-64.2896">
            <name>Control Policía Caminera</name>
            <desc>Vel 80 km/h</desc>
          </wpt>
        </gpx>
        """
        let data = Data(xml.utf8)
        let parsed = GPXService.parseGPXWaypoints(data: data)
        XCTAssertEqual(parsed.count, 3)
        XCTAssertEqual(parsed[0].kind, .fixedRadar)
        XCTAssertEqual(parsed[0].speedLimitKmh, 80)
        XCTAssertEqual(parsed[1].kind, .redLightCamera)
        XCTAssertEqual(parsed[1].speedLimitKmh, 60)
        XCTAssertEqual(parsed[2].kind, .policeControl)
        XCTAssertEqual(parsed[2].speedLimitKmh, 80)
    }

    func testCSVImportGarminLonLatAndGenericLatLon() {
        let garminCSV = """
        -58.4789,-34.5528,"Radar Saavedra @80","Fotomulta fija"
        -58.5086,-34.5881,"Radar Devoto 80 km/h","Acceso"
        """
        let parsed = GPXService.parseCSVRadars(text: garminCSV)
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0].latitude, -34.5528, accuracy: 0.0001)
        XCTAssertEqual(parsed[0].longitude, -58.4789, accuracy: 0.0001)
        XCTAssertEqual(parsed[0].speedLimitKmh, 80)

        let headerCSV = """
        X,Y,TYPE,SPEED,DIRTYPE,DIRECTION,NAME
        -68.8439,-32.9126,1,100,0,0,Acceso Sur Mendoza
        """
        let parsedHeader = GPXService.parseCSVRadars(text: headerCSV)
        XCTAssertEqual(parsedHeader.count, 1)
        XCTAssertEqual(parsedHeader[0].latitude, -32.9126, accuracy: 0.0001)
        XCTAssertEqual(parsedHeader[0].speedLimitKmh, 100)
        XCTAssertEqual(parsedHeader[0].name, "Acceso Sur Mendoza")
    }

    func testExportGPXContainsTrackpoints() {
        let pts = [
            TrackPoint(lat: -34.60, lon: -58.38, altitude: 20, speedKmh: 60, course: 0, horizontalAccuracy: 5, timestamp: Date()),
            TrackPoint(lat: -34.61, lon: -58.39, altitude: 22, speedKmh: 65, course: 210, horizontalAccuracy: 5, timestamp: Date().addingTimeInterval(60))
        ]
        let route = RideRoute.build(name: "Prueba Hima", points: pts, distanceMeters: 1500, movingDurationSeconds: 60, maxSpeedKmh: 65, avgSpeedKmh: 62, elevationGainMeters: 2)
        let gpx = GPXService.exportRouteToGPX(route: route)
        XCTAssertTrue(gpx.contains("<name>Prueba Hima</name>"))
        XCTAssertTrue(gpx.contains("<trkpt lat=\"-34.600000\" lon=\"-58.380000\">"))
        XCTAssertTrue(gpx.contains("</gpx>"))
    }

    func testGPXTrackImportForAdventureFollow() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1">
          <trk>
            <name>Sierras de Minas Off-Road</name>
            <trkseg>
              <trkpt lat="-34.3842" lon="-55.2421"><ele>185</ele></trkpt>
              <trkpt lat="-34.3510" lon="-55.1200"><ele>240</ele></trkpt>
              <trkpt lat="-34.3258" lon="-54.9912"><ele>295</ele></trkpt>
            </trkseg>
          </trk>
        </gpx>
        """
        let track = GPXService.parseGPXTrack(data: Data(xml.utf8))
        XCTAssertNotNil(track)
        XCTAssertEqual(track?.name, "Sierras de Minas Off-Road")
        XCTAssertEqual(track?.coordinates.count, 3)
    }

    func testGarageFuelSummaryCalculation() {
        let logs = [
            FuelLogEntry(odometerKm: 4000, liters: 10),
            FuelLogEntry(odometerKm: 4300, liters: 12, priceTotal: 900)
        ]
        let summary = GarageStats.computeFuelSummary(entries: logs)
        XCTAssertEqual(summary.averageKmPerLiter, 25.0, accuracy: 0.1)
        XCTAssertEqual(summary.estimatedRangeKm, 425.0, accuracy: 1.0)
        XCTAssertEqual(summary.costPerKm, 3.0, accuracy: 0.05)
    }

    func testFuelFullToFullWithPartialFillUp() {
        let firstFull = FuelLogEntry(odometerKm: 4000, liters: 10, priceTotal: 785, isFullTank: true)
        let partial = FuelLogEntry(odometerKm: 4150, liters: 5, priceTotal: 392.5, isFullTank: false)
        let secondFull = FuelLogEntry(odometerKm: 4350, liters: 9, priceTotal: 706.5, isFullTank: true)
        let logs = [firstFull, partial, secondFull]

        XCTAssertNil(GarageStats.kmPerLiter(for: firstFull, in: logs))
        XCTAssertNil(GarageStats.kmPerLiter(for: partial, in: logs))
        XCTAssertEqual(GarageStats.kmPerLiter(for: secondFull, in: logs) ?? 0, 25.0, accuracy: 0.05)

        let summary = GarageStats.computeFuelSummary(entries: logs)
        XCTAssertEqual(summary.averageKmPerLiter, 25.0, accuracy: 0.05)
        XCTAssertEqual(summary.estimatedRangeKm, 425.0, accuracy: 1.0)
        XCTAssertEqual(summary.costPerKm, (392.5 + 706.5) / 350.0, accuracy: 0.05)
    }

    func testIGOCSVDirTypeZeroProducesNilDirection() {
        let bomCSV = "\u{FEFF}X,Y,TYPE,SPEED,DIRTYPE,DIRECTION,NAME\n-56.1645,-34.9011,1,60,0,0,Radar Omni\n-56.1600,-34.9000,1,75,1,90,Radar Este"
        let parsed = GPXService.parseCSVRadars(text: bomCSV)
        XCTAssertEqual(parsed.count, 2)
        XCTAssertNil(parsed[0].directionDegrees)
        XCTAssertEqual(parsed[0].speedLimitKmh, 60)
        XCTAssertEqual(parsed[1].directionDegrees, 90)
        XCTAssertEqual(parsed[1].speedLimitKmh, 75)
    }

    func testDuplicateDetectionPreservesOppositeDirectionAndDifferentKind() {
        let existingNorth = SpeedCamera(
            name: "Radar Norte",
            kind: .fixedRadar,
            source: .samplePack,
            latitude: -34.90000,
            longitude: -56.16000,
            speedLimitKmh: 60,
            directionDegrees: 0
        )
        // ~10m north with opposite direction (180°) -> NOT duplicate
        XCTAssertFalse(GPXService.isDuplicate(
            lat: -34.89991,
            lon: -56.16000,
            externalID: nil,
            existing: [existingNorth],
            kind: .fixedRadar,
            directionDegrees: 180
        ))
        // ~10m north with different kind (.speedBump) -> NOT duplicate
        XCTAssertFalse(GPXService.isDuplicate(
            lat: -34.89991,
            lon: -56.16000,
            externalID: nil,
            existing: [existingNorth],
            kind: .speedBump,
            directionDegrees: 0
        ))
        // ~10m north with same kind and direction -> IS duplicate
        XCTAssertTrue(GPXService.isDuplicate(
            lat: -34.89991,
            lon: -56.16000,
            externalID: nil,
            existing: [existingNorth],
            kind: .fixedRadar,
            directionDegrees: 10
        ))
    }
}
