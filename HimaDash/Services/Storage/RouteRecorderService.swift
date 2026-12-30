import Foundation
import CoreLocation
import SwiftData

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

    private var lastAcceptedLocation: CLLocation?
    private var lastAltitudeForGain: Double?
    private var fastMovementStartedAt: Date?
    private var stoppedSinceAt: Date?
    private var activeTerrainTag: TerrainTag = .ruta
    private weak var modelContext: ModelContext?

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
        isPaused = false
        isRecording = true
    }

    func togglePause() {
        guard isRecording else { return }
        isPaused.toggle()
        if isPaused {
            lastAcceptedLocation = nil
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
    }

    @discardableResult
    func finishAndSave(name: String? = nil, terrain: TerrainTag? = nil, notes: String = "") -> RideRoute? {
        guard isRecording else { return nil }
        isRecording = false
        isPaused = false
        fastMovementStartedAt = nil
        stoppedSinceAt = nil

        guard livePoints.count >= 2, distanceMeters >= 15 else {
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

        let route = RideRoute.build(
            name: finalName,
            notes: notes,
            terrainTag: resolvedTerrain,
            points: livePoints,
            distanceMeters: distanceMeters,
            movingDurationSeconds: movingDurationSeconds,
            maxSpeedKmh: maxSpeedKmh,
            avgSpeedKmh: avgSpeedKmh,
            elevationGainMeters: elevationGainMeters
        )

        modelContext?.insert(route)
        try? modelContext?.save()
        lastSavedRouteName = finalName
        resetMetrics()
        return route
    }

    func discardRecording() {
        isRecording = false
        isPaused = false
        fastMovementStartedAt = nil
        stoppedSinceAt = nil
        resetMetrics()
    }

    func ingestLocation(_ location: CLLocation) {
        let speedKmh = location.speed >= 0 ? location.speed * 3.6 : 0
        guard location.horizontalAccuracy >= 0 && location.horizontalAccuracy <= 40.0 else { return }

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
            guard deltaTime >= 0.4 else { return }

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

        if location.verticalAccuracy >= 0 && location.verticalAccuracy <= 30.0 {
            if let prevAlt = lastAltitudeForGain {
                let gain = location.altitude - prevAlt
                if gain >= 3.0 && gain < 120.0 {
                    elevationGainMeters += gain
                    lastAltitudeForGain = location.altitude
                } else if gain <= -3.0 {
                    lastAltitudeForGain = location.altitude
                }
            } else {
                lastAltitudeForGain = location.altitude
            }
        }

        if speedKmh > maxSpeedKmh && speedKmh <= 250.0 {
            maxSpeedKmh = speedKmh
        }

        let point = TrackPoint(
            lat: location.coordinate.latitude,
            lon: location.coordinate.longitude,
            altitude: location.altitude,
            speedKmh: max(0, speedKmh),
            course: max(0, location.course),
            horizontalAccuracy: location.horizontalAccuracy,
            timestamp: location.timestamp
        )
        livePoints.append(point)
        lastAcceptedLocation = location
    }
}
