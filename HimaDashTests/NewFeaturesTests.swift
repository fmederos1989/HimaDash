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
}
