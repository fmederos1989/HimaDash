import Foundation
import Combine
import SwiftData
import CoreLocation
import UIKit

struct PendingIncomingFile: Identifiable {
    enum Kind {
        case gpx(track: ImportedTrackDTO?, cameras: [ImportedCameraDTO])
        case csv(cameras: [ImportedCameraDTO])
        case backup(HimaDashBackup)
    }
    let id = UUID()
    let filename: String
    let kind: Kind
}

struct UruguayRadarSyncReport: Sendable {
    let added: Int
    let updated: Int
    let skipped: Int
    let mtopCount: Int
    let imCount: Int
    let osmCount: Int
    let errors: [String]
}

@MainActor
final class AppState: ObservableObject {
    let locationEngine = LocationEngine()
    let voiceService = VoiceAlertService()
    let radarEngine = RadarAlertEngine()
    let recorder = RouteRecorderService()
    let navigationEngine = NavigationEngine()
    let tripperManager = TripperDashManager()
    let overpassService = OverpassRadarService()
    let uruguayOfficialRadarService = UruguayOfficialRadarService()
    let roadSpeedService = RoadSpeedLimitService()
    let weatherService = WeatherService()
    let safetyService = SafetyService()
    let updateService = AppUpdateService()
    let tollMonitor = TollAlertMonitor()
    let maintenanceNotificationService = MaintenanceNotificationService()
    let voiceSearchService = VoiceSearchService()
    let documentVault = BikeDocumentVault()

    @Published var selectedTab: Int = 0
    @Published var showQuickReportSheet: Bool = false
    @Published var quickReportOverrideCoordinate: CLLocationCoordinate2D?
    @Published var pendingIncomingFile: PendingIncomingFile?
    @Published var parkedBikeLocation: ParkedBikeLocation? = ParkedBikeLocation.load()
    @Published var isPocketModeActive: Bool = false
    @Published var isPreparingOffline: Bool = false
    @Published var offlinePrepStatus: String?
    @Published var isSyncingUruguayRadars: Bool = false
    @Published var lastUruguayRadarSyncDate: Date? = UserDefaults.standard.object(forKey: "com.himadash.lastUruguayRadarSync") as? Date
    @Published var toastMessage: String?
    @Published var mapDisplayTheme: MapDisplayTheme = {
        let raw = UserDefaults.standard.string(forKey: "com.himadash.mapDisplayTheme") ?? ""
        return MapDisplayTheme(rawValue: raw) ?? .dark
    }() {
        didSet {
            UserDefaults.standard.set(mapDisplayTheme.rawValue, forKey: "com.himadash.mapDisplayTheme")
        }
    }
    var isDaySunModeActive: Bool {
        mapDisplayTheme.isDaylightActive()
    }
    var lastMapSnapshot: UIImage?
    @Published var motorcycleOdometerKm: Double = {
        if UserDefaults.standard.object(forKey: "com.himadash.motoOdometerKm") != nil {
            return max(0, UserDefaults.standard.double(forKey: "com.himadash.motoOdometerKm"))
        }
        return 0.0
    }() {
        didSet {
            UserDefaults.standard.set(motorcycleOdometerKm, forKey: "com.himadash.motoOdometerKm")
            if isWired {
                syncMaintenanceNotifications()
            }
        }
    }

