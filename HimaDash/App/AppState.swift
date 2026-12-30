import Foundation
import Combine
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
    let weatherService = WeatherService()
    let safetyService = SafetyService()
    let musicService = MusicControlService()
    let updateService = AppUpdateService()

    @Published var selectedTab: Int = 0
    @Published var showQuickReportSheet: Bool = false
    @Published var isPocketModeActive: Bool = false
    @Published var isPreparingOffline: Bool = false
    @Published var offlinePrepStatus: String?
    @Published var toastMessage: String?
    var lastMapSnapshot: UIImage?
    @Published var motorcycleOdometerKm: Double = {
        if UserDefaults.standard.object(forKey: "com.himadash.motoOdometerKm") != nil {
            return max(0, UserDefaults.standard.double(forKey: "com.himadash.motoOdometerKm"))
        }
        return 4218.0
    }() {
        didSet {
            UserDefaults.standard.set(motorcycleOdometerKm, forKey: "com.himadash.motoOdometerKm")
        }
    }

    private var cachedCameras: [SpeedCamera] = []
    private var modelContext: ModelContext?
    private var isWired = false
    private var isSceneActive: Bool = true
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var cancellables = Set<AnyCancellable>()

    init() {
        let forward: () -> Void = { [weak self] in
            self?.objectWillChange.send()
        }
        locationEngine.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        voiceService.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        radarEngine.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        recorder.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        navigationEngine.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        roadSpeedService.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        weatherService.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        safetyService.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        musicService.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        updateService.objectWillChange.sink { _ in forward() }.store(in: &cancellables)

        // Forward ONLY non-frame tripperManager properties so video/preview ticks never stall map gestures.
        tripperManager.$connectionState.dropFirst().sink { _ in forward() }.store(in: &cancellables)
        tripperManager.$displayMode.dropFirst().sink { _ in forward() }.store(in: &cancellables)
        tripperManager.$mapZoomSpanLevel.dropFirst().sink { _ in forward() }.store(in: &cancellables)
        tripperManager.$isWiFiAvailable.dropFirst().sink { _ in forward() }.store(in: &cancellables)
        tripperManager.$isBackgroundKeepAliveActive.dropFirst().sink { _ in forward() }.store(in: &cancellables)
        tripperManager.$actualFPS.dropFirst().sink { _ in forward() }.store(in: &cancellables)
        tripperManager.$config.dropFirst().sink { _ in forward() }.store(in: &cancellables)
    }

    func syncIdleTimer(isActive: Bool? = nil) {
        if let isActive {
            isSceneActive = isActive
        }
        let appIsActive = isSceneActive && UIApplication.shared.applicationState != .background
        let shouldKeepAwake = tripperManager.config.keepScreenAwake && appIsActive
        if shouldKeepAwake {
            // Toggle false -> true so UIKit reliably refreshes the idle-timer assertion
            // after cold launch, manual unlock, or returning from another app.
            UIApplication.shared.isIdleTimerDisabled = false
            UIApplication.shared.isIdleTimerDisabled = true
        } else {
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    func configure(modelContext: ModelContext) {
        self.modelContext = modelContext
        recorder.attach(modelContext: modelContext)
        refreshCameraCache()

        guard !isWired else {
            syncIdleTimer()
            return
        }
        isWired = true

        tripperManager.onConfigUpdated = { [weak self] in
            self?.syncIdleTimer()
        }
        let didBecomeActive = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncIdleTimer(isActive: true)
            }
        }
        let didEnterBackground = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncIdleTimer(isActive: false)
            }
        }
        lifecycleObservers = [didBecomeActive, didEnterBackground]
        syncIdleTimer()

        radarEngine.attach(voiceService: voiceService)
        navigationEngine.attach(voiceService: voiceService)
        voiceService.shouldKeepAudioSessionActive = { [weak self] in
            self?.tripperManager.isBackgroundKeepAliveActive == true
        }
        recorder.onRouteSaved = { [weak self] saved in
            guard let self else { return }
            let km = saved.distanceMeters / 1000.0
            if km.isFinite && km > 0 {
                self.motorcycleOdometerKm += km
            }
        }
        safetyService.onSpeakAlert = { [weak self] msg in
            self?.voiceService.speak(msg, force: true)
        }
        safetyService.currentSpeedProvider = { [weak self] in
            self?.locationEngine.speedKmh ?? 0
        }
        safetyService.currentLocationProvider = { [weak self] in
            self?.locationEngine.currentLocation?.coordinate
        }

        locationEngine.isNavigationActive = navigationEngine.isNavigating
        navigationEngine.$isNavigating.dropFirst().sink { [weak self] isNav in
            guard let self else { return }
            self.syncBackgroundLocationTracking()
            self.locationEngine.isNavigationActive = isNav
            if isNav {
                self.locationEngine.alignHeadingToRouteIfStationary(self.navigationEngine.activeRouteCoordinates)
            }
        }.store(in: &cancellables)
        recorder.$isRecording.dropFirst().sink { [weak self] _ in
            self?.syncBackgroundLocationTracking()
        }.store(in: &cancellables)
        recorder.$autoRecordEnabled.dropFirst().sink { [weak self] _ in
            self?.syncBackgroundLocationTracking()
        }.store(in: &cancellables)
        tripperManager.$connectionState.dropFirst().sink { [weak self] _ in
            self?.syncBackgroundLocationTracking()
        }.store(in: &cancellables)
        syncBackgroundLocationTracking()

        locationEngine.onLocationUpdate = { [weak self] location in
            guard let self else { return }
            if !self.locationEngine.isSimulating {
                self.recorder.ingestLocation(location)
            }
            self.roadSpeedService.update(location: location)
            self.radarEngine.update(
                location: location,
                speedKmh: self.locationEngine.speedKmh,
                courseDegrees: self.locationEngine.courseDegrees,
                cameras: self.cachedCameras,
                routeCoordinates: self.navigationEngine.activeRouteCoordinates
            )
            let wasArrived = self.navigationEngine.hasArrived
            self.navigationEngine.updateProgress(
                location: location,
                cameras: self.cachedCameras,
                radarEngine: self.radarEngine
            )
            if !wasArrived && self.navigationEngine.hasArrived {
                if self.locationEngine.isSimulating {
                    self.locationEngine.stopSimulation()
                }
                self.showToast("Llegaste a \(self.navigationEngine.destinationName)")
            }
            // Keep background CPU tile map synced with cached active route/GPX coordinates
            self.tripperManager.tileMapRenderer.activeRouteCoordinates = self.navigationEngine.activeRouteCoordinates
            Task {
                await self.weatherService.refreshCurrent(at: location.coordinate)
            }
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

        tripperManager.temperatureProvider = { [weak self] in
            self?.weatherService.currentWeather.map { Int($0.temperatureC.rounded()) }
        }

        UIDevice.current.isBatteryMonitoringEnabled = true

        tripperManager.onQuickReportRequested = { [weak self] in
            guard let self else { return }
            self.selectedTab = 0
            self.showQuickReportSheet = true
        }

        tripperManager.onCancelNavigationRequested = { [weak self] in
            guard let self else { return }
            if self.navigationEngine.isNavigating || self.locationEngine.isSimulating {
                self.navigationEngine.stopNavigation()
                self.locationEngine.stopSimulation()
                self.voiceService.speak("Recorrido cancelado.", force: true)
                self.showToast("Recorrido cancelado desde el manillar")
            }
        }

        // Request location updates on startup
        locationEngine.requestPermissionAndStart()

        // Seed sample radars and default Himalayan 450 maintenance items if empty
        seedInitialSampleIfEmpty()
        seedDefaultGarageIfEmpty()

        // Silently check SideStore/AltStore source for updates (throttled to every 6h)
        Task { [weak self] in
            await self?.updateService.checkForUpdates(manual: false)
        }
    }

    func refreshCameraCache() {
        guard let modelContext else { return }
        let descriptor = FetchDescriptor<SpeedCamera>()
        cachedCameras = (try? modelContext.fetch(descriptor)) ?? []
        tripperManager.tileMapRenderer.cameraMarkers = cachedCameras
            .filter { $0.isEnabled }
            .map { (coord: $0.coordinate, limit: $0.speedLimitKmh, colorHex: $0.kind.colorHex) }
    }

    private func seedDefaultGarageIfEmpty() {
        guard let modelContext else { return }
        let existing = (try? modelContext.fetch(FetchDescriptor<MaintenanceItem>())) ?? []
        if existing.isEmpty {
            for item in MaintenanceItem.defaultHimalayan450Items(currentOdoKm: motorcycleOdometerKm) {
                modelContext.insert(item)
            }
            try? modelContext.save()
        }
        let favs = (try? modelContext.fetch(FetchDescriptor<FavoritePlace>())) ?? []
        if favs.isEmpty {
            modelContext.insert(FavoritePlace(name: "Casa", iconName: "house.fill", latitude: -34.9011, longitude: -56.1645))
            modelContext.insert(FavoritePlace(name: "Taller RE", iconName: "wrench.and.screwdriver.fill", latitude: -34.8920, longitude: -56.1229))
            try? modelContext.save()
        }
    }

    func prepareRouteOffline(coords: [CLLocationCoordinate2D]) {
        guard !isPreparingOffline, !coords.isEmpty else { return }
        isPreparingOffline = true
        offlinePrepStatus = "Descargando mapas y radares…"
        Task {
            let tiles = await tripperManager.tileMapRenderer.prefetchTiles(along: coords, zoom: 14)
            roadSpeedService.prefetch(around: coords)
            if let mid = coords.dropFirst(coords.count / 2).first {
                if let osmRadars = try? await overpassService.fetchSpeedCameras(around: mid, halfSpanDegrees: 0.45) {
                    _ = importCameras(osmRadars)
                }
            }
            if let last = coords.last {
                await weatherService.refreshDestination(at: last)
            }
            offlinePrepStatus = "Listo offline (\(tiles) tiles nuevos + radares)"
            isPreparingOffline = false
            showToast("Ruta lista offline para bloquear el cel")
        }
    }

    func syncBackgroundLocationTracking() {
        let needed = navigationEngine.isNavigating
            || recorder.isRecording
            || recorder.autoRecordEnabled
            || tripperManager.connectionState.isActive
        locationEngine.setBackgroundTrackingEnabled(needed)
    }

    func addUserReport(
        kind: CameraKind,
        speedLimitKmh: Int?,
        notes: String,
        coordinate: CLLocationCoordinate2D? = nil,
        directionDegrees: Double? = nil
    ) {
        guard let modelContext else { return }
        guard let coord = coordinate ?? locationEngine.currentLocation?.coordinate else {
            showToast("Esperando señal GPS para guardar alerta")
            return
        }
        let dir = directionDegrees ?? (locationEngine.speedKmh >= 5 ? locationEngine.courseDegrees : nil)
        let name = speedLimitKmh.map { "\(kind.displayName) \($0) km/h" } ?? kind.displayName
        let cleanNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)

        let cam = SpeedCamera(
            name: name,
            kind: kind,
            source: .userReport,
            latitude: coord.latitude,
            longitude: coord.longitude,
            speedLimitKmh: speedLimitKmh,
            directionDegrees: dir,
            notes: cleanNotes.isEmpty ? "Reportado desde la moto" : cleanNotes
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
            if GPXService.isDuplicate(
                lat: dto.latitude,
                lon: dto.longitude,
                externalID: dto.externalID,
                existing: existing,
                kind: dto.kind,
                directionDegrees: dto.directionDegrees
            ) {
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
            radarLimit: radarEngine.activeAlert?.speedLimitKmh,
            isRoadLimitEstimated: roadSpeedService.isEstimatedFallback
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
