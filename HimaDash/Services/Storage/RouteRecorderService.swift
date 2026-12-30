import Foundation
import CoreLocation
import SwiftData

struct ActiveRideCheckpoint: Codable, Sendable {
    var startedAt: Date
    var savedAt: Date
    var terrainTagRaw: String
    var distanceMeters: Double
    var movingDurationSeconds: Double
    var maxSpeedKmh: Double
    var elevationGainMeters: Double
    var maxLeftLeanDegrees: Double
    var maxRightLeanDegrees: Double
    var maxGForce: Double
    var points: [TrackPoint]
}

@MainActor
final class RouteRecorderService: ObservableObject {
    @Published var isRecording: Bool = false
    @Published var isPaused: Bool = false
    @Published var autoRecordEnabled: Bool = UserDefaults.standard.bool(forKey: "com.himadash.recorder.autoRecord") {
        didSet {
            UserDefaults.standard.set(autoRecordEnabled, forKey: "com.himadash.recorder.autoRecord")
        }
    }

    @Published var livePoints: [TrackPoint] = []
    @Published var distanceMeters: Double = 0
    @Published var movingDurationSeconds: Double = 0
    @Published var maxSpeedKmh: Double = 0
    @Published var elevationGainMeters: Double = 0
    @Published var lastSavedRouteName: String?
    @Published var pendingRecoveredCheckpoint: ActiveRideCheckpoint?

    var onRouteSaved: ((RideRoute) -> Void)?
    var onRecordingStarted: (() -> Void)?
    var peakTelemetryProvider: (() -> (maxLeftLean: Double, maxRightLean: Double, maxGForce: Double))?

    private var lastAcceptedLocation: CLLocation?
    private var lastAltitudeForGain: Double?
    private var fastMovementStartedAt: Date?
    private var stoppedSinceAt: Date?
    private var activeTerrainTag: TerrainTag = .ruta
    private var recordingStartedAt: Date = Date()
    private var pointsSinceCheckpoint: Int = 0
    private var lastCheckpointAt: Date = .distantPast
    private let checkpointURL: URL
    private weak var modelContext: ModelContext?