    private var cachedCameras: [SpeedCamera] = []
    private var modelContext: ModelContext?
    private var isWired = false
    private var isSceneActive: Bool = true
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var cancellables = Set<AnyCancellable>()
    private var hasSpokenLowFuelAlertThisRide = false
    private var lastLowFuelCheckAt: Date = .distantPast
    private var lastLowFuelCheckOdoKm: Double = -1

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
        updateService.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        tollMonitor.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        maintenanceNotificationService.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        voiceSearchService.objectWillChange.sink { _ in forward() }.store(in: &cancellables)
        documentVault.objectWillChange.sink { _ in forward() }.store(in: &cancellables)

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
        syncRideTelemetryNeed()
    }

    private func syncRideTelemetryNeed() {
        let needed = recorder.isRecording || navigationEngine.isNavigating || (isSceneActive && locationEngine.speedKmh >= 5.0)
        safetyService.isRideTelemetryNeeded = needed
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
                self?.recorder.saveCheckpointNow()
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
        voiceSearchService.onAudioSessionShouldRestore = { [weak self] in
            self?.syncRideTelemetryNeed()
        }
        recorder.onRecordingStarted = { [weak self] in
            self?.safetyService.resetRideTelemetryPeaks()
            self?.syncRideTelemetryNeed()
        }
        recorder.peakTelemetryProvider = { [weak self] in
            guard let s = self?.safetyService else { return (0, 0, 1.0) }
            return (s.maxLeftLeanDegrees, s.maxRightLeanDegrees, s.maxGForce)
        }
        recorder.onRouteSaved = { [weak self] saved in
            guard let self else { return }
            let km = saved.distanceMeters / 1000.0
            if km.isFinite && km > 0 {
                self.motorcycleOdometerKm += km
            }
            if let lastPt = saved.decodeTrackPoints().last {
                self.saveParkedBike(coordinate: lastPt.clCoordinate, note: "Fin de \(saved.name)", automatic: true)
            }
            self.syncRideTelemetryNeed()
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
            self.syncRideTelemetryNeed()
            self.locationEngine.isNavigationActive = isNav
            if isNav {
                self.locationEngine.alignHeadingToRouteIfStationary(self.navigationEngine.activeRouteCoordinates)
                if let origin = self.locationEngine.currentLocation?.coordinate,
                   self.navigationEngine.activeRouteCoordinates.count >= 2 {
                    let routeCoords = self.navigationEngine.activeRouteCoordinates
                    let cams = self.allCamerasSnapshot()
                    Task { [weak self] in
                        guard let self else { return }
                        await self.navigationEngine.refreshFuelStopsAlongRoute(
                            coords: routeCoords,
                            from: origin,
                            knownFuelCameras: cams
                        )
                        self.checkLowFuelReserveIfNeeded(forceRouteCheck: true)
                    }
                } else {
                    self.checkLowFuelReserveIfNeeded(forceRouteCheck: true)
                }
            } else {
                self.weatherService.clearRouteWeather()
            }
        }.store(in: &cancellables)
        navigationEngine.$routeGeneration.dropFirst().sink { [weak self] _ in
            guard let self else { return }
            self.tripperManager.tileMapRenderer.activeRouteCoordinates = self.navigationEngine.activeRouteCoordinates
        }.store(in: &cancellables)
        recorder.$isRecording.dropFirst().sink { [weak self] _ in
            self?.syncBackgroundLocationTracking()
            self?.syncRideTelemetryNeed()
        }.store(in: &cancellables)
        recorder.$autoRecordEnabled.dropFirst().sink { [weak self] _ in
            self?.syncBackgroundLocationTracking()
        }.store(in: &cancellables)
        tripperManager.$connectionState.dropFirst().sink { [weak self] _ in
            self?.syncBackgroundLocationTracking()
        }.store(in: &cancellables)
        syncBackgroundLocationTracking()
        syncRideTelemetryNeed()

        locationEngine.onLocationUpdate = { [weak self] location in
            guard let self else { return }
            if !self.locationEngine.isSimulating {
                self.recorder.ingestLocation(location)
            }
            self.syncRideTelemetryNeed()
            self.roadSpeedService.update(location: location)
            self.radarEngine.update(
                location: location,
                speedKmh: self.locationEngine.speedKmh,
                courseDegrees: self.locationEngine.courseDegrees,
                cameras: self.cachedCameras,
                routeCoordinates: self.navigationEngine.activeRouteCoordinates
            )
            let hasNearbyTollPoint = self.cachedCameras.contains {
                $0.isEnabled && $0.kind == .tollBooth && GeoMath.haversineDistance($0.coordinate, location.coordinate) < 950
            }
            self.tollMonitor.update(
                location: location.coordinate,
                courseDegrees: self.locationEngine.courseDegrees,
                speedKmh: self.locationEngine.speedKmh,
                routeCoordinates: self.navigationEngine.activeRouteCoordinates,
                voiceService: self.voiceService,
                suppressVoice: !self.radarEngine.config.enableAttentionPointAlerts || hasNearbyTollPoint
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
            self.checkLowFuelReserveIfNeeded()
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
                mapZoomSpanLevel: self.tripperManager.mapZoomSpanLevel,
                isDaySunMode: self.isDaySunModeActive,
                dashMapStyle: self.tripperManager.config.dashMapStyle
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

        tripperManager.onProjectionEnded = { [weak self] in
            guard let self else { return }
            if let coord = self.locationEngine.currentLocation?.coordinate {
                self.saveParkedBike(coordinate: coord, note: "Al desconectar Tripper Dash", automatic: true)
                self.showToast("Ubicación de moto estacionada guardada")
            }
        }

        // Request location updates on startup
        locationEngine.requestPermissionAndStart()

        // Seed sample radars and default Himalayan 450 maintenance items if empty
        seedInitialSampleIfEmpty()
        seedDefaultGarageIfEmpty()
        recorder.checkForInterruptedRecording()
        syncMaintenanceNotifications()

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
            .map { (coord: $0.coordinate, limit: $0.speedLimitKmh, colorHex: $0.kind.colorHex, kind: $0.kind) }
    }

    private func seedDefaultGarageIfEmpty() {
        guard let modelContext else { return }
        let existing = (try? modelContext.fetch(FetchDescriptor<MaintenanceItem>())) ?? []
        if existing.isEmpty {
            for item in MaintenanceItem.defaultHimalayan450Items(currentOdoKm: 0) {
                modelContext.insert(item)
            }
            try? modelContext.save()
        }

        let migrationKey = "com.himadash.migratedCleanMaintenanceBaseline.v1"
        if !UserDefaults.standard.bool(forKey: migrationKey) {
            let existingRecords = (try? modelContext.fetch(FetchDescriptor<MaintenanceRecord>())) ?? []
            let recordItemIDs = Set(existingRecords.map(\.maintenanceItemID))
            let defaultTitles = Set(MaintenanceItem.defaultHimalayan450Items(currentOdoKm: 0).map(\.title))
            var didMutate = false

            for item in existing {
                if recordItemIDs.contains(item.id) {
                    if !item.hasRecordedService {
                        item.hasRecordedService = true
                        didMutate = true
                    }
                } else if defaultTitles.contains(item.title) {
                    if item.hasRecordedService || item.lastDoneKm != 0 || item.dueDate != nil {
                        item.lastDoneKm = 0
                        item.dueDate = nil
                        item.hasRecordedService = false
                        didMutate = true
                    }
                }
            }

            if abs(motorcycleOdometerKm - 4218.0) < 0.01 {
                let fuelLogs = (try? modelContext.fetch(FetchDescriptor<FuelLogEntry>())) ?? []
                let routes = (try? modelContext.fetch(FetchDescriptor<RideRoute>())) ?? []
                if existingRecords.isEmpty && fuelLogs.isEmpty && routes.isEmpty {
                    motorcycleOdometerKm = 0
                }
            }

            if didMutate {
                try? modelContext.save()
            }
            UserDefaults.standard.set(true, forKey: migrationKey)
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
            let tiles15 = await tripperManager.tileMapRenderer.prefetchTiles(along: coords, zoom: 15)
            let tiles14 = await tripperManager.tileMapRenderer.prefetchTiles(along: coords, zoom: 14)
            let tiles = tiles15 + tiles14
            roadSpeedService.prefetch(around: coords)
            if let mid = coords.dropFirst(coords.count / 2).first {
                if let osmRadars = try? await overpassService.fetchSpeedCameras(around: mid, halfSpanDegrees: 0.45) {
                    _ = importCameras(osmRadars)
                }
                if let osmHazards = try? await overpassService.fetchRoadHazardsAndAttentionPoints(around: mid, halfSpanDegrees: 0.25) {
                    _ = importCameras(osmHazards)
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
        let res = importCamerasDetailed(dtos, mergeThresholdMeters: 45.0)
        return (res.added, res.skipped + res.updated)
    }

    @discardableResult
    func importCamerasDetailed(
        _ dtos: [ImportedCameraDTO],
        mergeThresholdMeters: Double = 55.0
    ) -> (added: Int, updated: Int, skipped: Int) {
        guard let modelContext else { return (0, 0, dtos.count) }
        refreshCameraCache()
        var existing = cachedCameras
        var added = 0
        var updated = 0
        var skipped = 0

        for dto in dtos {
            if let existingCam = GPXService.findDuplicate(
                lat: dto.latitude,
                lon: dto.longitude,
                externalID: dto.externalID,
                existing: existing,
                thresholdMeters: mergeThresholdMeters,
                kind: dto.kind,
                directionDegrees: dto.directionDegrees,
                allowCrossEnforcementMerge: true
            ) {
                var didChange = false
                if existingCam.source != .userReport {
                    if existingCam.speedLimitKmh == nil, let newLimit = dto.speedLimitKmh {
                        existingCam.speedLimitKmh = newLimit
                        didChange = true
                    }
                    if existingCam.directionDegrees == nil, let newDir = dto.directionDegrees {
                        existingCam.directionDegrees = newDir
                        didChange = true
                    }
                    if existingCam.externalID == nil, let newExt = dto.externalID {
                        existingCam.externalID = newExt
                        didChange = true
                    }
                    if dto.source == .officialUY && existingCam.source != .officialUY {
                        let wasSampleOrOSM = (existingCam.source == .samplePack || existingCam.name.hasSuffix("(OSM)"))
                        existingCam.source = .officialUY
                        if wasSampleOrOSM && !dto.name.isEmpty {
                            existingCam.name = dto.name
                        }
                        if !dto.notes.isEmpty && !existingCam.notes.contains(dto.notes) {
                            existingCam.notes = existingCam.notes.isEmpty ? dto.notes : "\(existingCam.notes) • \(dto.notes)"
                        }
                        didChange = true
                    }
                }
                if didChange {
                    updated += 1
                } else {
                    skipped += 1
                }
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

        if added > 0 || updated > 0 {
            try? modelContext.save()
            refreshCameraCache()
        }
        return (added, updated, skipped)
    }

    func syncAllUruguayRadars() async -> UruguayRadarSyncReport {
        guard !isSyncingUruguayRadars else {
            return UruguayRadarSyncReport(added: 0, updated: 0, skipped: 0, mtopCount: 0, imCount: 0, osmCount: 0, errors: ["Sincronización ya en curso"])
        }
        isSyncingUruguayRadars = true
        defer { isSyncingUruguayRadars = false }

        let officialService = uruguayOfficialRadarService
        let osmService = overpassService

        let imTask = Task { () -> Result<[ImportedCameraDTO], Error> in
            do { return .success(try await officialService.fetchMontevideoFixedRadars()) }
            catch { return .failure(error) }
        }
        let mtopTask = Task { () -> Result<[ImportedCameraDTO], Error> in
            do { return .success(try await officialService.fetchMTOPRouteRadars()) }
            catch { return .failure(error) }
        }
        let osmTask = Task { () -> Result<[ImportedCameraDTO], Error> in
            do { return .success(try await osmService.fetchAllUruguayCameras()) }
            catch { return .failure(error) }
        }

        let imRes = await imTask.value
        let mtopRes = await mtopTask.value
        let osmRes = await osmTask.value

        var errors: [String] = []
        var imDTOs: [ImportedCameraDTO] = []
        var mtopDTOs: [ImportedCameraDTO] = []
        var osmDTOs: [ImportedCameraDTO] = []

        switch imRes {
        case .success(let list): imDTOs = list
        case .failure(let err): errors.append("IM Montevideo: \(err.localizedDescription)")
        }
        switch mtopRes {
        case .success(let list): mtopDTOs = list
        case .failure(let err): errors.append("MTOP: \(err.localizedDescription)")
        }
        switch osmRes {
        case .success(let list): osmDTOs = list
        case .failure(let err): errors.append("OSM: \(err.localizedDescription)")
        }

        // Order matters: official IM + MTOP names first, then OSM enriches speed/direction & adds interior cameras
        var added = 0
        var updated = 0
        var skipped = 0
        for batch in [imDTOs, mtopDTOs, osmDTOs] where !batch.isEmpty {
            let r = importCamerasDetailed(batch, mergeThresholdMeters: 60.0)
            added += r.added
            updated += r.updated
            skipped += r.skipped
        }

        let tollAdded = syncUruguayTollAttentionPoints()
        added += tollAdded

        if !imDTOs.isEmpty || !mtopDTOs.isEmpty || !osmDTOs.isEmpty {
            let now = Date()
            lastUruguayRadarSyncDate = now
            UserDefaults.standard.set(now, forKey: "com.himadash.lastUruguayRadarSync")
            if added > 0 {
                showToast("Uruguay: +\(added) radares nuevos")
            } else if updated > 0 {
                showToast("Base Uruguay al día (\(updated) actualizados)")
            } else {
                showToast("Base Uruguay al día")
            }
        } else {
            showToast("Sin conexión para actualizar radares")
        }

        return UruguayRadarSyncReport(
            added: added,
            updated: updated,
            skipped: skipped,
            mtopCount: mtopDTOs.count,
            imCount: imDTOs.count,
            osmCount: osmDTOs.count,
            errors: errors
        )
    }

    @discardableResult
    func syncUruguayTollAttentionPoints() -> Int {
        let dtos = UruguayTollCatalog.allBooths.map { booth in
            ImportedCameraDTO(
                externalID: booth.id,
                name: "Peaje \(booth.name) (\(booth.routeName))",
                kind: .tollBooth,
                source: .officialUY,
                latitude: booth.latitude,
                longitude: booth.longitude,
                speedLimitKmh: nil,
                directionDegrees: nil,
                notes: "\(booth.routeName) • \(booth.formattedKm)"
            )
        }
        return importCamerasDetailed(dtos, mergeThresholdMeters: 120.0).added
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
        showToast("Pack Uruguay: +\(result.added) radares cargados")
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
        let v1Key = "com.himadash.didSeedSampleRadars.uy.v1"
        let v2Key = "com.himadash.didSeedFullUruguayRadars.v2"
        if !UserDefaults.standard.bool(forKey: v1Key) {
            if cachedCameras.isEmpty {
                _ = loadUruguaySamplePack()
            }
            UserDefaults.standard.set(true, forKey: v1Key)
            UserDefaults.standard.set(true, forKey: v2Key)
            return
        }
        // One-time upgrade for existing installs to merge the full offline Uruguay pack without duplicating or touching user reports
        if !UserDefaults.standard.bool(forKey: v2Key) {
            _ = loadUruguaySamplePack()
            UserDefaults.standard.set(true, forKey: v2Key)
        }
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

    func syncMaintenanceNotifications() {
        guard let modelContext else { return }
        let items = (try? modelContext.fetch(FetchDescriptor<MaintenanceItem>())) ?? []
        maintenanceNotificationService.syncNotifications(items: items, currentOdometerKm: motorcycleOdometerKm)
    }

    var liveOdometerKm: Double {
        motorcycleOdometerKm + (recorder.isRecording ? recorder.distanceMeters / 1000.0 : 0)
    }

    func currentTankRangeStatus() -> GarageStats.TankRangeStatus {
        guard let modelContext else {
            return GarageStats.remainingTankStatus(currentOdometerKm: liveOdometerKm, entries: [])
        }
        let entries = (try? modelContext.fetch(FetchDescriptor<FuelLogEntry>())) ?? []
        return GarageStats.remainingTankStatus(currentOdometerKm: liveOdometerKm, entries: entries)
    }

    func saveParkedBike(
        coordinate: CLLocationCoordinate2D? = nil,
        note: String = "",
        photoData: Data? = nil,
        automatic: Bool = false
    ) {
        guard let coord = coordinate ?? locationEngine.currentLocation?.coordinate,
              coord.latitude.isFinite, coord.longitude.isFinite else {
            if !automatic {
                showToast("Esperando señal GPS para guardar ubicación")
            }
            return
        }
        var photoName = parkedBikeLocation?.photoFileName
        if let photoData {
            ParkedBikeLocation.deletePhoto(named: photoName)
            photoName = ParkedBikeLocation.savePhotoData(photoData)
        } else if !automatic && coordinate == nil {
            ParkedBikeLocation.deletePhoto(named: photoName)
            photoName = nil
        }
        let cleanNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let saved = ParkedBikeLocation(
            latitude: coord.latitude,
            longitude: coord.longitude,
            savedAt: Date(),
            note: cleanNote,
            photoFileName: photoName,
            isAutomatic: automatic
        )
        ParkedBikeLocation.save(saved)
        parkedBikeLocation = saved
    }

    func clearParkedBike() {
        ParkedBikeLocation.clear()
        parkedBikeLocation = nil
        showToast("Pin de estacionamiento borrado")
    }

    func markActiveAlertGone(_ alert: ActiveRadarAlert) {
        radarEngine.dismissCameraForSession(id: alert.cameraID)
        if let cam = cachedCameras.first(where: { $0.id == alert.cameraID }) {
            let canDisablePersistently = cam.source == .userReport ||
                cam.kind == .mobileRadar ||
                cam.kind == .policeControl ||
                cam.kind == .hazard
            if canDisablePersistently {
                cam.isEnabled = false
                try? modelContext?.save()
                refreshCameraCache()
                showToast("\(alert.kind.displayName) marcado como 'ya no está'")
                return
            }
        }
        showToast("Alerta silenciada en este viaje")
    }

    private func checkLowFuelReserveIfNeeded(forceRouteCheck: Bool = false) {
        guard navigationEngine.isNavigating || recorder.isRecording else { return }
        let now = Date()
        let odo = liveOdometerKm
        let movedEnough = lastLowFuelCheckOdoKm < 0 || abs(odo - lastLowFuelCheckOdoKm) >= 0.5
        guard forceRouteCheck || movedEnough || now.timeIntervalSince(lastLowFuelCheckAt) >= 30.0 else { return }
        lastLowFuelCheckAt = now
        lastLowFuelCheckOdoKm = odo

        let status = currentTankRangeStatus()
        guard status.hasFuelBaseline else { return }
        let routeShortfall = navigationEngine.isNavigating && RouteFuelAdvisor.needsFuelForRoute(
            remainingRangeKm: status.estimatedRemainingKm,
            routeDistanceMeters: navigationEngine.remainingDistanceMeters,
            hasFuelBaseline: true
        )
        if status.estimatedRemainingKm >= 80.0 && !routeShortfall {
            hasSpokenLowFuelAlertThisRide = false
            return
        }
        if status.estimatedRemainingKm > 0 && (status.estimatedRemainingKm <= 60.0 || routeShortfall) && !hasSpokenLowFuelAlertThisRide {
            hasSpokenLowFuelAlertThisRide = true
            let km = Int(status.estimatedRemainingKm.rounded())
            if let nextStop = navigationEngine.fuelStopsOnRoute.first {
                let aheadText = VoiceAlertService.formatSpokenDistance(nextStop.distanceAheadMeters)
                showToast("Autonomía ~\(km) km • Próx. \(nextStop.name) en \(GeoMath.formatDistanceCompact(nextStop.distanceAheadMeters))")
                voiceService.speak(
                    "Atención, tu autonomía estimada es de \(km) kilómetros. Próxima estación \(nextStop.name) en \(aheadText).",
                    force: false,
                    minCooldown: 8.0,
                    priority: .high
                )
            } else {
                showToast(routeShortfall ? "No llegás con nafta • ~\(km) km rest." : "Reserva estimada: ~\(km) km")
                voiceService.speak(
                    "Atención, te quedan aproximadamente \(km) kilómetros de autonomía en el tanque.",
                    force: false,
                    minCooldown: 8.0,
                    priority: .high
                )
            }
        }
    }

    func cycleMapDisplayTheme() {
        mapDisplayTheme = mapDisplayTheme.next
        showToast("Mapa: \(mapDisplayTheme.displayName)")
    }

    func handleIncomingFile(_ url: URL) {
        let secured = url.startAccessingSecurityScopedResource()
        defer { if secured { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        let filename = url.lastPathComponent
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            showToast("No se pudo leer '\(filename)'")
            return
        }

        if ext == "gpx" {
            let track = GPXService.parseGPXTrack(data: data)
            let cams = GPXService.parseGPXWaypoints(data: data, source: .importedGPX)
            if track == nil && cams.isEmpty {
                showToast("El archivo GPX no contiene ruta ni radares válidos.")
                return
            }
            if track != nil && !cams.isEmpty {
                pendingIncomingFile = PendingIncomingFile(filename: filename, kind: .gpx(track: track, cameras: cams))
            } else if let track {
                selectedTab = 0
                navigationEngine.startFollowingGPXTrack(track)
                locationEngine.setBackgroundTrackingEnabled(true)
                prepareRouteOffline(coords: track.coordinates)
                showToast("Siguiendo traza GPX: \(track.name)")
            } else {
                let res = importCameras(cams)
                selectedTab = 3
                showToast("GPX importado: +\(res.added) radares")
            }
        } else if ext == "csv" {
            let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
            let cams = GPXService.parseCSVRadars(text: text)
            guard !cams.isEmpty else {
                showToast("No se encontraron radares válidos en '\(filename)'.")
                return
            }
            let res = importCameras(cams)
            selectedTab = 3
            showToast("CSV importado: +\(res.added) radares")
        } else if ext == "json" {
            guard let backup = try? BackupService.decodeBackup(from: data) else {
                showToast("El archivo JSON no es un backup válido de HimaDash.")
                return
            }
            pendingIncomingFile = PendingIncomingFile(filename: filename, kind: .backup(backup))
        } else {
            showToast("Formato no soportado: .\(ext)")
        }
    }

    func applyIncomingFileChoice(followTrack: Bool, importCamerasFlag: Bool) {
        guard let pending = pendingIncomingFile else { return }
        pendingIncomingFile = nil
        switch pending.kind {
        case .gpx(let track, let cameras):
            if importCamerasFlag && !cameras.isEmpty {
                let res = importCameras(cameras)
                showToast("GPX: +\(res.added) radares cargados")
            }
            if followTrack, let track {
                selectedTab = 0
                navigationEngine.startFollowingGPXTrack(track)
                locationEngine.setBackgroundTrackingEnabled(true)
                prepareRouteOffline(coords: track.coordinates)
            } else if importCamerasFlag && !followTrack {
                selectedTab = 3
            }
        case .csv(let cameras):
            if importCamerasFlag {
                let res = importCameras(cameras)
                selectedTab = 3
                showToast("CSV: +\(res.added) radares cargados")
            }
        case .backup:
            break
        }
    }

    func confirmIncomingBackupRestore() {
        guard let pending = pendingIncomingFile,
              case .backup(let backup) = pending.kind,
              let modelContext else {
            pendingIncomingFile = nil
            return
        }
        pendingIncomingFile = nil
        do {
            let summary = try BackupService.importBackup(
                backup,
                into: modelContext,
                currentOdometerKm: motorcycleOdometerKm,
                onOdometerUpdate: { [weak self] newOdo in
                    self?.motorcycleOdometerKm = newOdo
                },
                onFuelPriceUpdate: { newPrice in
                    UserDefaults.standard.set(newPrice, forKey: "himadash.fuel.pricePerLiter")
                }
            )
            refreshCameraCache()
            syncMaintenanceNotifications()
            showToast(summary.summaryText)
        } catch {
            showToast("Error restaurando backup: \(error.localizedDescription)")
        }
    }
}
