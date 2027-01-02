import XCTest
import CoreLocation
@testable import HimaDash

final class NewFeaturesTests: XCTestCase {

    func testMaintenanceItemCustomIntervalsOverdueAndDueSoon() {
        let now = Date(timeIntervalSince1970: 1_767_000_000)
        let inTenDays = Calendar.current.date(byAdding: .day, value: 10, to: now)
        let fiveDaysAgo = Calendar.current.date(byAdding: .day, value: -5, to: now)

        let chain = MaintenanceItem(
            title: "Lubricar cadena",
            category: .chain,
            intervalKm: 600,
            reminderLeadKm: 100,
            lastDoneKm: 4000
        )
        XCTAssertEqual(chain.nextDueKm() ?? -1, 4600, accuracy: 0.01)
        XCTAssertFalse(chain.isDueSoon(currentOdo: 4400, now: now))
        XCTAssertTrue(chain.isDueSoon(currentOdo: 4520, now: now))
        XCTAssertFalse(chain.isOverdue(currentOdo: 4520, now: now))
        XCTAssertTrue(chain.isOverdue(currentOdo: 4600, now: now))

        let soa = MaintenanceItem(
            title: "SOA",
            category: .documents,
            intervalKm: 0,
            intervalMonths: 12,
            reminderLeadDays: 15,
            lastDoneKm: 4000,
            dueDate: inTenDays
        )
        XCTAssertNil(soa.nextDueKm())
        XCTAssertTrue(soa.isDueSoon(currentOdo: 4200, now: now))
        XCTAssertFalse(soa.isOverdue(currentOdo: 4200, now: now))

        soa.dueDate = fiveDaysAgo
        XCTAssertTrue(soa.isOverdue(currentOdo: 4200, now: now))
    }

    func testTankRangeStatusComputesRemainingRangeWithPartialsAndBaseline() {
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)

        // Without any full tank baseline
        let partialOnly = FuelLogEntry(date: baseDate, odometerKm: 5000, liters: 5, priceTotal: 400, isFullTank: false)
        let noBase = GarageStats.remainingTankStatus(currentOdometerKm: 5100, entries: [partialOnly])
        XCTAssertFalse(noBase.hasFuelBaseline)
        XCTAssertEqual(noBase.estimatedRemainingLiters, 17.0, accuracy: 0.01)

        // Full -> 200 km -> Full (10 L => 20 km/L, 17 L tank => 340 km range)
        let full1 = FuelLogEntry(date: baseDate, odometerKm: 5000, liters: 12, priceTotal: 940, isFullTank: true)
        let full2 = FuelLogEntry(date: baseDate.addingTimeInterval(86_400), odometerKm: 5200, liters: 10, priceTotal: 785, isFullTank: true)
        // Ride 100 km after full2 (consumes 5 L -> 12 L left -> 240 km remaining)
        let status1 = GarageStats.remainingTankStatus(currentOdometerKm: 5300, entries: [full1, full2])
        XCTAssertTrue(status1.hasFuelBaseline)
        XCTAssertEqual(status1.averageKmPerLiter, 20.0, accuracy: 0.01)
        XCTAssertEqual(status1.estimatedRemainingLiters, 12.0, accuracy: 0.05)
        XCTAssertEqual(status1.estimatedRemainingKm, 240.0, accuracy: 1.0)