    init(checkpointURL: URL? = nil) {
        if let checkpointURL {
            self.checkpointURL = checkpointURL
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let dir = support.appendingPathComponent("HimaDash", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.checkpointURL = dir.appendingPathComponent("active_ride_checkpoint.json")
        }
    }

    func attach(modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    var avgSpeedKmh: Double {
        guard movingDurationSeconds > 5 else { return 0 }
        return (distanceMeters / movingDurationSeconds) * 3.6
    }

    func startRecording(terrain: TerrainTag = .ruta) {
        livePoints.removeAll()
        distanceMeters = 0
        movingDurationSeconds = 0
        maxSpeedKmh = 0
        elevationGainMeters = 0
        lastAcceptedLocation = nil
        lastAltitudeForGain = nil
        stoppedSinceAt = nil
        activeTerrainTag = terrain
        recordingStartedAt = Date()
        pointsSinceCheckpoint = 0
        lastCheckpointAt = Date()
        pendingRecoveredCheckpoint = nil
        isPaused = false
        isRecording = true
        onRecordingStarted?()
    }

    func togglePause() {
        guard isRecording else { return }
        isPaused.toggle()
        if isPaused {
            lastAcceptedLocation = nil
            saveCheckpointNow()
        }
    }

    private func resetMetrics() {
        livePoints.removeAll()
        distanceMeters = 0
        movingDurationSeconds = 0
        maxSpeedKmh = 0
        elevationGainMeters = 0
        lastAcceptedLocation = nil
        lastAltitudeForGain = nil
        pointsSinceCheckpoint = 0
    }

    // MARK: - Anti-Crash Checkpoints

    func saveCheckpointNow() {
        guard isRecording, livePoints.count >= 2 else { return }
        let peaks: (maxLeftLean: Double, maxRightLean: Double, maxGForce: Double) = peakTelemetryProvider?() ?? (maxLeftLean: 0, maxRightLean: 0, maxGForce: 1.0)
        let checkpoint = ActiveRideCheckpoint(
            startedAt: recordingStartedAt,
            savedAt: Date(),
            terrainTagRaw: activeTerrainTag.rawValue,
            distanceMeters: distanceMeters,
            movingDurationSeconds: movingDurationSeconds,
            maxSpeedKmh: maxSpeedKmh,
            elevationGainMeters: elevationGainMeters,
            maxLeftLeanDegrees: peaks.maxLeftLean,
            maxRightLeanDegrees: peaks.maxRightLean,
            maxGForce: peaks.maxGForce,
            points: livePoints
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(checkpoint) else { return }
        let parentDir = checkpointURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        try? data.write(to: checkpointURL, options: Data.WritingOptions.atomic)
        pointsSinceCheckpoint = 0
        lastCheckpointAt = Date()
    }

    private func removeCheckpointFile() {
        try? FileManager.default.removeItem(at: checkpointURL)
        pointsSinceCheckpoint = 0
    }

    func checkForInterruptedRecording() {
        guard !isRecording,
              let data = try? Data(contentsOf: checkpointURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let checkpoint = try? decoder.decode(ActiveRideCheckpoint.self, from: data),
              checkpoint.points.count >= 2,
              checkpoint.distanceMeters >= 15 else {
            removeCheckpointFile()
            return
        }
        pendingRecoveredCheckpoint = checkpoint
    }

    @discardableResult
    func saveRecoveredCheckpoint(name: String? = nil) -> RideRoute? {
        guard let checkpoint = pendingRecoveredCheckpoint else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "es_UY")
        formatter.dateFormat = "d MMM HH:mm"
        let defaultName = "Rodada recuperada \(formatter.string(from: checkpoint.startedAt))"
        let finalName: String
        if let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            finalName = trimmed
        } else {
            finalName = defaultName
        }
        let avg = checkpoint.movingDurationSeconds > 5
            ? (checkpoint.distanceMeters / checkpoint.movingDurationSeconds) * 3.6
            : 0
        let route = RideRoute.build(
            name: finalName,
            notes: "Recuperada automáticamente tras cierre inesperado.",
            terrainTag: TerrainTag(rawValue: checkpoint.terrainTagRaw) ?? .ruta,
            points: checkpoint.points,
            distanceMeters: checkpoint.distanceMeters,
            movingDurationSeconds: checkpoint.movingDurationSeconds,
            maxSpeedKmh: checkpoint.maxSpeedKmh,
            avgSpeedKmh: avg,
            elevationGainMeters: checkpoint.elevationGainMeters,
            maxLeftLeanDegrees: checkpoint.maxLeftLeanDegrees,
            maxRightLeanDegrees: checkpoint.maxRightLeanDegrees,
            maxGForce: checkpoint.maxGForce
        )
        if let ctx = modelContext {
            ctx.insert(route)
            do {
                try ctx.save()
            } catch {
                ctx.delete(route)
                return nil
            }
        }
        lastSavedRouteName = finalName
        onRouteSaved?(route)
        pendingRecoveredCheckpoint = nil
        removeCheckpointFile()
        return route
    }

    func resumeRecoveredCheckpoint() {
        guard let checkpoint = pendingRecoveredCheckpoint else { return }
        livePoints = checkpoint.points
        distanceMeters = checkpoint.distanceMeters
        movingDurationSeconds = checkpoint.movingDurationSeconds
        maxSpeedKmh = checkpoint.maxSpeedKmh
        elevationGainMeters = checkpoint.elevationGainMeters
        activeTerrainTag = TerrainTag(rawValue: checkpoint.terrainTagRaw) ?? .ruta
        recordingStartedAt = checkpoint.startedAt
        if let last = checkpoint.points.last {
            lastAcceptedLocation = CLLocation(
                coordinate: last.clCoordinate,
                altitude: last.altitude,
                horizontalAccuracy: last.horizontalAccuracy,
                verticalAccuracy: 10,
                course: last.course,
                speed: last.speedKmh / 3.6,
                timestamp: last.timestamp
            )
            lastAltitudeForGain = last.altitude
        }
        pointsSinceCheckpoint = 0
        lastCheckpointAt = Date()
        pendingRecoveredCheckpoint = nil
        isPaused = false
        isRecording = true
    }

    func discardRecoveredCheckpoint() {
        pendingRecoveredCheckpoint = nil
        removeCheckpointFile()
    }

    @discardableResult
    func finishAndSave(name: String? = nil, terrain: TerrainTag? = nil, notes: String = "") -> RideRoute? {
        guard isRecording else { return nil }
        isRecording = false
        isPaused = false
        fastMovementStartedAt = nil
        stoppedSinceAt = nil

        guard livePoints.count >= 2, distanceMeters >= 15 else {
            removeCheckpointFile()
            resetMetrics()
            return nil
        }

        let resolvedTerrain = terrain ?? activeTerrainTag
        let finalName: String
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty {
            finalName = name.trimmingCharacters(in: .whitespaces)
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "es_UY")
            formatter.dateFormat = "d MMM HH:mm"
            let datePart = formatter.string(from: livePoints.first?.timestamp ?? Date())
            finalName = "Rodada \(datePart)"
        }

        let peaks: (maxLeftLean: Double, maxRightLean: Double, maxGForce: Double) = peakTelemetryProvider?() ?? (maxLeftLean: 0, maxRightLean: 0, maxGForce: 1.0)
        let route = RideRoute.build(
            name: finalName,
            notes: notes,
            terrainTag: resolvedTerrain,
            points: livePoints,
            distanceMeters: distanceMeters,
            movingDurationSeconds: movingDurationSeconds,
            maxSpeedKmh: maxSpeedKmh,
            avgSpeedKmh: avgSpeedKmh,
            elevationGainMeters: elevationGainMeters,
            maxLeftLeanDegrees: peaks.maxLeftLean,
            maxRightLeanDegrees: peaks.maxRightLean,
            maxGForce: peaks.maxGForce
        )

        if let ctx = modelContext {
            ctx.insert(route)
            do {
                try ctx.save()
            } catch {
                ctx.delete(route)
                return nil
            }
        }
        lastSavedRouteName = finalName
        onRouteSaved?(route)
        removeCheckpointFile()
        resetMetrics()
        return route
    }

    func discardRecording() {
        isRecording = false
        isPaused = false
        fastMovementStartedAt = nil
        stoppedSinceAt = nil
        removeCheckpointFile()
        resetMetrics()
    }

    func ingestLocation(_ location: CLLocation) {
        guard location.coordinate.latitude.isFinite,
              location.coordinate.longitude.isFinite,
              location.horizontalAccuracy >= 0,
              location.horizontalAccuracy <= 40.0 else { return }

        var speedKmh: Double
        if location.speed >= 0 && location.speed.isFinite {
            speedKmh = location.speed * 3.6
        } else if let prev = lastAcceptedLocation {
            let dt = location.timestamp.timeIntervalSince(prev.timestamp)
            if dt >= 0.4 {
                let derived = (location.distance(from: prev) / dt) * 3.6
                speedKmh = derived.isFinite ? max(0, min(250.0, derived)) : 0
            } else {
                speedKmh = 0
            }
        } else {
            speedKmh = 0
        }

        // Auto-record detection
        if !isRecording && autoRecordEnabled {
            if speedKmh > 15.0 {
                if let start = fastMovementStartedAt {
                    if location.timestamp.timeIntervalSince(start) >= 12.0 {
                        startRecording(terrain: .ruta)
                    }
                } else {
                    fastMovementStartedAt = location.timestamp
                }
            } else {
                fastMovementStartedAt = nil
            }
            return
        }

        guard isRecording && !isPaused else { return }

        // Auto-stop when idle for 5 min (only if autoRecord enabled)
        if autoRecordEnabled {
            if speedKmh < 3.0 {
                if let stopped = stoppedSinceAt {
                    if location.timestamp.timeIntervalSince(stopped) >= 300.0 && distanceMeters > 200 {
                        _ = finishAndSave()
                        return
                    }
                } else {
                    stoppedSinceAt = location.timestamp
                }
            } else {
                stoppedSinceAt = nil
            }
        }

        // Filter spike / redundant points / stationary GPS drift
        if let prev = lastAcceptedLocation {
            let deltaDist = location.distance(from: prev)
            let deltaTime = location.timestamp.timeIntervalSince(prev.timestamp)
            guard deltaTime >= 0.4, deltaDist.isFinite else { return }

            let impliedKmh = (deltaDist / deltaTime) * 3.6
            if impliedKmh > 260.0 { return } // Ignore impossible GPS jump

            if speedKmh < 2.0 && deltaDist < 10.0 {
                return
            }

            if deltaDist < 4.0 && deltaTime < 3.0 {
                return
            }

            distanceMeters += deltaDist
            if speedKmh > 3.5 || deltaDist > 3.0 {
                movingDurationSeconds += min(deltaTime, 15.0)
            }
        }

        let safeAltitude = location.altitude.isFinite ? location.altitude : 0
        if location.verticalAccuracy >= 0 && location.verticalAccuracy <= 30.0 && location.altitude.isFinite {
            if let prevAlt = lastAltitudeForGain {
                let gain = safeAltitude - prevAlt
                if gain >= 3.0 && gain < 120.0 {
                    elevationGainMeters += gain
                    lastAltitudeForGain = safeAltitude
                } else if gain <= -3.0 {
                    lastAltitudeForGain = safeAltitude
                }
            } else {
                lastAltitudeForGain = safeAltitude
            }
        }

        if speedKmh.isFinite && speedKmh > maxSpeedKmh && speedKmh <= 250.0 {
            maxSpeedKmh = speedKmh
        }

        let safeCourse = (location.course.isFinite && location.course >= 0) ? location.course : 0
        let point = TrackPoint(
            lat: location.coordinate.latitude,
            lon: location.coordinate.longitude,
            altitude: safeAltitude,
            speedKmh: speedKmh.isFinite ? max(0, speedKmh) : 0,
            course: safeCourse,
            horizontalAccuracy: location.horizontalAccuracy,
            timestamp: location.timestamp
        )
        livePoints.append(point)
        lastAcceptedLocation = location
        pointsSinceCheckpoint += 1
        if pointsSinceCheckpoint >= 20 || Date().timeIntervalSince(lastCheckpointAt) >= 30.0 {
            saveCheckpointNow()
        }
    }
}
