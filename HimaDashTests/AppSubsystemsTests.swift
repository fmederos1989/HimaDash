import XCTest
import CoreLocation
@testable import HimaDash

final class AppSubsystemsTests: XCTestCase {

    // MARK: - Safety / SOS Crash Detection & WhatsApp URL

    func testCrashDetectionEvaluatorRejectsPotholeAndStaleSpikeAndTriggersRealCrash() {
        var evaluator = CrashDetectionEvaluator()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Impact at speed sets spike timestamp without firing immediately
        XCTAssertFalse(evaluator.ingest(gForce: 4.8, speedKmh: 65, at: t0))
        XCTAssertNotNil(evaluator.lastSpikeAt)

        // Pothole recovery: still moving >= 12 km/h after 4s clears spike
        XCTAssertFalse(evaluator.ingest(gForce: 1.0, speedKmh: 52, at: t0.addingTimeInterval(4)))
        XCTAssertNil(evaluator.lastSpikeAt)
        XCTAssertFalse(evaluator.ingest(gForce: 1.0, speedKmh: 0, at: t0.addingTimeInterval(10)))

        // Stale spike (>25s ago) must NOT trigger at a red light later
        XCTAssertFalse(evaluator.ingest(gForce: 5.0, speedKmh: 40, at: t0.addingTimeInterval(100)))
        XCTAssertFalse(evaluator.ingest(gForce: 1.0, speedKmh: 0, at: t0.addingTimeInterval(130)))
        XCTAssertNil(evaluator.lastSpikeAt)

        // Real crash: impact at speed followed by full stop at +7s triggers SOS
        XCTAssertFalse(evaluator.ingest(gForce: 5.2, speedKmh: 70, at: t0.addingTimeInterval(200)))
        XCTAssertFalse(evaluator.ingest(gForce: 1.0, speedKmh: 2, at: t0.addingTimeInterval(203)))
        XCTAssertTrue(evaluator.ingest(gForce: 1.0, speedKmh: 0, at: t0.addingTimeInterval(207)))
        XCTAssertNil(evaluator.lastSpikeAt)

        // Low-speed bump (<20 km/h) never arms crash detector
        XCTAssertFalse(evaluator.ingest(gForce: 6.0, speedKmh: 10, at: t0.addingTimeInterval(300)))
        XCTAssertNil(evaluator.lastSpikeAt)
    }

    @MainActor
    func testSafetyWhatsAppURLEncodesMapsQueryCleanly() {
        let safety = SafetyService()
        let prevPhone = safety.emergencyContactPhone
        defer { safety.emergencyContactPhone = prevPhone }

        safety.emergencyContactPhone = "+598 99 123-456"
        let coord = CLLocationCoordinate2D(latitude: -34.901123, longitude: -56.164512)
        guard let url = safety.whatsAppShareURL(coord: coord, emergency: true) else {
            XCTFail("Expected valid WhatsApp URL")
            return
        }

        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "wa.me")
        XCTAssertEqual(url.path, "/59899123456")

        let query = url.query ?? ""
        XCTAssertTrue(query.hasPrefix("text="))
        // Ensure nested Maps query characters (? and = and &) were percent-encoded
        let value = String(query.dropFirst("text=".count))
        XCTAssertFalse(value.contains("?"))
        XCTAssertFalse(value.contains("&"))
        XCTAssertFalse(value.contains("="))