        // Add 2 L partial top-up after full2 (12 + 2 = 14 L -> 280 km remaining)
        let partialAfter = FuelLogEntry(date: baseDate.addingTimeInterval(120_000), odometerKm: 5280, liters: 2, priceTotal: 157, isFullTank: false)
        let status2 = GarageStats.remainingTankStatus(currentOdometerKm: 5300, entries: [full1, full2, partialAfter])
        XCTAssertEqual(status2.estimatedRemainingLiters, 14.0, accuracy: 0.05)
        XCTAssertEqual(status2.estimatedRemainingKm, 280.0, accuracy: 1.0)
    }

    func testUruguayTollMatcherFindsInterbalneariaAndRuta1TollsAndApproachingDirection() {
        XCTAssertEqual(UruguayTollCatalog.allBooths.count, 15)

        // Interbalnearia Eastbound crossing Pando then Solís
        let ibRoute = [
            CLLocationCoordinate2D(latitude: -34.7658, longitude: -56.0000),
            CLLocationCoordinate2D(latitude: -34.7658, longitude: -55.8705), // Pando
            CLLocationCoordinate2D(latitude: -34.7867, longitude: -55.3983), // Solís
            CLLocationCoordinate2D(latitude: -34.8000, longitude: -55.2000)
        ]
        let ibTolls = UruguayTollMatcher.tollsAlongRoute(ibRoute)
        XCTAssertEqual(ibTolls.map(\.id), ["mtop-pando", "mtop-solis"])

        // Ruta 1 approaching Barra Santa Lucía heading West (~270°)
        let bsl = UruguayTollCatalog.allBooths.first(where: { $0.id == "mtop-barra-santa-lucia" })!
        let originBefore = GeoMath.offsetCoordinate(from: bsl.coordinate, distanceMeters: 500, bearingDegrees: 90)
        let approaching = UruguayTollMatcher.approachingToll(from: originBefore, courseDegrees: 270)
        XCTAssertNotNil(approaching)
        XCTAssertEqual(approaching?.booth.id, "mtop-barra-santa-lucia")
        XCTAssertEqual(approaching?.distanceMeters ?? 0, 500, accuracy: 15)

        // Heading away East (~90°) must NOT alert
        let headingAway = UruguayTollMatcher.approachingToll(from: originBefore, courseDegrees: 90)
        XCTAssertNil(headingAway)
    }

    func testLeanAngleEstimatorCalibrationClampingAndLowSpeedGuard() {
        var est = LeanAngleEstimator()
        let tenDegRad = 10.0 * .pi / 180.0
        est.calibrateZero(rawRollRadians: tenDegRad)
        XCTAssertEqual(est.currentLeanDegrees, 0, accuracy: 0.01)

        // Low speed (<8 km/h) never records peaks
        let fortyDegRad = 40.0 * .pi / 180.0
        est.ingest(rollRadians: fortyDegRad, totalGForce: 2.0, speedKmh: 2.0)
        XCTAssertEqual(est.maxRightLeanDegrees, 0, accuracy: 0.01)
        XCTAssertEqual(est.maxGForce, 1.0, accuracy: 0.01)

        // Extreme angle clamped to 65° and peaks recorded at speed
        let hugeRad = 110.0 * .pi / 180.0
        for _ in 0..<20 {
            est.ingest(rollRadians: hugeRad, totalGForce: 1.8, speedKmh: 60.0)
        }
        XCTAssertLessThanOrEqual(est.maxRightLeanDegrees, 65.01)
        XCTAssertGreaterThan(est.maxRightLeanDegrees, 55.0)
        XCTAssertEqual(est.maxGForce, 1.8, accuracy: 0.05)

        // Negative lean recorded on left peak
        let negRad = -25.0 * .pi / 180.0
        for _ in 0..<25 {
            est.ingest(rollRadians: negRad, totalGForce: 1.3, speedKmh: 50.0)
        }
        XCTAssertGreaterThan(est.maxLeftLeanDegrees, 25.0)

        est.resetSessionPeaks()
        XCTAssertEqual(est.maxLeftLeanDegrees, 0)
        XCTAssertEqual(est.maxRightLeanDegrees, 0)
        XCTAssertEqual(est.maxGForce, 1.0)
    }

    @MainActor
    func testRouteRecorderAutoCheckpointSaveRecoverAndDiscard() {
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("himadash-test-checkpoint-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let recorder = RouteRecorderService(checkpointURL: tmpURL)
        recorder.autoRecordEnabled = false
        recorder.peakTelemetryProvider = { (18.5, 22.0, 1.45) }
        recorder.startRecording(terrain: .ripio)

        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        let p0 = CLLocation(coordinate: CLLocationCoordinate2D(latitude: -34.9000, longitude: -56.1600), altitude: 20, horizontalAccuracy: 5, verticalAccuracy: 5, course: 0, speed: 12, timestamp: t0)
        let p1 = CLLocation(coordinate: GeoMath.offsetCoordinate(from: p0.coordinate, distanceMeters: 80, bearingDegrees: 0), altitude: 25, horizontalAccuracy: 5, verticalAccuracy: 5, course: 0, speed: 12, timestamp: t0.addingTimeInterval(6))
        recorder.ingestLocation(p0)
        recorder.ingestLocation(p1)
        recorder.saveCheckpointNow()
        XCTAssertTrue(FileManager.default.fileExists(atPath: tmpURL.path))

        // Simulate fresh app launch after crash
        let recoveredRecorder = RouteRecorderService(checkpointURL: tmpURL)
        recoveredRecorder.checkForInterruptedRecording()
        XCTAssertNotNil(recoveredRecorder.pendingRecoveredCheckpoint)
        XCTAssertEqual(recoveredRecorder.pendingRecoveredCheckpoint?.points.count, 2)
        XCTAssertEqual(recoveredRecorder.pendingRecoveredCheckpoint?.maxRightLeanDegrees ?? 0, 22.0, accuracy: 0.01)

        // Save recovered route clears checkpoint file
        let saved = recoveredRecorder.saveRecoveredCheckpoint(name: "Ripio Recuperado")
        XCTAssertNotNil(saved)
        XCTAssertEqual(saved?.maxLeftLeanDegrees ?? 0, 18.5, accuracy: 0.01)
        XCTAssertEqual(saved?.maxGForce ?? 0, 1.45, accuracy: 0.01)
        XCTAssertNil(recoveredRecorder.pendingRecoveredCheckpoint)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmpURL.path))

        // Discard also clears file
        recorder.saveCheckpointNow()
        recoveredRecorder.checkForInterruptedRecording()
        XCTAssertNotNil(recoveredRecorder.pendingRecoveredCheckpoint)
        recoveredRecorder.discardRecoveredCheckpoint()
        XCTAssertNil(recoveredRecorder.pendingRecoveredCheckpoint)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tmpURL.path))
    }

    func testBackupServiceEncodeDecodeRoundTrip() throws {
        let now = Date(timeIntervalSince1970: 1_767_000_000)
        let itemID = UUID()
        let backup = HimaDashBackup(
            schemaVersion: HimaDashBackup.currentSchemaVersion,
            exportedAt: now,
            odometerKm: 5432.5,
            fuelPricePerLiter: 79.2,
            maintenanceItems: [
                .init(
                    id: itemID,
                    title: "Cambio de aceite",
                    categoryRaw: MaintenanceCategory.oil.rawValue,
                    intervalKm: 5000,
                    intervalMonths: 12,
                    reminderLeadKm: 300,
                    reminderLeadDays: 20,
                    lastDoneKm: 4000,
                    lastDoneDate: now,
                    dueDate: nil,
                    notes: "Motul 5100"
                )
            ],
            maintenanceRecords: [
                .init(
                    id: UUID(),
                    maintenanceItemID: itemID,
                    itemTitle: "Cambio de aceite",
                    categoryRaw: MaintenanceCategory.oil.rawValue,
                    performedAt: now,
                    odometerKm: 4000,
                    cost: 2800,
                    workshopName: "Service RE",
                    notes: "Incluyó filtro"
                )
            ],
            fuelLogs: [
                .init(id: UUID(), date: now, odometerKm: 5400, liters: 11.2, priceTotal: 887, pricePerLiter: 79.2, stationName: "ANCAP 95", isFullTank: true)
            ],
            favorites: [
                .init(id: UUID(), name: "Casa", iconName: "house.fill", latitude: -34.9011, longitude: -56.1645, createdAt: now)
            ],
            cameras: [
                .init(id: UUID(), externalID: "osm-1", name: "Radar Av. Italia", kindRaw: CameraKind.fixedRadar.rawValue, sourceRaw: CameraSource.userReport.rawValue, latitude: -34.892, longitude: -56.1229, speedLimitKmh: 60, directionDegrees: 90, notes: "Al este", createdAt: now, isEnabled: true)
            ],
            routes: [
                .init(id: UUID(), name: "Minas", notes: "Balasto", terrainTagRaw: TerrainTag.ripio.rawValue, startedAt: now, endedAt: now.addingTimeInterval(3600), distanceMeters: 12000, movingDurationSeconds: 1800, maxSpeedKmh: 95, avgSpeedKmh: 60, elevationGainMeters: 240, minLat: -34.9, maxLat: -34.3, minLon: -56.1, maxLon: -55.2, pointCount: 2, trackData: Data([1, 2, 3]), previewData: Data([4, 5]), colorHex: "#D4A373", maxLeftLeanDegrees: 21, maxRightLeanDegrees: 24, maxGForce: 1.5)
            ]
        )

        let encoded = try BackupService.encodeBackup(backup)
        let decoded = try BackupService.decodeBackup(from: encoded)
        XCTAssertEqual(decoded.schemaVersion, 1)
        XCTAssertEqual(decoded.odometerKm, 5432.5, accuracy: 0.01)
        XCTAssertEqual(decoded.fuelPricePerLiter, 79.2, accuracy: 0.01)
        XCTAssertEqual(decoded.maintenanceItems.first?.intervalMonths, 12)
        XCTAssertEqual(decoded.maintenanceRecords.first?.cost, 2800)
        XCTAssertEqual(decoded.routes.first?.maxRightLeanDegrees, 24)
        XCTAssertEqual(decoded.routes.first?.trackData, Data([1, 2, 3]))
    }

    func testMapDisplayThemeDaylightLogic() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let noon = cal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 12, minute: 0))!
        let night = cal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 23, minute: 0))!

        XCTAssertFalse(MapDisplayTheme.dark.isDaylightActive(at: noon, calendar: cal))
        XCTAssertTrue(MapDisplayTheme.daySun.isDaylightActive(at: night, calendar: cal))
        XCTAssertTrue(MapDisplayTheme.auto.isDaylightActive(at: noon, calendar: cal))
        XCTAssertFalse(MapDisplayTheme.auto.isDaylightActive(at: night, calendar: cal))
        XCTAssertEqual(MapDisplayTheme.dark.next, .daySun)
        XCTAssertEqual(MapDisplayTheme.daySun.next, .auto)
        XCTAssertEqual(MapDisplayTheme.auto.next, .dark)
    }

    func testMTOPGeoJSONParsing() throws {
        let json = """
        {
          "type": "FeatureCollection",
          "features": [
            {
              "type": "Feature",
              "id": "radares_rutas.1",
              "geometry": { "type": "Point", "coordinates": [-56.2527, -34.8641] },
              "properties": { "ruta": 0, "progresiva": "5K845", "gestion": "MTOP", "descrip": "Santin Carlos Rossi" }
            },
            {
              "type": "Feature",
              "id": "radares_rutas.111",
              "geometry": { "type": "Point", "coordinates": [-56.0005, -34.8263] },
              "properties": { "ruta": "200", "progresiva": "22K079/21K826", "gestion": "MTOP", "descrip": "Almenara" }
            },
            {
              "type": "Feature",
              "id": "radares_rutas.bad",
              "geometry": { "type": "Point", "coordinates": [-58.45, -34.60] },
              "properties": { "ruta": 9, "progresiva": "10K000", "gestion": "MTOP", "descrip": "Fuera" }
            },
            {
              "type": "Feature",
              "id": "radares_rutas.15",
              "geometry": { "type": "Point", "coordinates": [-54.3146, -34.4923] },
              "properties": { "ruta": 15, "progresiva": "27K482", "gestion": "MTOP", "descrip": "Rocha S" }
            },
            {
              "type": "Feature",
              "id": "radares_rutas.invalid",
              "geometry": { "type": "Point", "coordinates": [0, 0] },
              "properties": { "ruta": 1, "progresiva": "1K000", "gestion": "MTOP", "descrip": "Invalido" }
            }
          ]
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let parsed = try UruguayOfficialRadarService.parseMTOPGeoJSON(data)
        // Note: parseMTOPGeoJSON uses Uruguay bbox -35.2...-29.9, -58.6...-53.0 (invalid 0,0 skipped)
        XCTAssertEqual(parsed.count, 4)
        XCTAssertEqual(parsed[0].externalID, "mtop-radares_rutas.1")
        XCTAssertTrue(parsed[0].name.hasPrefix("Accesos MVD km 5.8"))
        XCTAssertEqual(parsed[0].source, .officialUY)
        XCTAssertTrue(parsed[1].name.hasPrefix("Ruta IB km 22.1"))
        XCTAssertEqual(parsed[1].latitude, -34.8263, accuracy: 0.0001)
        XCTAssertEqual(parsed[1].longitude, -56.0005, accuracy: 0.0001)
        XCTAssertTrue(parsed[3].name.hasPrefix("Ruta 15 km 27.5"))
    }

    func testMontevideoKMLParsing() throws {
        let kml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <kml xmlns="http://www.opengis.net/kml/2.2">
          <Document>
            <Placemark>
              <name>Av. Italia y Mataojo</name>
              <description><![CDATA[<b>Máx. 75 km/h</b>]]></description>
              <Point><coordinates>-56.10740,-34.88910,0</coordinates></Point>
            </Placemark>
            <Placemark>
              <name>Bv. Artigas y Rivera</name>
              <description>Control luz roja y velocidad 45 km/h</description>
              <Point><coordinates>-56.16520,-34.90160,0</coordinates></Point>
            </Placemark>
            <Placemark>
              <name>Tramo portátil Rambla</name>
              <LineString><coordinates>-56.16,-34.91,0 -56.15,-34.92,0</coordinates></LineString>
            </Placemark>
          </Document>
        </kml>
        """
        let data = try XCTUnwrap(kml.data(using: .utf8))
        let parsed = UruguayOfficialRadarService.parseMontevideoKML(data)
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0].kind, .fixedRadar)
        XCTAssertEqual(parsed[0].speedLimitKmh, 75)
        XCTAssertEqual(parsed[0].source, .officialUY)
        XCTAssertEqual(parsed[1].kind, .redLightCamera)
        XCTAssertEqual(parsed[1].speedLimitKmh, 45)
    }

    func testOverpassUruguayBoundaryCheck() {
        XCTAssertTrue(OverpassRadarService.isInsideUruguay(lat: -34.9011, lon: -56.1645)) // Montevideo
        XCTAssertTrue(OverpassRadarService.isInsideUruguay(lat: -34.4626, lon: -57.8400)) // Colonia
        XCTAssertTrue(OverpassRadarService.isInsideUruguay(lat: -30.4000, lon: -56.4667)) // Artigas
        XCTAssertTrue(OverpassRadarService.isInsideUruguay(lat: -34.9600, lon: -54.9400)) // Punta del Este
        XCTAssertTrue(OverpassRadarService.isInsideUruguay(lat: -33.6900, lon: -53.4600)) // Chuy
        XCTAssertFalse(OverpassRadarService.isInsideUruguay(lat: -34.5420, lon: -58.4489)) // Buenos Aires
        XCTAssertFalse(OverpassRadarService.isInsideUruguay(lat: -34.4870, lon: -58.4857)) // Olivos AR
    }

    func testGPXDirectionExtractionAndCrossSourceDuplicateMerge() {
        XCTAssertEqual(GPXService.extractDirection(from: "OSM • dir:255"), 255)
        XCTAssertEqual(GPXService.extractDirection(from: "Control rumbo=90 este"), 90)
        XCTAssertNil(GPXService.extractDirection(from: "Sin dato de rumbo"))

        let existing = SpeedCamera(
            name: "Radar Fijo (OSM)",
            kind: .fixedRadar,
            source: .osm,
            latitude: -34.8920,
            longitude: -56.1229,
            speedLimitKmh: nil,
            directionDegrees: 265
        )
        let match = GPXService.findDuplicate(
            lat: -34.89205,
            lon: -56.12295,
            externalID: "im-mvd-test",
            existing: [existing],
            thresholdMeters: 60.0,
            kind: .redLightCamera,
            directionDegrees: nil,
            allowCrossEnforcementMerge: true
        )
        XCTAssertNotNil(match)
        XCTAssertEqual(match?.id, existing.id)

        let opposite = GPXService.findDuplicate(
            lat: -34.89205,
            lon: -56.12295,
            externalID: nil,
            existing: [existing],
            thresholdMeters: 60.0,
            kind: .redLightCamera,
            directionDegrees: 85,
            allowCrossEnforcementMerge: true
        )
        XCTAssertNil(opposite)
    }

    // MARK: - Voice Boost, Normalization, Turn Prompts & Landscape Lean

    func testVoiceSoftLimitedGainAmplifiesAndClamps() {
        let linear = VoiceAlertService.applySoftLimitedGain(sample: 0.1, gain: 3.95)
        XCTAssertEqual(linear, 0.395, accuracy: 0.001)

        let limitedPos = VoiceAlertService.applySoftLimitedGain(sample: 0.6, gain: 3.95)
        XCTAssertGreaterThan(limitedPos, 0.78)
        XCTAssertLessThan(limitedPos, 0.99)

        let limitedNeg = VoiceAlertService.applySoftLimitedGain(sample: -0.6, gain: 3.95)
        XCTAssertEqual(limitedNeg, -limitedPos, accuracy: 0.0001)

        XCTAssertEqual(VoiceAlertService.applySoftLimitedGain(sample: .nan, gain: 3.95), 0)
        XCTAssertEqual(VoiceAlertService.applySoftLimitedGain(sample: .infinity, gain: 3.95), 0)
        XCTAssertEqual(VoiceAlertService.applySoftLimitedGain(sample: 0.5, gain: -1.0), 0)
    }

    func testVoiceNormalizationUruguayAbbreviationsAndRioplatense() {
        XCTAssertEqual(
            VoiceAlertService.normalizeTextForSpeech("Rbla. República de México y Cno. Maldonado"),
            "Rambla República de México y Camino Maldonado"
        )
        XCTAssertEqual(
            VoiceAlertService.normalizeTextForSpeech("Pte. Berro e Ing. Monteverde"),
            "Presidente Berro e Ingeniero Monteverde"
        )
        XCTAssertEqual(
            VoiceAlertService.normalizeTextForSpeech("Llegada en 15 min, faltan 1.2 km"),
            "Llegada en 15 minutos, faltan 1 coma 2 kilómetros"
        )
        XCTAssertEqual(
            VoiceAlertService.normalizeTextForSpeech("Duración 1 h 20 min y luego 850 m"),
            "Duración 1 hora y 20 minutos y luego 850 metros"
        )
        XCTAssertEqual(
            VoiceAlertService.normalizeTextForSpeech("Gire a la derecha en Av. Italia"),
            "Doblá a la derecha en Avenida Italia"
        )
        XCTAssertEqual(
            VoiceAlertService.normalizeTextForSpeech("Continúe recto y manténgase a la izquierda"),
            "Seguí recto y mantenete a la izquierda"
        )
    }

    func testVoiceFormatSpokenDuration() {
        XCTAssertEqual(VoiceAlertService.formatSpokenDuration(45), "1 minuto")
        XCTAssertEqual(VoiceAlertService.formatSpokenDuration(900), "15 minutos")
        XCTAssertEqual(VoiceAlertService.formatSpokenDuration(4500), "1 hora y 15 minutos")
        XCTAssertEqual(VoiceAlertService.formatSpokenDuration(7200), "2 horas")
    }

    func testNavigationSpokenTurnPromptAndChaining() {
        XCTAssertEqual(
            NavigationEngine.buildSpokenTurnPrompt(
                phase: .now,
                distanceMeters: 25,
                instruction: "Llegada a destino",
                maneuver: .arrive
            ),
            "Tu destino está acá adelante."
        )
        XCTAssertEqual(
            NavigationEngine.buildSpokenTurnPrompt(
                phase: .advance,
                distanceMeters: 310,
                instruction: "Gire a la derecha en Av. Italia",
                maneuver: .turnRight
            ),
            "En 300 metros, doblá a la derecha en Avenida Italia."
        )
        XCTAssertEqual(
            NavigationEngine.buildSpokenTurnPrompt(
                phase: .close,
                distanceMeters: 150,
                instruction: "Gire a la izquierda en Bv. Artigas",
                maneuver: .turnLeft,
                nextInstruction: "Gire a la derecha en Rbla. Sur",
                nextStepDistanceMeters: 80
            ),
            "En 150 metros, doblá a la izquierda en Bulevar Artigas, y luego doblá a la derecha en Rambla Sur."
        )
        XCTAssertNil(
            NavigationEngine.buildSpokenTurnPrompt(
                phase: .now,
                distanceMeters: 30,
                instruction: "Continuá por la ruta",
                maneuver: .straight
            )
        )
    }

    func testLeanAngleOrientationAdjustedBankRadians() {
        let portraitDeg = LeanAngleEstimator.orientationAdjustedBankRadians(
            gravityX: 0.0,
            gravityY: -0.9,
            gravityZ: -0.4,
            orientation: .portrait
        ) * 180.0 / .pi
        XCTAssertEqual(portraitDeg, 0.0, accuracy: 0.5)

        let landscapeLeftUprightDeg = LeanAngleEstimator.orientationAdjustedBankRadians(
            gravityX: -0.9,
            gravityY: 0.0,
            gravityZ: -0.4,
            orientation: .landscapeLeft
        ) * 180.0 / .pi
        XCTAssertEqual(landscapeLeftUprightDeg, 0.0, accuracy: 0.5)

        let landscapeRightUprightDeg = LeanAngleEstimator.orientationAdjustedBankRadians(
            gravityX: 0.9,
            gravityY: 0.0,
            gravityZ: -0.4,
            orientation: .landscapeRight
        ) * 180.0 / .pi
        XCTAssertEqual(landscapeRightUprightDeg, 0.0, accuracy: 0.5)

        let thirtyRad = 30.0 * .pi / 180.0
        let tiltedDeg = LeanAngleEstimator.orientationAdjustedBankRadians(
            gravityX: -cos(thirtyRad),
            gravityY: sin(thirtyRad),
            gravityZ: 0.0,
            orientation: .landscapeLeft
        ) * 180.0 / .pi
        XCTAssertEqual(tiltedDeg, 30.0, accuracy: 0.5)
    }

    // MARK: - Waze 3D Perspective Motorcycle Map Tests

    func testPerspective3DProjectionRoundTripAndHorizonBounds() {
        let proj = Perspective3DProjection(width: 526, height: 300)
        XCTAssertEqual(proj.riderY, 300.0 * 0.74, accuracy: 0.01)
        XCTAssertGreaterThan(proj.farClipV, 400.0)
        XCTAssertLessThan(proj.nearClipV, 0.0)

        let samples: [(Double, Double)] = [
            (263.0, 222.0),
            (120.0, 120.0),
            (420.0, 250.0),
            (50.0, 65.0)
        ]
        for (sx, sy) in samples {
            guard let world = proj.screenToWorld(x: sx, y: sy) else {
                XCTFail("screenToWorld returned nil for (\(sx), \(sy))")
                continue
            }
            guard let back = proj.worldToScreen(u: world.u, vAhead: world.vAhead) else {
                XCTFail("worldToScreen returned nil for (\(world.u), \(world.vAhead))")
                continue
            }
            XCTAssertEqual(back.x, sx, accuracy: 0.01)
            XCTAssertEqual(back.y, sy, accuracy: 0.01)
        }

        let roundProj = Perspective3DProjection(width: 480, height: 480)
        XCTAssertGreaterThan(roundProj.farClipV, 300.0)
        if let w = roundProj.screenToWorld(x: 240, y: 240),
           let b = roundProj.worldToScreen(u: w.u, vAhead: w.vAhead) {
            XCTAssertEqual(b.x, 240.0, accuracy: 0.01)
            XCTAssertEqual(b.y, 240.0, accuracy: 0.01)
        } else {
            XCTFail("Round 480x480 projection round-trip failed")
        }
    }

    func testWazeTileColorStylerNightAndDayBounds() {
        func luma(_ c: (r: UInt8, g: UInt8, b: UInt8)) -> Int {
            (Int(c.r) * 299 + Int(c.g) * 587 + Int(c.b) * 114) / 1000
        }

        // Land (#F2EFE9)
        let nightLand = BackgroundTileMapRenderer.transformTilePixel(r: 242, g: 239, b: 233, isDaySunMode: false)
        let dayLand = BackgroundTileMapRenderer.transformTilePixel(r: 242, g: 239, b: 233, isDaySunMode: true)
        XCTAssertLessThan(luma(nightLand), 45)
        XCTAssertGreaterThan(luma(dayLand), 220)

        // Water (#AAD3DF)
        let nightWater = BackgroundTileMapRenderer.transformTilePixel(r: 170, g: 211, b: 223, isDaySunMode: false)
        let dayWater = BackgroundTileMapRenderer.transformTilePixel(r: 170, g: 211, b: 223, isDaySunMode: true)
        XCTAssertGreaterThan(nightWater.b, nightWater.r)
        XCTAssertGreaterThan(dayWater.b, dayWater.r)

        // Park (#C8FACC)
        let nightPark = BackgroundTileMapRenderer.transformTilePixel(r: 200, g: 250, b: 204, isDaySunMode: false)
        let dayPark = BackgroundTileMapRenderer.transformTilePixel(r: 200, g: 250, b: 204, isDaySunMode: true)
        XCTAssertGreaterThanOrEqual(nightPark.g, nightPark.r)
        XCTAssertGreaterThan(dayPark.g, dayPark.r)

        // Dark street label (#303030) stays high-contrast in both themes
        let nightLabel = BackgroundTileMapRenderer.transformTilePixel(r: 48, g: 48, b: 48, isDaySunMode: false)
        let dayLabel = BackgroundTileMapRenderer.transformTilePixel(r: 48, g: 48, b: 48, isDaySunMode: true)
        XCTAssertGreaterThan(luma(nightLabel), 180)
        XCTAssertLessThan(luma(dayLabel), 50)
    }

    func testDashMapStyleConfigBackwardCompatibility() throws {
        let legacyJSON = #"{"dashSSID":"RE_TEST_123","targetFPS":4,"bitrateKbps":250}"#.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(TripperDashConfig.self, from: legacyJSON)
        XCTAssertEqual(decodedLegacy.dashMapStyle, .waze3D)

        for style in DashMapStyle.allCases {
            var cfg = TripperDashConfig()
            cfg.dashMapStyle = style
            let data = try JSONEncoder().encode(cfg)
            let roundTripped = try JSONDecoder().decode(TripperDashConfig.self, from: data)
            XCTAssertEqual(roundTripped.dashMapStyle, style)
        }
    }

    func testTripperDash3DRendererProducesNonEmptyImage() {
        let tileRenderer = BackgroundTileMapRenderer()
        let start = CLLocationCoordinate2D(latitude: -34.8925, longitude: -56.1420)
        let mid = CLLocationCoordinate2D(latitude: -34.8918, longitude: -56.1350)
        let end = CLLocationCoordinate2D(latitude: -34.8908, longitude: -56.1260)
        tileRenderer.activeRouteCoordinates = [start, mid, end]
        tileRenderer.cameraMarkers = [(coord: mid, limit: 60, colorHex: "#FF3B30", kind: .fixedRadar)]

        let size = CGSize(width: 526, height: 300)
        let mapImg = tileRenderer.renderMapFrame(
            size: size,
            center: start,
            courseDegrees: 82,
            zoom: 15,
            perspective3D: true,
            isDaySunMode: false,
            speedKmh: 72,
            isOverspeeding: true,
            animationPhase: 0.4
        )
        XCTAssertEqual(mapImg.size.width, 526, accuracy: 0.5)
        XCTAssertEqual(mapImg.size.height, 300, accuracy: 0.5)

        var state = NavigationDisplayState()
        state.isNavigating = true
        state.destinationName = "Av. Italia"
        state.currentInstruction = "Seguí por Av. Italia"
        state.maneuver = .straight
        state.distanceToNextTurnMeters = 450
        state.remainingDistanceMeters = 3200
        state.remainingTimeSeconds = 360
        state.speedLimitKmh = 60
        state.isOverspeeding = true
        state.speedKmh = 72
        state.courseDegrees = 82
        state.latitude = start.latitude
        state.longitude = start.longitude
        state.dashMapStyle = .waze3D

        let result = TripperDashRenderer().renderFrame(size: size, state: state, mapSnapshot: mapImg)
        XCTAssertEqual(result.image.size.width, 526, accuracy: 0.5)
        XCTAssertEqual(result.image.size.height, 300, accuracy: 0.5)
        XCTAssertNotNil(result.pixelBuffer)

        let dayMap = tileRenderer.renderMapFrame(
            size: size,
            center: start,
            courseDegrees: 82,
            zoom: 15,
            perspective3D: false,
            isDaySunMode: true,
            speedKmh: 50,
            isOverspeeding: false,
            animationPhase: 0.8
        )
        XCTAssertEqual(dayMap.size.width, 526, accuracy: 0.5)
        XCTAssertEqual(dayMap.size.height, 300, accuracy: 0.5)
    }

    func testGPXAndOverpassClassifyRoadHazardsAndAttentionPoints() {
        XCTAssertEqual(GPXService.classifyCameraKind(from: "Reductor de velocidad"), .speedBump)
        XCTAssertEqual(GPXService.classifyCameraKind(from: "Curva peligrosa Ruta 12"), .sharpCurve)
        XCTAssertEqual(GPXService.classifyCameraKind(from: "Cruce peligroso"), .dangerousIntersection)
        XCTAssertEqual(GPXService.classifyCameraKind(from: "Paso a nivel"), .railroadCrossing)
        XCTAssertEqual(GPXService.classifyCameraKind(from: "Paso peatonal elevado"), .raisedCrosswalk)
        XCTAssertEqual(GPXService.classifyCameraKind(from: "Puente estrecho"), .narrowBridge)
        XCTAssertEqual(GPXService.classifyCameraKind(from: "Zona urbana"), .urbanZone)
        XCTAssertEqual(GPXService.classifyCameraKind(from: "Cruce de animales"), .animalCrossing)
        XCTAssertEqual(GPXService.classifyCameraKind(from: "Peaje Pando"), .tollBooth)
        XCTAssertEqual(GPXService.classifyCameraKind(from: "Zona escolar"), .schoolZone)
        XCTAssertEqual(GPXService.classifyCameraKind(from: "ANCAP Ruta 1"), .fuel)
        XCTAssertEqual(GPXService.classifyCameraKind(from: "Radar fijo 60"), .fixedRadar)

        XCTAssertEqual(OverpassRadarService.classifyOverpassElement(tags: ["traffic_calming": "bump"]), .speedBump)
        XCTAssertEqual(OverpassRadarService.classifyOverpassElement(tags: ["traffic_calming": "table"]), .raisedCrosswalk)
        XCTAssertEqual(OverpassRadarService.classifyOverpassElement(tags: ["railway": "level_crossing"]), .railroadCrossing)
        XCTAssertEqual(OverpassRadarService.classifyOverpassElement(tags: ["barrier": "toll_booth"]), .tollBooth)
        XCTAssertEqual(OverpassRadarService.classifyOverpassElement(tags: ["bridge": "yes", "narrow": "yes"]), .narrowBridge)
        XCTAssertEqual(OverpassRadarService.classifyOverpassElement(tags: ["hazard": "curve"]), .sharpCurve)
        XCTAssertEqual(OverpassRadarService.classifyOverpassElement(tags: ["traffic_sign": "animal_crossing"]), .animalCrossing)
        XCTAssertEqual(OverpassRadarService.classifyOverpassElement(tags: ["traffic_sign": "city_limit"]), .urbanZone)
        XCTAssertEqual(OverpassRadarService.classifyOverpassElement(tags: ["traffic_sign": "school"]), .schoolZone)
        XCTAssertEqual(OverpassRadarService.classifyOverpassElement(tags: ["highway": "speed_camera"]), .fixedRadar)
    }

    func testDefaultHimalayanMaintenanceItemsStartWithoutPreloadedRecords() {
        let defaults = MaintenanceItem.defaultHimalayan450Items(currentOdoKm: 4218)
        XCTAssertEqual(defaults.count, 6)
        for item in defaults {
            XCTAssertFalse(item.hasRecordedService)
            XCTAssertEqual(item.lastDoneKm, 0, accuracy: 0.001)
            XCTAssertNil(item.dueDate)
            XCTAssertNil(item.nextDueKm())
            XCTAssertEqual(item.progressFraction(currentOdo: 1200), 0, accuracy: 0.001)
            XCTAssertFalse(item.isOverdue(currentOdo: 25000))
            XCTAssertFalse(item.isDueSoon(currentOdo: 25000))
        }
    }

    func testTripperMatchesMotoNetworkSSIDAndSubnet() {
        XCTAssertTrue(TripperDashManager.matchesMotoNetwork(localIP: "192.168.1.42", dashIP: "192.168.1.1", detectedSSID: "RE_731W_240923", configuredSSID: ""))
        XCTAssertTrue(TripperDashManager.matchesMotoNetwork(localIP: "192.168.0.10", dashIP: "192.168.1.1", detectedSSID: "MyMotoNet", configuredSSID: "mymotonet"))
        XCTAssertFalse(TripperDashManager.matchesMotoNetwork(localIP: "192.168.1.42", dashIP: "192.168.1.1", detectedSSID: "MiCasaWiFi", configuredSSID: "RE_731W_240923"))
        XCTAssertTrue(TripperDashManager.matchesMotoNetwork(localIP: "192.168.1.42", dashIP: "192.168.1.1", detectedSSID: nil, configuredSSID: ""))
        XCTAssertFalse(TripperDashManager.matchesMotoNetwork(localIP: "10.0.0.5", dashIP: "192.168.1.1", detectedSSID: nil, configuredSSID: ""))
    }

    func testTripperDashConfigAutoSaveParkingBackwardCompatibility() throws {
        let legacyJSON = #"{"dashSSID":"RE_OLD","targetFPS":4}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(TripperDashConfig.self, from: legacyJSON)
        XCTAssertTrue(decoded.autoSaveParkingOnDisconnect)

        var cfg = TripperDashConfig()
        cfg.autoSaveParkingOnDisconnect = false
        let roundTrip = try JSONDecoder().decode(TripperDashConfig.self, from: try JSONEncoder().encode(cfg))
        XCTAssertFalse(roundTrip.autoSaveParkingOnDisconnect)
    }

    func testRouteFuelAdvisorDetectsShortfallAndFiltersOnRouteStops() {
        XCTAssertTrue(RouteFuelAdvisor.needsFuelForRoute(remainingRangeKm: 120, routeDistanceMeters: 110_000, hasFuelBaseline: true))
        XCTAssertFalse(RouteFuelAdvisor.needsFuelForRoute(remainingRangeKm: 200, routeDistanceMeters: 110_000, hasFuelBaseline: true))
        XCTAssertFalse(RouteFuelAdvisor.needsFuelForRoute(remainingRangeKm: 20, routeDistanceMeters: 110_000, hasFuelBaseline: false))

        let start = CLLocationCoordinate2D(latitude: -34.9000, longitude: -56.1600)
        let mid = GeoMath.offsetCoordinate(from: start, distanceMeters: 5000, bearingDegrees: 90)
        let end = GeoMath.offsetCoordinate(from: start, distanceMeters: 10_000, bearingDegrees: 90)
        let stopOnRoute = GeoMath.offsetCoordinate(from: start, distanceMeters: 4000, bearingDegrees: 90)
        let stopFarOff = GeoMath.offsetCoordinate(from: mid, distanceMeters: 4000, bearingDegrees: 0)
        let stopLater = GeoMath.offsetCoordinate(from: start, distanceMeters: 7000, bearingDegrees: 90)

        let selected = RouteFuelAdvisor.selectFuelStopsAlongRoute(
            candidates: [
                ("ANCAP Lejos", stopLater),
                ("ANCAP Ruta", stopOnRoute),
                ("ANCAP Desvío", stopFarOff)
            ],
            routeCoordinates: [start, mid, end],
            riderCoordinate: start
        )
        XCTAssertEqual(selected.count, 2)
        XCTAssertEqual(selected[0].name, "ANCAP Ruta")
        XCTAssertEqual(selected[1].name, "ANCAP Lejos")
    }

    func testWeatherCrosswindAndCheckpointSampling() {
        XCTAssertEqual(WeatherService.computeCrosswindKmh(windSpeedKmh: 40, windDirectionDegrees: 90, roadBearingDegrees: 0), 40, accuracy: 0.2)
        XCTAssertEqual(WeatherService.computeCrosswindKmh(windSpeedKmh: 40, windDirectionDegrees: 180, roadBearingDegrees: 0), 0, accuracy: 0.2)

        let origin = CLLocationCoordinate2D(latitude: -34.9000, longitude: -56.1600)
        let farEnd = GeoMath.offsetCoordinate(from: origin, distanceMeters: 100_000, bearingDegrees: 90)
        let now = Date(timeIntervalSince1970: 1_767_360_000)
        let samples = WeatherService.sampleRouteCheckpoints(coords: [origin, farEnd], totalDurationSeconds: 5400, departureDate: now)
        XCTAssertEqual(samples.count, 4)
        XCTAssertEqual(samples.last?.label, "Destino")
        XCTAssertGreaterThan(samples[1].eta, samples[0].eta)
    }

    func testCurvinessScorerDistinguishesStraightVsCurvyPolyline() {
        let start = CLLocationCoordinate2D(latitude: -34.5000, longitude: -55.2000)
        var straight: [CLLocationCoordinate2D] = [start]
        var curvy: [CLLocationCoordinate2D] = [start]
        for i in 1...12 {
            straight.append(GeoMath.offsetCoordinate(from: straight[i - 1], distanceMeters: 180, bearingDegrees: 0))
            let bearing: Double = (i % 2 == 0) ? 55 : -55
            curvy.append(GeoMath.offsetCoordinate(from: curvy[i - 1], distanceMeters: 180, bearingDegrees: bearing))
        }
        let straightMetrics = GeoMath.computeCurviness(along: straight)
        let curvyMetrics = GeoMath.computeCurviness(along: curvy)
        XCTAssertFalse(straightMetrics.isCurvy)
        XCTAssertTrue(curvyMetrics.isCurvy)
        XCTAssertGreaterThan(curvyMetrics.degreesPerKm, straightMetrics.degreesPerKm + 100)
    }

    func testRideRouteTrimDropsStartAndEndAndRecomputesStats() {
        let baseDate = Date(timeIntervalSince1970: 1_767_360_000)
        var points: [TrackPoint] = []
        let start = CLLocationCoordinate2D(latitude: -34.9000, longitude: -56.1600)
        for i in 0...20 {
            let coord = GeoMath.offsetCoordinate(from: start, distanceMeters: Double(i * 100), bearingDegrees: 0)
            points.append(
                TrackPoint(
                    lat: coord.latitude,
                    lon: coord.longitude,
                    altitude: 20.0 + Double(i),
                    speedKmh: 60,
                    course: 0,
                    horizontalAccuracy: 5,
                    timestamp: baseDate.addingTimeInterval(Double(i * 6))
                )
            )
        }
        let route = RideRoute.build(
            name: "Prueba",
            terrainTag: .ruta,
            points: points,
            distanceMeters: 2000,
            movingDurationSeconds: 120,
            maxSpeedKmh: 60,
            avgSpeedKmh: 60,
            elevationGainMeters: 20
        )
        XCTAssertTrue(route.applyTrim(dropStartMeters: 300, dropEndMeters: 400))
        XCTAssertEqual(route.distanceMeters, 1300, accuracy: 25)
        XCTAssertLessThan(route.pointCount, points.count)
    }

    func testRideStatisticsCalculatorMonthlyAnnualAndTerrainBreakdown() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let jan = cal.date(from: DateComponents(year: 2027, month: 1, day: 10, hour: 12))!
        let feb = cal.date(from: DateComponents(year: 2027, month: 2, day: 5, hour: 12))!
        let lastYear = cal.date(from: DateComponents(year: 2026, month: 6, day: 2, hour: 12))!

        func makeRoute(_ name: String, _ date: Date, _ meters: Double, _ terrain: TerrainTag, _ lean: Double) -> RideRoute {
            let p1 = TrackPoint(lat: -34.9, lon: -56.1, altitude: 10, speedKmh: 80, course: 0, horizontalAccuracy: 5, timestamp: date)
            let p2 = TrackPoint(lat: -34.8, lon: -56.1, altitude: 50, speedKmh: 90, course: 0, horizontalAccuracy: 5, timestamp: date.addingTimeInterval(3600))
            return RideRoute.build(name: name, terrainTag: terrain, points: [p1, p2], distanceMeters: meters, movingDurationSeconds: 3600, maxSpeedKmh: 105, avgSpeedKmh: 75, elevationGainMeters: 120, maxLeftLeanDegrees: lean)
        }

        let routes = [
            makeRoute("R1", jan, 100_000, .ruta, 24),
            makeRoute("R2", feb, 50_000, .ripio, 31),
            makeRoute("R3", lastYear, 80_000, .montana, 28)
        ]

        let yearStats = RideStatisticsCalculator.compute(routes: routes, period: .thisYear, referenceDate: feb, calendar: cal)
        XCTAssertEqual(yearStats.rideCount, 2)
        XCTAssertEqual(yearStats.totalDistanceKm, 150, accuracy: 0.1)
        XCTAssertEqual(yearStats.maxLeanDegrees, 31, accuracy: 0.1)
        XCTAssertEqual(yearStats.monthlyBuckets.count, 2)
        XCTAssertEqual(yearStats.terrainBreakdown.first?.tag, .ruta)

        let allStats = RideStatisticsCalculator.compute(routes: routes, period: .allTime, referenceDate: feb, calendar: cal)
        XCTAssertEqual(allStats.rideCount, 3)
        XCTAssertEqual(allStats.totalDistanceKm, 230, accuracy: 0.1)
    }

    @MainActor
    func testTotalCostOfOwnershipAndETAShareMessage() {
        let f1 = FuelLogEntry(odometerKm: 1000, liters: 10, priceTotal: 800, pricePerLiter: 80, isFullTank: true)
        let f2 = FuelLogEntry(odometerKm: 1200, liters: 10, priceTotal: 800, pricePerLiter: 80, isFullTank: true)
        let m1 = MaintenanceRecord(maintenanceItemID: UUID(), itemTitle: "Aceite", category: .oil, odometerKm: 1200, cost: 2400)

        let tco = GarageStats.computeTotalCostSummary(fuelLogs: [f1, f2], maintenanceRecords: [m1], currentOdometerKm: 1200, recordedRoutesKm: 100)
        XCTAssertEqual(tco.totalSpend, 4000, accuracy: 0.01)
        XCTAssertEqual(tco.trackedKm, 200, accuracy: 0.01)
        XCTAssertEqual(tco.totalCostPerKm, 20, accuracy: 0.01)
        XCTAssertEqual(tco.fuelShareFraction, 0.4, accuracy: 0.01)
        XCTAssertEqual(tco.maintenanceShareFraction, 0.6, accuracy: 0.01)

        let msg = SafetyService().buildETAShareMessage(
            destinationName: "Piriápolis",
            remainingTimeSeconds: 3600,
            remainingDistanceMeters: 95_000,
            coord: CLLocationCoordinate2D(latitude: -34.9011, longitude: -56.1645),
            now: Date(timeIntervalSince1970: 1_767_360_000)
        )
        XCTAssertTrue(msg.contains("Piriápolis"))
        XCTAssertTrue(msg.contains("maps.google.com"))
    }
}
