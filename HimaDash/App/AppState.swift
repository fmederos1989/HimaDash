import Foundation
import SwiftData
import CoreLocation
import UIKit

@MainActor
final class AppState: ObservableObject {
    let locationEngine = LocationEngine()
    let voiceService = VoiceAlertService()
    let radarEngine = RadarAlertEngine()
    let recorder = RouteRecorderService()
    let navigationEngine = NavigationEngine()
    let tripperManager = TripperDashManager()
    let overpassService = OverpassRadarService()
    let roadSpeedService = RoadSpeedLimitService()

    @Published var selectedTab: Int = 0
    @Published var showQuickReportSheet: Bool = false
    @Published var toastMessage: String?
    @Published var lastMapSnapshot: UIImage?

    private var cachedCameras: [SpeedCamera] = []
    private var modelContext: ModelContext?
    private var isWired = false

    func configure(modelContext: ModelContext) {
        self.modelContext = modelContext
        recorder.attach(modelContext: modelContext)
        refreshCameraCache()

        guard !isWired else { return }
        isWired = true

        radarEngine.attach(voiceService: voiceService)
        navigationEngine.attach(voiceService: voiceService)

        locationEngine.onLocationUpdate = { [weak self] location in
            guard let self else { return }
            self.recorder.ingestLocation(location)
            self.roadSpeedService.update(location: location)
            self.radarEngine.update(
                location: location,
                speedKmh: self.locationEngine.speedKmh,
                courseDegrees: self.locationEngine.courseDegrees,
                cameras: self.cachedCameras
            )
            self.navigationEngine.updateProgress(
                location: location,
                cameras: self.cachedCameras,
                radarEngine: self.radarEngine
            )
        }

        tripperManager.stateProvider = { [weak self] in
            guard let self else { return NavigationDisplayState() }
            return NavigationDisplayState(
                isNavigating: self.navigationEngine.isNavigating,
                destinationName: self.navigationEngine.destinationName,
                currentInstruction: self.navigationEngine.currentInstruction,
                maneuver: self.navigationEngine.currentManeuver,
                distanceToNextTurnMeters: self.navigationEngine.distanceToNextTurnMeters,
                remainingDistanceMeters: self.navigationEngine.remainingDistanceMeters,
                remainingTimeSeconds: self.navigationEngine.remainingTimeSeconds,
                currentStreetName: self.roadSpeedService.currentRoadName ?? self.navigationEngine.currentInstruction,
                speedLimitKmh: self.effectiveSpeedLimitKmh,
                isOverspeeding: self.isOverspeedingNow,
                speedKmh: self.locationEngine.speedKmh,
                courseDegrees: self.locationEngine.courseDegrees,
                altitudeMeters: self.locationEngine.altitudeMeters,
                latitude: self.locationEngine.currentLocation?.coordinate.latitude ?? -34.9011,
                longitude: self.locationEngine.currentLocation?.coordinate.longitude ?? -56.1645,
                isRecording: self.recorder.isRecording && !self.recorder.isPaused,
                recordedDistanceMeters: self.recorder.distanceMeters,
                recordedDurationSeconds: self.recorder.movingDurationSeconds,
                activeRadarAlert: self.radarEngine.activeAlert,
                nearestRadarDistanceMeters: self.radarEngine.nearestRadarDistanceMeters,
                displayMode: self.tripperManager.displayMode,
                mapZoomSpanLevel: self.tripperManager.mapZoomSpanLevel
            )
        }

        tripperManager.mapSnapshotProvider = { [weak self] in
            self?.lastMapSnapshot
        }

        tripperManager.onQuickReportRequested = { [weak self] in
            guard let self else { return }
            self.selectedTab = 0
            self.showQuickReportSheet = true
        }

        // Request location updates on startup
        locationEngine.requestPermissionAndStart()

        // Seed sample radars if database is empty on first launch
        seedInitialSampleIfEmpty()
    }

    func refreshCameraCache() {
        guard let modelContext else { return }
        let descriptor = FetchDescriptor<SpeedCamera>()
        cachedCameras = (try? modelContext.fetch(descriptor)) ?? []
    }