        let decoded = value.removingPercentEncoding ?? ""
        XCTAssertTrue(decoded.contains("https://maps.google.com/?q=-34.901123,-56.164512"))
    }

    // MARK: - Route Recorder Drift, Spikes, Vertical Accuracy & Reset

    @MainActor
    func testRouteRecorderRejectsGPSSpikesAndRedLightDriftAndResetsAfterSave() {
        let recorder = RouteRecorderService()
        let prevAuto = recorder.autoRecordEnabled
        defer { recorder.autoRecordEnabled = prevAuto }
        recorder.autoRecordEnabled = false

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        recorder.startRecording(terrain: .ruta)

        // Initial valid fix
        let p0 = CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: -34.9000, longitude: -56.1600),
            altitude: 20,
            horizontalAccuracy: 5,
            verticalAccuracy: 8,
            course: 0,
            speed: 15, // 54 km/h
            timestamp: t0
        )
        recorder.ingestLocation(p0)
        XCTAssertEqual(recorder.livePoints.count, 1)

        // Poor horizontal accuracy (>40m) ignored
        let badAcc = CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: -34.8995, longitude: -56.1600),
            altitude: 25,
            horizontalAccuracy: 65,
            verticalAccuracy: 8,
            course: 0,
            speed: 15,
            timestamp: t0.addingTimeInterval(2)
        )
        recorder.ingestLocation(badAcc)
        XCTAssertEqual(recorder.livePoints.count, 1)

        // Impossible GPS spike (>260 km/h) ignored
        let spike = CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: -34.8900, longitude: -56.1600),
            altitude: 20,
            horizontalAccuracy: 5,
            verticalAccuracy: 8,
            course: 0,
            speed: 20,
            timestamp: t0.addingTimeInterval(3)
        )
        recorder.ingestLocation(spike)
        XCTAssertEqual(recorder.livePoints.count, 1)

        // Stationary red-light drift (<2 km/h and <10m) ignored
        let driftCoord = GeoMath.offsetCoordinate(from: p0.coordinate, distanceMeters: 6, bearingDegrees: 45)
        let drift = CLLocation(
            coordinate: driftCoord,
            altitude: 40,
            horizontalAccuracy: 5,
            verticalAccuracy: 5,
            course: 45,
            speed: 0.3, // ~1.08 km/h
            timestamp: t0.addingTimeInterval(8)
        )
        recorder.ingestLocation(drift)
        XCTAssertEqual(recorder.livePoints.count, 1)
        XCTAssertEqual(recorder.elevationGainMeters, 0, accuracy: 0.01)

        // Valid movement with poor vertical accuracy (>30m): position counted, elevation ignored
        let c1 = GeoMath.offsetCoordinate(from: p0.coordinate, distanceMeters: 50, bearingDegrees: 0)
        let p1 = CLLocation(
            coordinate: c1,
            altitude: 50,
            horizontalAccuracy: 5,
            verticalAccuracy: 45,
            course: 0,
            speed: 15,
            timestamp: t0.addingTimeInterval(10)
        )
        recorder.ingestLocation(p1)
        XCTAssertEqual(recorder.livePoints.count, 2)
        XCTAssertEqual(recorder.elevationGainMeters, 0, accuracy: 0.01)

        // Valid movement with good vertical accuracy accumulates elevation gain
        let c2 = GeoMath.offsetCoordinate(from: c1, distanceMeters: 60, bearingDegrees: 0)
        let p2 = CLLocation(
            coordinate: c2,
            altitude: 30,
            horizontalAccuracy: 5,
            verticalAccuracy: 5,
            course: 0,
            speed: 15,
            timestamp: t0.addingTimeInterval(14)
        )
        recorder.ingestLocation(p2)
        XCTAssertEqual(recorder.elevationGainMeters, 10, accuracy: 0.5)
        XCTAssertGreaterThan(recorder.distanceMeters, 100)

        // finishAndSave clears all metrics (even without attached ModelContext)
        let saved = recorder.finishAndSave(name: "Test Ride")
        XCTAssertNotNil(saved)
        XCTAssertFalse(recorder.isRecording)
        XCTAssertEqual(recorder.distanceMeters, 0)
        XCTAssertEqual(recorder.movingDurationSeconds, 0)
        XCTAssertEqual(recorder.maxSpeedKmh, 0)
        XCTAssertEqual(recorder.elevationGainMeters, 0)
        XCTAssertTrue(recorder.livePoints.isEmpty)

        // Short ride (<15m) returns nil and resets metrics
        recorder.startRecording()
        recorder.ingestLocation(p0)
        let savedShort = recorder.finishAndSave()
        XCTAssertNil(savedShort)
        XCTAssertEqual(recorder.distanceMeters, 0)
        XCTAssertTrue(recorder.livePoints.isEmpty)
    }

    // MARK: - Radar Alert Engine Multi-Tick Simulation

    @MainActor
    func testRadarAlertEngineMultiTickRideApproachPassAndSuppressAtTrafficLight() {
        let engine = RadarAlertEngine()
        let prevTol = engine.config.overspeedToleranceKmh
        let prevWarn = engine.config.baseWarningMeters
        defer {
            engine.config.overspeedToleranceKmh = prevTol
            engine.config.baseWarningMeters = prevWarn
        }
        engine.config.overspeedToleranceKmh = 5.0
        engine.config.baseWarningMeters = 550.0

        let camCoord = CLLocationCoordinate2D(latitude: -34.8900, longitude: -56.1200)
        let cam = SpeedCamera(
            name: "Radar Av. Italia",
            kind: .fixedRadar,
            source: .samplePack,
            latitude: camCoord.latitude,
            longitude: camCoord.longitude,
            speedLimitKmh: 60,
            directionDegrees: 0,
            isEnabled: true
        )
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // 1) Approach at 300m south heading north (alerts)
        let c300 = GeoMath.offsetCoordinate(from: camCoord, distanceMeters: 300, bearingDegrees: 180)
        engine.update(
            location: CLLocation(coordinate: c300, altitude: 10, horizontalAccuracy: 5, verticalAccuracy: 5, course: 0, speed: 15, timestamp: t0),
            speedKmh: 54,
            courseDegrees: 0,
            cameras: [cam]
        )
        XCTAssertNotNil(engine.activeAlert)
        XCTAssertEqual(engine.activeAlert?.severity, .early)

        // 2) Closer at 100m (imminent)
        let c100 = GeoMath.offsetCoordinate(from: camCoord, distanceMeters: 100, bearingDegrees: 180)
        engine.update(
            location: CLLocation(coordinate: c100, altitude: 10, horizontalAccuracy: 5, verticalAccuracy: 5, course: 0, speed: 15, timestamp: t0.addingTimeInterval(10)),
            speedKmh: 54,
            courseDegrees: 0,
            cameras: [cam]
        )
        XCTAssertEqual(engine.activeAlert?.severity, .imminent)

        // 3) Just passed 8m north at speed -> alert clears and camera is marked passed
        let cPast8 = GeoMath.offsetCoordinate(from: camCoord, distanceMeters: 8, bearingDegrees: 0)
        engine.update(
            location: CLLocation(coordinate: cPast8, altitude: 10, horizontalAccuracy: 5, verticalAccuracy: 5, course: 0, speed: 15, timestamp: t0.addingTimeInterval(16)),
            speedKmh: 54,
            courseDegrees: 0,
            cameras: [cam]
        )
        XCTAssertNil(engine.activeAlert)
        XCTAssertNil(engine.nearestRadarDistanceMeters)

        // 4) Stop at traffic light right after passing (even 5s later, speed 0 km/h) -> stays suppressed
        engine.update(
            location: CLLocation(coordinate: cPast8, altitude: 10, horizontalAccuracy: 5, verticalAccuracy: 5, course: 0, speed: 0, timestamp: t0.addingTimeInterval(21)),
            speedKmh: 0,
            courseDegrees: 0,
            cameras: [cam]
        )
        XCTAssertNil(engine.activeAlert)
    }

    // MARK: - K1G Protocol Stress & Fuzz

    func testK1GCodecStressFuzzAndMalformedRXPackets() {
        let titles = [
            "",
            "A",
            "Av. Italia y Mataojo",
            "Ruta Interbalnearia — Punta del Este (Uruguay) 2026!",
            "Café & Moto “Ñandú” km 123.4 — ‘Ripio’",
            String(repeating: "X", count: 80),
            "Emoji 🏍️🚀 test",
            "\u{05}\u{02}\u{00}\u{01}\u{3C}\u{06}\u{05}\u{00}\u{01}\u{55}"
        ]
        let allManeuvers: [ManeuverType] = [
            .straight, .slightLeft, .slightRight, .turnLeft, .turnRight,
            .sharpLeft, .sharpRight, .uTurn, .roundabout, .merge, .arrive
        ]

        for (idx, title) in titles.enumerated() {
            let maneuver = allManeuvers[idx % allManeuvers.count]
            let card = K1GProtocolCodec.buildRouteCard(
                title: title,
                projectionOn: idx % 2 == 0,
                maneuverCode: maneuver.k1gCode,
                nextManeuverCode: K1GProtocolCodec.nextManeuverNone,
                distanceToTurnMeters: Double(idx * 175),
                totalDistanceMeters: Double(idx * 1200 + 500),
                remainingSeconds: TimeInterval(idx * 180)
            )
            XCTAssertGreaterThanOrEqual(card.count, 17)
            let declaredLen = (Int(card[0]) << 8) | Int(card[1])
            XCTAssertEqual(declaredLen, card.count)
            XCTAssertEqual(Int(card[2]) << 8 | Int(card[3]), 0x10)
            XCTAssertNotNil(card.range(of: Data([0x05, 0x03, 0x00, 0x01, 0xFF])))
            XCTAssertNil(card.range(of: Data([0x05, 0x05, 0x00, 0x02])))

            let active = K1GProtocolCodec.buildActiveNavPacket(
                maneuverCode: maneuver.k1gCode,
                distanceToTurnMeters: Double(idx * 120),
                totalDistanceMeters: Double(idx * 800),
                roadName: title,
                projectionOn: true
            )
            XCTAssertEqual((Int(active[0]) << 8) | Int(active[1]), active.count)
        }

        // Sequence wrap 0xFE -> 0xFF -> 0x00
        let base = K1GProtocolCodec.authRequest()
        XCTAssertEqual(K1GProtocolCodec.patchSequence(base, sequence: 0xFE)[16], 0xFE)
        XCTAssertEqual(K1GProtocolCodec.patchSequence(base, sequence: 0xFF)[16], 0xFF)
        XCTAssertEqual(K1GProtocolCodec.patchSequence(base, sequence: 0x00)[16], 0x00)

        // Malformed / truncated RX buffers 0...64 bytes must never crash
        for len in 0...64 {
            let garbage = Data((0..<len).map { UInt8(($0 * 73 + len) & 0xFF) })
            _ = K1GProtocolCodec.parseIncomingTLVs(garbage)
        }
    }

    // MARK: - RTP H.264 Packetizer 500-Frame Stress & Wraparound

    func testRTPH264Packetizer500FrameSequenceAndTimestampWraparound() {
        let packetizer = RTPH264Packetizer(payloadType: 96, ssrc: 0xAABBCCDD, initialSequence: 0xFFFE, maxPayloadSize: 1380)
        let sps = Data([0x67, 0x42, 0xC0, 0x1E, 0x01, 0x02, 0x03])
        let pps = Data([0x68, 0xCE, 0x3C, 0x80])
        let sei = Data([0x06, 0x05, 0x11, 0x22])
        let aud = Data([0x09, 0xF0])

        var prevSeq: UInt16 = 0xFFFD
        var totalPackets = 0
        let step90k: UInt32 = 22_500 // 4 FPS

        for frame in 0..<500 {
            let isKey = (frame % 4 == 0)
            let nals: [Data]
            if isKey {
                let idr = Data([0x65] + [UInt8](repeating: UInt8(frame & 0xFF), count: 30_000))
                nals = [sei, aud, idr]
            } else {
                let pSlice = Data([0x41] + [UInt8](repeating: UInt8(frame & 0xFF), count: 1_800))
                nals = [aud, pSlice]
            }

            let pkts = packetizer.packetize(
                nalUnits: nals,
                isKeyframe: isKey,
                sps: isKey ? sps : nil,
                pps: isKey ? pps : nil,
                timestampIncrement90kHz: step90k
            )
            XCTAssertFalse(pkts.isEmpty)
            XCTAssertEqual(pkts.last![1] & 0x80, 0x80)
            for pkt in pkts {
                XCTAssertLessThanOrEqual(pkt.count, 1392) // 12 RTP header + 1380 payload
                let seq = (UInt16(pkt[2]) << 8) | UInt16(pkt[3])
                XCTAssertEqual(seq, prevSeq &+ 1)
                prevSeq = seq
                totalPackets += 1
            }
        }

        XCTAssertGreaterThan(totalPackets, 3000)
        XCTAssertEqual(packetizer.rtpTimestamp, 500 * step90k)
    }

    // MARK: - GPX / CSV Edge Cases

    func testGPXCSVQuotedSemicolonSpeedUnitsAndTrackNamePriority() {
        let csv = """
        X,Y,SPEED,NAME
        -56.1229,-34.8920,60 km/h,"Av. Italia; Caldas"
        -56.1074,-34.8891,75 km/h,"Av. Italia y Mataojo"
        """
        let parsed = GPXService.parseCSVRadars(text: csv)
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0].name, "Av. Italia; Caldas")
        XCTAssertEqual(parsed[0].speedLimitKmh, 60)
        XCTAssertEqual(parsed[1].speedLimitKmh, 75)

        let gpxWithWaypointFirst = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1">
          <metadata><name>Meta Fallback</name></metadata>
          <wpt lat="-34.9000" lon="-56.1600"><name>Parada Café</name></wpt>
          <trk>
            <name>Ruta Real Minas</name>
            <trkseg>
              <trkpt lat="-34.9000" lon="-56.1600" />
              <trkpt lat="-34.8900" lon="-56.1500" />
            </trkseg>
          </trk>
        </gpx>
        """
        let track = GPXService.parseGPXTrack(data: Data(gpxWithWaypointFirst.utf8))
        XCTAssertEqual(track?.name, "Ruta Real Minas")
        XCTAssertEqual(track?.coordinates.count, 2)

        let gpxMetaOnly = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1">
          <metadata><name>Solo Metadata</name></metadata>
          <wpt lat="-34.9000" lon="-56.1600"><name>Waypoint Ignorado</name></wpt>
          <trk>
            <trkseg>
              <trkpt lat="-34.9000" lon="-56.1600" />
              <trkpt lat="-34.8900" lon="-56.1500" />
            </trkseg>
          </trk>
        </gpx>
        """
        let metaTrack = GPXService.parseGPXTrack(data: Data(gpxMetaOnly.utf8))
        XCTAssertEqual(metaTrack?.name, "Solo Metadata")
    }

    // MARK: - Weather & Garage Edge Cases

    func testWeatherSnapshotLabelsAndGarageEdgeCases() {
        let snow = WeatherSnapshot(temperatureC: 1, windSpeedKmh: 20, windDirectionDegrees: 180, precipitationProbability: 60, weatherCode: 73, fetchedAt: Date())
        XCTAssertEqual(snow.conditionLabel, "Nieve")
        XCTAssertEqual(snow.symbolName, "cloud.snow.fill")

        let rain = WeatherSnapshot(temperatureC: 14, windSpeedKmh: 10, windDirectionDegrees: 90, precipitationProbability: 80, weatherCode: 61, fetchedAt: Date())
        XCTAssertEqual(rain.conditionLabel, "Lluvia")

        // Empty fuel history returns default 25 km/L baseline without NaN
        let empty = GarageStats.computeFuelSummary(entries: [])
        XCTAssertEqual(empty.averageKmPerLiter, 25.0, accuracy: 0.01)
        XCTAssertEqual(empty.estimatedRangeKm, 425.0, accuracy: 0.01)
        XCTAssertEqual(empty.costPerKm, 0.0, accuracy: 0.01)

        // Single partial entry never divides by zero
        let singlePartial = FuelLogEntry(odometerKm: 5000, liters: 5, priceTotal: 400, isFullTank: false)
        let partialSummary = GarageStats.computeFuelSummary(entries: [singlePartial])
        XCTAssertEqual(partialSummary.averageKmPerLiter, 25.0, accuracy: 0.01)
        XCTAssertNil(GarageStats.kmPerLiter(for: singlePartial, in: [singlePartial]))

        // Out-of-order entries with zero/small odometer delta do not produce infinity
        let dupA = FuelLogEntry(odometerKm: 5000, liters: 10, priceTotal: 785, isFullTank: true)
        let dupB = FuelLogEntry(odometerKm: 5002, liters: 1, priceTotal: 78.5, isFullTank: true)
        let dupSummary = GarageStats.computeFuelSummary(entries: [dupB, dupA])
        XCTAssertTrue(dupSummary.averageKmPerLiter.isFinite)
        XCTAssertEqual(dupSummary.averageKmPerLiter, 25.0, accuracy: 0.01)
    }

    // MARK: - App Updates (SideStore / AltStore Source)

    func testAppVersionComparatorSemVerAndBuildNumbers() {
        XCTAssertTrue(AppVersionComparator.isRemoteNewer(remoteVersion: "1.0.25", remoteBuild: "25", currentVersion: "1.0.24", currentBuild: "24"))
        XCTAssertTrue(AppVersionComparator.isRemoteNewer(remoteVersion: "1.1", remoteBuild: "1", currentVersion: "1.0.99", currentBuild: "99"))
        XCTAssertTrue(AppVersionComparator.isRemoteNewer(remoteVersion: "2.0.0", remoteBuild: "1", currentVersion: "1.9.9", currentBuild: "99"))
        XCTAssertTrue(AppVersionComparator.isRemoteNewer(remoteVersion: "1.0.0", remoteBuild: "25", currentVersion: "1.0.0", currentBuild: "1"))
        XCTAssertFalse(AppVersionComparator.isRemoteNewer(remoteVersion: "1.0.25", remoteBuild: "25", currentVersion: "1.0.25", currentBuild: "25"))
        XCTAssertFalse(AppVersionComparator.isRemoteNewer(remoteVersion: "1.0.24", remoteBuild: "30", currentVersion: "1.0.25", currentBuild: "25"))
        XCTAssertTrue(AppVersionComparator.isRemoteNewer(remoteVersion: "v1.0.26", remoteBuild: "26", currentVersion: "1.0.25", currentBuild: "25"))
    }

    @MainActor
    func testAppUpdateServiceParsesSourceAndBuildsDeepLinks() {
        let v2JSON = """
        {
          "name": "HimaDash Source",
          "apps": [
            {
              "bundleIdentifier": "com.himadash.app",
              "name": "HimaDash",
              "versions": [
                {
                  "version": "1.0.25",
                  "buildVersion": "25",
                  "date": "2026-12-30T12:00:00Z",
                  "localizedDescription": "Mejoras de radar y SideStore",
                  "downloadURL": "https://github.com/fmederos1989/HimaDash/releases/download/v1.0.25/HimaDash-1.0.25.ipa",
                  "size": 1536158,
                  "sha256": "abcdef1234567890",
                  "minOSVersion": "17.0"
                }
              ]
            }
          ]
        }
        """
        guard let v2 = AppUpdateService.parseLatestRelease(from: Data(v2JSON.utf8)) else {
            XCTFail("Expected v2 source feed to parse")
            return
        }
        XCTAssertEqual(v2.version, "1.0.25")
        XCTAssertEqual(v2.buildVersion, "25")
        XCTAssertEqual(v2.sha256, "abcdef1234567890")
        XCTAssertEqual(v2.sizeBytes, 1_536_158)
        XCTAssertEqual(v2.releaseNotes, "Mejoras de radar y SideStore")
        XCTAssertEqual(v2.downloadURL.absoluteString, "https://github.com/fmederos1989/HimaDash/releases/download/v1.0.25/HimaDash-1.0.25.ipa")

        let legacyJSON = """
        {
          "name": "Legacy",
          "apps": [
            {
              "bundleIdentifier": "com.himadash.app",
              "version": "1.0.10",
              "versionDate": "2026-12-01",
              "versionDescription": "Versión legacy",
              "downloadURL": "https://example.com/HimaDash-1.0.10.ipa",
              "size": 999
            }
          ]
        }
        """
        guard let legacy = AppUpdateService.parseLatestRelease(from: Data(legacyJSON.utf8)) else {
            XCTFail("Expected legacy source feed to parse")
            return
        }
        XCTAssertEqual(legacy.version, "1.0.10")
        XCTAssertNil(legacy.buildVersion)
        XCTAssertEqual(legacy.releaseNotes, "Versión legacy")
        XCTAssertEqual(legacy.sizeBytes, 999)
        XCTAssertEqual(legacy.downloadURL.absoluteString, "https://example.com/HimaDash-1.0.10.ipa")

        guard let sideSource = AppUpdateService.sideStoreAddSourceURL(),
              let altSource = AppUpdateService.altStoreAddSourceURL(),
              let sideInstall = AppUpdateService.sideStoreInstallURL(ipaURL: v2.downloadURL),
              let altInstall = AppUpdateService.altStoreInstallURL(ipaURL: v2.downloadURL) else {
            XCTFail("Expected all deep-link URLs to build cleanly")
            return
        }

        XCTAssertEqual(sideSource.scheme, "sidestore")
        XCTAssertEqual(sideSource.host, "source")
        XCTAssertEqual(altSource.scheme, "altstore")
        XCTAssertEqual(altSource.host, "source")
        XCTAssertEqual(sideInstall.scheme, "sidestore")
        XCTAssertEqual(sideInstall.host, "install")
        XCTAssertEqual(altInstall.scheme, "altstore")
        XCTAssertEqual(altInstall.host, "install")

        for url in [sideSource, altSource, sideInstall, altInstall] {
            let query = url.query ?? ""
            XCTAssertTrue(query.hasPrefix("url="))
            let encodedValue = String(query.dropFirst("url=".count))
            XCTAssertFalse(encodedValue.contains("://"), "Nested URL must be percent-encoded: \(encodedValue)")
        }
    }

    func testAppUpdateServiceMatchesSideloadedBundleIDPrefix() {
        let json = """
        {
          "name": "HimaDash Source",
          "apps": [
            {
              "bundleIdentifier": "com.himadash.app",
              "name": "HimaDash",
              "versions": [
                {
                  "version": "1.0.26",
                  "buildVersion": "26",
                  "downloadURL": "https://github.com/fmederos1989/HimaDash/releases/download/v1.0.26/HimaDash-1.0.26.ipa"
                }
              ]
            }
          ]
        }
        """
        let update = AppUpdateService.parseLatestRelease(
            from: Data(json.utf8),
            bundleID: "com.himadash.app.ABC1234567"
        )
        XCTAssertNotNil(update)
        XCTAssertEqual(update?.version, "1.0.26")
        XCTAssertEqual(update?.buildVersion, "26")
    }

    // MARK: - Course Heading Resolver

    func testCourseHeadingResolverDerivesBearingWhenGPSCourseMissing() {
        var resolver = CourseHeadingResolver()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let p0 = CLLocationCoordinate2D(latitude: -34.9011, longitude: -56.1645)

        // First fix sets anchor
        _ = resolver.ingestLocation(
            coordinate: p0,
            horizontalAccuracy: 5.0,
            speedKmh: 10.0,
            course: -1.0,
            courseAccuracy: -1.0,
            isSimulating: false,
            at: t0
        )
        XCTAssertFalse(resolver.hasTravelHeading)

        // Second fix 8m East with missing course derives ~90°
        let p1 = GeoMath.offsetCoordinate(from: p0, distanceMeters: 8.0, bearingDegrees: 90.0)
        let h1 = resolver.ingestLocation(
            coordinate: p1,
            horizontalAccuracy: 5.0,
            speedKmh: 10.0,
            course: -1.0,
            courseAccuracy: -1.0,
            isSimulating: false,
            at: t0.addingTimeInterval(2.0)
        )
        XCTAssertTrue(resolver.hasTravelHeading)
        XCTAssertLessThan(GeoMath.angularDifference(h1, 90.0), 3.0)

        // Third fix 10m North rotates heading decisively toward 0°
        let p2 = GeoMath.offsetCoordinate(from: p1, distanceMeters: 10.0, bearingDegrees: 0.0)
        let h2 = resolver.ingestLocation(
            coordinate: p2,
            horizontalAccuracy: 5.0,
            speedKmh: 12.0,
            course: -1.0,
            courseAccuracy: -1.0,
            isSimulating: false,
            at: t0.addingTimeInterval(4.0)
        )
        XCTAssertLessThan(GeoMath.angularDifference(h2, 0.0), 30.0)
    }

    func testCourseHeadingResolverBlocksNoisyCompassAtRedLightAndWhileNavigating() {
        var resolver = CourseHeadingResolver()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let p0 = CLLocationCoordinate2D(latitude: -34.9011, longitude: -56.1645)

        let h0 = resolver.ingestLocation(
            coordinate: p0,
            horizontalAccuracy: 5.0,
            speedKmh: 40.0,
            course: 90.0,
            courseAccuracy: 8.0,
            isSimulating: false,
            at: t0
        )
        XCTAssertEqual(h0, 90.0, accuracy: 0.01)
        XCTAssertTrue(resolver.hasTravelHeading)

        // Poor compass accuracy always ignored
        XCTAssertNil(resolver.ingestCompassHeading(
            headingDegrees: 210.0,
            headingAccuracy: 45.0,
            speedKmh: 0.0,
            isNavigating: false,
            isSimulating: false,
            at: t0.addingTimeInterval(300.0)
        ))

        // At t+10s stopped at a red light: compass blocked within retention window
        XCTAssertNil(resolver.ingestCompassHeading(
            headingDegrees: 210.0,
            headingAccuracy: 10.0,
            speedKmh: 0.0,
            isNavigating: false,
            isSimulating: false,
            at: t0.addingTimeInterval(10.0)
        ))
        XCTAssertEqual(resolver.resolvedHeadingDegrees, 90.0, accuracy: 0.01)
        XCTAssertTrue(resolver.hasTravelHeading)

        // At t+240s (>180s) while navigating: compass still blocked
        XCTAssertNil(resolver.ingestCompassHeading(
            headingDegrees: 210.0,
            headingAccuracy: 10.0,
            speedKmh: 0.0,
            isNavigating: true,
            isSimulating: false,
            at: t0.addingTimeInterval(240.0)
        ))
        XCTAssertEqual(resolver.resolvedHeadingDegrees, 90.0, accuracy: 0.01)

        // At t+240s when NOT navigating: retention expires and compass is accepted
        let compassUpdated = resolver.ingestCompassHeading(
            headingDegrees: 210.0,
            headingAccuracy: 10.0,
            speedKmh: 0.0,
            isNavigating: false,
            isSimulating: false,
            at: t0.addingTimeInterval(240.0)
        )
        XCTAssertNotNil(compassUpdated)
        XCTAssertFalse(resolver.hasTravelHeading)
    }

    func testCourseHeadingResolverWrapsCleanlyAcrossNorthAndAlignsToRoute() {
        XCTAssertEqual(CourseHeadingResolver.shortestSignedDelta(from: 350.0, to: 10.0), 20.0, accuracy: 0.001)
        XCTAssertEqual(CourseHeadingResolver.shortestSignedDelta(from: 10.0, to: 350.0), -20.0, accuracy: 0.001)

        var resolver = CourseHeadingResolver()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let p0 = CLLocationCoordinate2D(latitude: -34.9011, longitude: -56.1645)

        _ = resolver.ingestLocation(
            coordinate: p0,
            horizontalAccuracy: 5.0,
            speedKmh: 50.0,
            course: 355.0,
            courseAccuracy: 6.0,
            isSimulating: false,
            at: t0
        )
        let wrapped = resolver.ingestLocation(
            coordinate: GeoMath.offsetCoordinate(from: p0, distanceMeters: 25.0, bearingDegrees: 5.0),
            horizontalAccuracy: 5.0,
            speedKmh: 50.0,
            course: 5.0,
            courseAccuracy: 6.0,
            isSimulating: false,
            at: t0.addingTimeInterval(2.0)
        )
        XCTAssertLessThan(GeoMath.angularDifference(wrapped, 0.0), 10.0)

        var routeResolver = CourseHeadingResolver()
        let eastPoint = GeoMath.offsetCoordinate(from: p0, distanceMeters: 30.0, bearingDegrees: 90.0)
        XCTAssertNil(routeResolver.alignToRouteIfStationary(coordinates: [p0, eastPoint], speedKmh: 20.0, at: t0))
        let aligned = routeResolver.alignToRouteIfStationary(coordinates: [p0, eastPoint], speedKmh: 0.0, at: t0)
        XCTAssertNotNil(aligned)
        XCTAssertLessThan(GeoMath.angularDifference(aligned ?? -999, 90.0), 2.0)
        XCTAssertTrue(routeResolver.hasTravelHeading)
    }
}
