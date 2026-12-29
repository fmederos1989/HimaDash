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
}