    func addUserReport(kind: CameraKind, speedLimitKmh: Int?, notes: String) {
        guard let modelContext else { return }
        let coord = locationEngine.currentLocation?.coordinate ?? CLLocationCoordinate2D(latitude: -34.9011, longitude: -56.1645)
        let dir = locationEngine.speedKmh > 10 ? locationEngine.courseDegrees : nil
        let name = speedLimitKmh.map { "\(kind.displayName) \($0) km/h" } ?? kind.displayName

        let cam = SpeedCamera(
            name: name,
            kind: kind,
            source: .userReport,
            latitude: coord.latitude,
            longitude: coord.longitude,
            speedLimitKmh: speedLimitKmh,
            directionDegrees: dir,
            notes: notes.isEmpty ? "Reportado desde la moto" : notes
        )
        modelContext.insert(cam)
        try? modelContext.save()
        refreshCameraCache()
        voiceService.playRadarChime(urgent: false)
        showToast("\(kind.displayName) guardado en el mapa")
    }

    @discardableResult
    func importCameras(_ dtos: [ImportedCameraDTO]) -> (added: Int, skipped: Int) {
        guard let modelContext else { return (0, 0) }
        refreshCameraCache()
        var existing = cachedCameras
        var added = 0
        var skipped = 0

        for dto in dtos {
            if GPXService.isDuplicate(lat: dto.latitude, lon: dto.longitude, externalID: dto.externalID, existing: existing) {
                skipped += 1
                continue
            }
            let cam = SpeedCamera(
                externalID: dto.externalID,
                name: dto.name,
                kind: dto.kind,
                source: dto.source,
                latitude: dto.latitude,
                longitude: dto.longitude,
                speedLimitKmh: dto.speedLimitKmh,
                directionDegrees: dto.directionDegrees,
                notes: dto.notes
            )
            modelContext.insert(cam)
            existing.append(cam)
            added += 1
        }

        if added > 0 {
            try? modelContext.save()
            refreshCameraCache()
        }
        return (added, skipped)
    }

    @discardableResult
    func loadUruguaySamplePack() -> (added: Int, skipped: Int) {
        guard let url = Bundle.main.url(forResource: "uruguay_sample_radars", withExtension: "gpx"),
              let data = try? Data(contentsOf: url) else {
            showToast("No se encontró el pack de Uruguay.")
            return (0, 0)
        }
        let parsed = GPXService.parseGPXWaypoints(data: data, source: .samplePack)
        let result = importCameras(parsed)
        showToast("Pack Demo UY: +\(result.added) radares cargados")
        return result
    }

    @discardableResult
    func loadArgentinaSamplePack() -> (added: Int, skipped: Int) {
        guard let url = Bundle.main.url(forResource: "argentina_sample_radars", withExtension: "gpx"),
              let data = try? Data(contentsOf: url) else {
            showToast("No se encontró el pack de ejemplo.")
            return (0, 0)
        }
        let parsed = GPXService.parseGPXWaypoints(data: data, source: .samplePack)
        let result = importCameras(parsed)
        showToast("Pack Demo AR: +\(result.added) radares cargados")
        return result
    }

    private func seedInitialSampleIfEmpty() {
        let key = "com.himadash.didSeedSampleRadars.uy.v1"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        if cachedCameras.isEmpty {
            _ = loadUruguaySamplePack()
        }
        UserDefaults.standard.set(true, forKey: key)
    }

    func showToast(_ message: String) {
        toastMessage = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if self.toastMessage == message {
                self.toastMessage = nil
            }
        }
    }

    var effectiveSpeedLimitKmh: Int? {
        RoadSpeedLimitMatcher.effectiveLimit(
            roadLimit: roadSpeedService.currentRoadLimitKmh,
            radarLimit: radarEngine.activeAlert?.speedLimitKmh
        )
    }

    var isOverspeedingNow: Bool {
        guard let limit = effectiveSpeedLimitKmh else { return false }
        return locationEngine.speedKmh > (Double(limit) + radarEngine.config.overspeedToleranceKmh)
    }

    func allCamerasSnapshot() -> [SpeedCamera] {
        cachedCameras
    }
}
