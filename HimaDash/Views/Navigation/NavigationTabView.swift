import SwiftUI
import SwiftData
import MapKit
import CoreLocation

struct NavigationTabView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Query private var cameras: [SpeedCamera]
    @Query(sort: \FavoritePlace.createdAt) private var favorites: [FavoritePlace]
    @Query(sort: \FuelLogEntry.date, order: .reverse) private var fuelLogs: [FuelLogEntry]

    @State private var showSearchSheet = false
    @State private var showVoiceSearchSheet = false
    @State private var showAddWaypointSheet = false
    @State private var showSaveFavoriteSheet = false
    @State private var droppedPinCoord: CLLocationCoordinate2D?
    @State private var droppedPinTitle: String = "Punto seleccionado"
    @State private var showDroppedPinFavoriteSheet = false
    @State private var recenterToken = 0
    @State private var isMapFollowingUser = true
    @State private var showSaveRouteAlert = false
    @State private var showRouteWeatherSheet = false
    @State private var pendingRouteName = ""
    @State private var pendingTerrain: TerrainTag = .ruta

    private var isLandscape: Bool {
        verticalSizeClass == .compact
    }

    private var liveTankStatus: GarageStats.TankRangeStatus {
        GarageStats.remainingTankStatus(
            currentOdometerKm: appState.liveOdometerKm,
            entries: fuelLogs
        )
    }

    private var isShowingRoutePreview: Bool {
        !appState.navigationEngine.isNavigating &&
            (!appState.navigationEngine.routeOptions.isEmpty ||
             (appState.navigationEngine.isSearchingRoutes && appState.navigationEngine.destinationCoordinate != nil))
    }

    private var pillBackground: Color {
        appState.isDaySunModeActive ? Color.white.opacity(0.92) : Color.black.opacity(0.68)
    }

    private var pillForeground: Color {
        appState.isDaySunModeActive ? .black : .white
    }

    private var stitchedCoordinates: [CLLocationCoordinate2D] {
        if appState.navigationEngine.isNavigating {
            return appState.navigationEngine.activeRouteCoordinates
        }
        return appState.navigationEngine.selectedOption?.coordinates ?? []
    }

    var body: some View {
        ZStack {
            // Full-screen interactive MapKit cockpit (edge-to-edge in landscape)
            NavigationMapRepresentable(
                userLocation: appState.locationEngine.currentLocation,
                courseDegrees: appState.locationEngine.courseDegrees,
                hasTravelHeading: appState.locationEngine.hasReliableTravelHeading,
                speedKmh: appState.locationEngine.speedKmh,
                isSimulating: appState.locationEngine.isSimulating,
                isNavigating: appState.navigationEngine.isNavigating,
                activeRoute: appState.navigationEngine.activeRoute,
                routeGeneration: appState.navigationEngine.routeGeneration,
                gpxCoordinates: appState.navigationEngine.activeGPXCoordinates,
                stitchedRouteCoordinates: stitchedCoordinates,
                waypoints: appState.navigationEngine.waypoints,
                droppedPinCoordinate: droppedPinCoord,
                isDaySunMode: appState.isDaySunModeActive,
                alternateOptions: appState.navigationEngine.routeOptions,
                selectedOptionID: appState.navigationEngine.selectedOptionID,
                cameras: cameras,
                liveTrail: appState.recorder.livePoints,
                mapZoomSpanLevel: appState.tripperManager.mapZoomSpanLevel,
                shouldCaptureSnapshots: appState.tripperManager.config.dashMapStyle == .appleMaps3D && (appState.tripperManager.connectionState == .projecting || appState.tripperManager.isSimulatorPreviewActive),
                captureFPS: appState.tripperManager.config.targetFPS,
                captureSize: appState.tripperManager.config.resolutionPreset.pixelSize,
                recenterToken: recenterToken,
                onFollowModeChanged: { following in
                    isMapFollowingUser = following
                },
                onSnapshotCaptured: { img in
                    appState.lastMapSnapshot = img
                },
                onMapLongPress: { coord in
                    handleMapLongPress(coord)
                }
            )
            .ignoresSafeArea(edges: [.top, .horizontal])

            Group {
                if isLandscape {
                    landscapeHUDOverlay
                } else {
                    portraitHUDOverlay
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: appState.radarEngine.activeAlert?.id)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: appState.tollMonitor.activeApproachingToll?.booth.id)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: droppedPinCoord != nil)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: appState.navigationEngine.routeOptions.count)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: appState.navigationEngine.isNavigating)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: isLandscape)
        }
        .sheet(isPresented: $showSearchSheet) {
            SearchDestinationSheet(mode: .destination, startVoiceImmediately: false)
        }
        .sheet(isPresented: $showVoiceSearchSheet) {
            SearchDestinationSheet(mode: .destination, startVoiceImmediately: true)
        }
        .sheet(isPresented: $showAddWaypointSheet) {
            SearchDestinationSheet(mode: .addWaypoint, startVoiceImmediately: false)
        }
        .sheet(isPresented: $showSaveFavoriteSheet) {
            AddFavoritePlaceSheet(
                initialName: appState.navigationEngine.destinationName,
                initialCoordinate: appState.navigationEngine.destinationCoordinate
            )
        }
        .sheet(isPresented: $showDroppedPinFavoriteSheet) {
            AddFavoritePlaceSheet(
                initialName: droppedPinTitle == "Buscando dirección…" ? "" : droppedPinTitle,
                initialCoordinate: droppedPinCoord
            )
        }
        .alert("Guardar ruta recorrida", isPresented: $showSaveRouteAlert) {
            TextField("Nombre (ej: Vuelta a Tigre)", text: $pendingRouteName)
            Button("Cancelar", role: .cancel) {}
            Button("Descartar", role: .destructive) {
                appState.recorder.discardRecording()
                appState.showToast("Grabación descartada")
            }
            Button("Guardar") {
                if let saved = appState.recorder.finishAndSave(name: pendingRouteName, terrain: pendingTerrain) {
                    appState.showToast("Ruta '\(saved.name)' guardada")
                }
                pendingRouteName = ""
            }
        } message: {
            Text("Recorrido: \(GeoMath.formatDistance(appState.recorder.distanceMeters)) • \(GeoMath.formatChrono(appState.recorder.movingDurationSeconds))")
        }
        .onChange(of: cameras.count) { _, _ in
            appState.refreshCameraCache()
        }
        .sheet(isPresented: $showRouteWeatherSheet) {
            RouteWeatherSheet()
        }
        .task(id: appState.navigationEngine.selectedOptionID) {
            guard let opt = appState.navigationEngine.selectedOption else { return }
            let origin = appState.locationEngine.currentLocation?.coordinate
                ?? opt.coordinates.first
                ?? CLLocationCoordinate2D(latitude: -34.9011, longitude: -56.1645)
            let cams = appState.allCamerasSnapshot()
            async let weatherTask: Void = appState.weatherService.refreshRouteWeather(
                coords: opt.coordinates,
                totalDurationSeconds: opt.totalTravelTimeSeconds
            )
            async let fuelTask: Void = appState.navigationEngine.refreshFuelStopsAlongRoute(
                coords: opt.coordinates,
                from: origin,
                knownFuelCameras: cams
            )
            _ = await (weatherTask, fuelTask)
        }
    }

    // MARK: - Portrait HUD Overlay

    private var portraitHUDOverlay: some View {
        VStack(spacing: 10) {
            topHUDArea(compact: false)
                .padding(.horizontal, 12)
                .padding(.top, 8)

            // Weather, Lean Telemetry, Low Fuel, Day Sun & Utility Controls
            HStack(spacing: 6) {
                weatherChip(compact: false)
                leanAngleChip(compact: false)
                tramoPill(compact: false)
                lowFuelPill(compact: false)
                Spacer()
                utilityButtons(size: 40)
            }
            .padding(.horizontal, 12)

            if let toll = appState.tollMonitor.activeApproachingToll {
                tollPill(toll, compact: false)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            if let alert = appState.radarEngine.activeAlert {
                activeRadarBanner(alert, compact: false)
                    .padding(.horizontal, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            tripperLivePill(compact: false)

            Spacer()

            if let pinCoord = droppedPinCoord {
                droppedPinCard(pinCoord, compact: false)
                    .padding(.horizontal, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if isShowingRoutePreview {
                routeOptionsCard(compact: false)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                bottomRidingHUD
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }
        }
    }

    // MARK: - Landscape Cockpit HUD Overlay (Zero Overlaps)

    private var landscapeHUDOverlay: some View {
        VStack(spacing: 6) {
            // Top Row: Compact maneuver/search + stacked radar/toll on left; telemetry + utility buttons on right
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    topHUDArea(compact: true)
                    if let toll = appState.tollMonitor.activeApproachingToll {
                        tollPill(toll, compact: true)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    if let alert = appState.radarEngine.activeAlert {
                        activeRadarBanner(alert, compact: true)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    tripperLivePill(compact: true)
                }
                .frame(maxWidth: 310, alignment: .leading)

                Spacer(minLength: 6)

                HStack(spacing: 5) {
                    weatherChip(compact: true)
                    leanAngleChip(compact: true)
                    tramoPill(compact: true)
                    lowFuelPill(compact: true)
                    utilityButtons(size: 34)
                }
            }

            Spacer(minLength: 4)

            // Bottom Area: compact left-aligned preview/pin OR single-row horizontal riding bar
            if let pinCoord = droppedPinCoord {
                HStack {
                    droppedPinCard(pinCoord, compact: true)
                        .frame(maxWidth: 350)
                    Spacer()
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            if isShowingRoutePreview {
                HStack(alignment: .bottom) {
                    routeOptionsCard(compact: true)
                        .frame(maxWidth: 380)
                    Spacer()
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                landscapeBottomRidingHUD
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 4)
    }

    // MARK: - Reusable HUD Chips & Actions

    @ViewBuilder
    private func weatherChip(compact: Bool) -> some View {
        if let wx = appState.weatherService.currentWeather {
            HStack(spacing: compact ? 3 : 4) {
                Image(systemName: wx.symbolName)
                    .foregroundStyle(HimaTheme.amber)
                Text("\(Int(wx.temperatureC.rounded()))° • \(Int(wx.windSpeedKmh.rounded())) km/h")
                    .font(.caption2.bold())
                    .foregroundStyle(pillForeground)
                    .lineLimit(1)
                if !compact && wx.precipitationProbability >= 25 {
                    Text("\(wx.precipitationProbability)%")
                        .font(.caption2.bold())
                        .foregroundStyle(appState.isDaySunModeActive ? .blue : HimaTheme.routeCyan)
                }
            }
            .padding(.horizontal, compact ? 7 : 9)
            .padding(.vertical, compact ? 5 : 6)
            .background(pillBackground)
            .clipShape(Capsule())
        }
    }

    @ViewBuilder
    private func leanAngleChip(compact: Bool) -> some View {
        if appState.safetyService.isTelemetryEnabled &&
            (appState.recorder.isRecording || appState.navigationEngine.isNavigating || appState.locationEngine.speedKmh >= 8) {
            Button {
                appState.safetyService.calibrateLeanZero()
                appState.showToast("Inclinación calibrada en 0°")
            } label: {
                HStack(spacing: compact ? 3 : 4) {
                    Image(systemName: "angle")
                        .foregroundStyle(HimaTheme.amber)
                    Text("\(Int(abs(appState.safetyService.leanAngleDegrees).rounded()))°")
                        .font(.caption2.bold())
                        .foregroundStyle(pillForeground)
                        .lineLimit(1)
                }
                .padding(.horizontal, compact ? 7 : 9)
                .padding(.vertical, compact ? 5 : 6)
                .background(pillBackground)
                .clipShape(Capsule())
            }
        }
    }

    @ViewBuilder
    private func tramoPill(compact: Bool) -> some View {
        if let avg = appState.radarEngine.activeSectionAvgSpeedKmh,
           let lim = appState.radarEngine.activeSectionLimitKmh {
            Text("TRAMO \(Int(avg.rounded()))/\(lim)")
                .font(.caption2.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, compact ? 7 : 9)
                .padding(.vertical, compact ? 5 : 6)
                .background(avg > Double(lim) ? HimaTheme.alertRed : HimaTheme.warningOrange)
                .clipShape(Capsule())
        }
    }

    @ViewBuilder
    private func lowFuelPill(compact: Bool) -> some View {
        let status = liveTankStatus
        let routeShortfall = appState.navigationEngine.isNavigating && RouteFuelAdvisor.needsFuelForRoute(
            remainingRangeKm: status.estimatedRemainingKm,
            routeDistanceMeters: appState.navigationEngine.remainingDistanceMeters,
            hasFuelBaseline: status.hasFuelBaseline
        )
        if status.hasFuelBaseline && (status.estimatedRemainingKm <= 65 || routeShortfall) {
            Button {
                if let stop = appState.navigationEngine.fuelStopsOnRoute.first,
                   appState.navigationEngine.isNavigating && !appState.navigationEngine.isFollowingGPXTrack {
                    let origin = appState.locationEngine.currentLocation?.coordinate
                    let cams = appState.allCamerasSnapshot()
                    appState.showToast("Agregando \(stop.name) en ruta…")
                    Task {
                        await appState.navigationEngine.addWaypoint(
                            RouteWaypoint(name: stop.name, coordinate: stop.coordinate),
                            from: origin,
                            cameras: cams,
                            radarEngine: appState.radarEngine
                        )
                    }
                } else {
                    routeNearestANCAPFuelStation()
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "fuelpump.fill")
                    Text("~\(Int(status.estimatedRemainingKm.rounded())) km")
                        .lineLimit(1)
                }
                .font(.caption2.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, compact ? 7 : 9)
                .padding(.vertical, compact ? 5 : 6)
                .background((status.estimatedRemainingKm <= 35 || routeShortfall) ? HimaTheme.alertRed : HimaTheme.warningOrange)
                .clipShape(Capsule())
            }
        }
    }

    private func utilityButtons(size: CGFloat) -> some View {
        HStack(spacing: size < 38 ? 5 : 6) {
            Button {
                appState.cycleMapDisplayTheme()
            } label: {
                Image(systemName: appState.mapDisplayTheme.systemImage)
                    .font(.caption.bold())
                    .foregroundStyle(appState.isDaySunModeActive ? .orange : HimaTheme.amber)
                    .frame(width: size, height: size)
                    .background(pillBackground)
                    .clipShape(Circle())
            }

            Button {
                appState.isPocketModeActive = true
            } label: {
                Image(systemName: "moon.fill")
                    .font(.caption.bold())
                    .foregroundStyle(appState.isDaySunModeActive ? .black : HimaTheme.amber)
                    .frame(width: size, height: size)
                    .background(pillBackground)
                    .clipShape(Circle())
            }

            Button {
                let coord = appState.locationEngine.currentLocation?.coordinate
                let url: URL?
                if appState.navigationEngine.isNavigating {
                    url = appState.safetyService.whatsAppETAURL(
                        destinationName: appState.navigationEngine.destinationName,
                        remainingTimeSeconds: appState.navigationEngine.remainingTimeSeconds,
                        remainingDistanceMeters: appState.navigationEngine.remainingDistanceMeters,
                        coord: coord
                    )
                } else {
                    url = appState.safetyService.whatsAppShareURL(coord: coord)
                }
                if let url {
                    UIApplication.shared.open(url)
                }
            } label: {
                Image(systemName: appState.navigationEngine.isNavigating ? "clock.badge.checkmark.fill" : "paperplane.fill")
                    .font(.caption.bold())
                    .foregroundStyle(
                        appState.navigationEngine.isNavigating
                            ? (appState.isDaySunModeActive ? .green : HimaTheme.safeGreen)
                            : (appState.isDaySunModeActive ? .blue : HimaTheme.routeCyan)
                    )
                    .frame(width: size, height: size)
                    .background(pillBackground)
                    .clipShape(Circle())
            }
        }
    }

    private func tollPill(_ toll: (booth: UruguayTollBooth, distanceMeters: Double), compact: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "road.lanes")
                .foregroundStyle(HimaTheme.amber)
            Text(compact
                 ? "Peaje \(toll.booth.name) • \(GeoMath.formatDistanceCompact(toll.distanceMeters))"
                 : "Peaje \(toll.booth.name) • \(GeoMath.formatDistanceCompact(toll.distanceMeters)) (Telepeaje)")
                .font(.caption2.bold())
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .padding(.horizontal, compact ? 9 : 12)
        .padding(.vertical, compact ? 4 : 6)
        .background(Color.black.opacity(0.84))
        .overlay(Capsule().stroke(HimaTheme.amber.opacity(0.75), lineWidth: 1))
        .clipShape(Capsule())
    }

    @ViewBuilder
    private func tripperLivePill(compact: Bool) -> some View {
        if appState.tripperManager.connectionState == .projecting {
            HStack(spacing: 5) {
                Circle().fill(HimaTheme.safeGreen).frame(width: 7, height: 7)
                Text(compact
                     ? "TFT • \(Int(appState.tripperManager.actualFPS.rounded())) FPS"
                     : "Tripper Dash TFT en vivo • \(Int(appState.tripperManager.actualFPS.rounded())) FPS")
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, compact ? 9 : 12)
            .padding(.vertical, compact ? 4 : 6)
            .background(Color.black.opacity(0.75))
            .clipShape(Capsule())
        }
    }

    private func routeNearestANCAPFuelStation() {
        let origin = appState.locationEngine.currentLocation?.coordinate ?? CLLocationCoordinate2D(latitude: -34.9011, longitude: -56.1645)
        let cams = appState.allCamerasSnapshot()
        if appState.navigationEngine.isNavigating && !appState.navigationEngine.isFollowingGPXTrack {
            appState.showToast("Buscando ANCAP cercana…")
            Task {
                await appState.navigationEngine.searchNearestPOIForWaypoint(
                    query: "ANCAP",
                    from: origin,
                    cameras: cams,
                    radarEngine: appState.radarEngine
                )
            }
        } else {
            appState.showToast("Trazando ruta a ANCAP cercana…")
            Task {
                await appState.navigationEngine.searchNearestPOI(
                    query: "ANCAP",
                    from: origin,
                    cameras: cams,
                    radarEngine: appState.radarEngine
                )
            }
        }
    }

    private func handleMapLongPress(_ coord: CLLocationCoordinate2D) {
        droppedPinCoord = coord
        droppedPinTitle = "Buscando dirección…"
        let location = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        CLGeocoder().reverseGeocodeLocation(location) { placemarks, _ in
            let pm = placemarks?.first
            let name = [pm?.name, pm?.thoroughfare, pm?.locality]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first(where: { !$0.isEmpty })
                ?? String(format: "%.4f, %.4f", coord.latitude, coord.longitude)
            Task { @MainActor in
                if let current = self.droppedPinCoord,
                   GeoMath.haversineDistance(current, coord) < 20 {
                    self.droppedPinTitle = name
                }
            }
        }
    }

    private func droppedPinCard(_ coord: CLLocationCoordinate2D, compact: Bool) -> some View {
        VStack(spacing: compact ? 8 : 10) {
            HStack {
                Image(systemName: "mappin.and.ellipse")
                    .foregroundStyle(HimaTheme.amber)
                VStack(alignment: .leading, spacing: 1) {
                    Text(droppedPinTitle)
                        .font((compact ? Font.caption : Font.subheadline).bold())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(String(format: "%.5f, %.5f", coord.latitude, coord.longitude))
                        .font(.caption2)
                        .foregroundStyle(HimaTheme.textSecondary)
                }
                Spacer()
                Button {
                    droppedPinCoord = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(compact ? .body : .title3)
                        .foregroundStyle(HimaTheme.textSecondary)
                }
            }

            HStack(spacing: compact ? 6 : 8) {
                Button {
                    let name = droppedPinTitle == "Buscando dirección…" ? "Punto en mapa" : droppedPinTitle
                    let origin = appState.locationEngine.currentLocation?.coordinate
                    let cams = appState.allCamerasSnapshot()
                    droppedPinCoord = nil
                    Task {
                        appState.navigationEngine.waypoints = []
                        await appState.weatherService.refreshDestination(at: coord)
                    }
                    Task {
                        await appState.navigationEngine.calculateRoutes(
                            to: coord,
                            name: name,
                            from: origin,
                            cameras: cams,
                            radarEngine: appState.radarEngine
                        )
                    }
                } label: {
                    Label("Ir aquí", systemImage: "location.north.fill")
                        .font(.caption.bold())
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity, minHeight: compact ? 32 : 36)
                        .background(HimaTheme.amber)
                        .clipShape(Capsule())
                }

                if appState.navigationEngine.destinationCoordinate != nil {
                    Button {
                        let name = droppedPinTitle == "Buscando dirección…" ? "Parada" : droppedPinTitle
                        let origin = appState.locationEngine.currentLocation?.coordinate
                        let cams = appState.allCamerasSnapshot()
                        droppedPinCoord = nil
                        Task {
                            await appState.navigationEngine.addWaypoint(
                                RouteWaypoint(name: name, coordinate: coord),
                                from: origin,
                                cameras: cams,
                                radarEngine: appState.radarEngine
                            )
                        }
                    } label: {
                        Label("+ Parada", systemImage: "flag.fill")
                            .font(.caption.bold())
                            .foregroundStyle(.black)
                            .padding(.horizontal, compact ? 8 : 10)
                            .frame(minHeight: compact ? 32 : 36)
                            .background(HimaTheme.routeCyan)
                            .clipShape(Capsule())
                    }
                }

                Button {
                    showDroppedPinFavoriteSheet = true
                } label: {
                    Image(systemName: "star.fill")
                        .font(.caption.bold())
                        .foregroundStyle(HimaTheme.amber)
                        .frame(width: compact ? 34 : 38, height: compact ? 32 : 36)
                        .background(HimaTheme.bgElevated)
                        .clipShape(Capsule())
                }

                Button {
                    appState.quickReportOverrideCoordinate = coord
                    droppedPinCoord = nil
                    appState.showQuickReportSheet = true
                } label: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption.bold())
                        .foregroundStyle(HimaTheme.warningOrange)
                        .frame(width: compact ? 34 : 38, height: compact ? 32 : 36)
                        .background(HimaTheme.bgElevated)
                        .clipShape(Capsule())
                }
            }
        }
        .padding(compact ? 9 : 12)
        .himaCard(cornerRadius: compact ? 15 : 18, strokeColor: HimaTheme.amber.opacity(0.65))
    }

    // MARK: - Top HUD

    @ViewBuilder
    private func topHUDArea(compact: Bool) -> some View {
        if appState.navigationEngine.isNavigating {
            HStack(spacing: compact ? 10 : 14) {
                Image(systemName: appState.navigationEngine.currentManeuver.systemImage)
                    .font(.system(size: compact ? 22 : 36, weight: .black))
                    .foregroundStyle(HimaTheme.amber)
                    .frame(width: compact ? 40 : 58, height: compact ? 40 : 58)
                    .background(HimaTheme.bgElevated)
                    .clipShape(RoundedRectangle(cornerRadius: compact ? 12 : 16, style: .continuous))

                VStack(alignment: .leading, spacing: compact ? 1 : 2) {
                    Text(GeoMath.formatDistance(appState.navigationEngine.distanceToNextTurnMeters))
                        .font(.system(size: compact ? 19 : 28, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(appState.navigationEngine.currentInstruction.isEmpty ? "Continuá por la ruta" : appState.navigationEngine.currentInstruction)
                        .font(.system(size: compact ? 12 : 15, weight: .semibold))
                        .foregroundStyle(HimaTheme.routeCyan)
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, compact ? 10 : 14)
            .padding(.vertical, compact ? 8 : 14)
            .himaCard(cornerRadius: compact ? 16 : 22, strokeColor: HimaTheme.routeCyan.opacity(0.65))
            .shadow(color: .black.opacity(0.55), radius: compact ? 8 : 12, y: compact ? 3 : 6)
        } else {
            VStack(spacing: compact ? 5 : 8) {
                HStack(spacing: 0) {
                    Button {
                        showSearchSheet = true
                    } label: {
                        HStack(spacing: compact ? 8 : 12) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: compact ? 15 : 18, weight: .bold))
                                .foregroundStyle(HimaTheme.amber)
                            Text(appState.navigationEngine.isSearchingRoutes ? "Calculando ruta…" : (compact ? "¿A dónde vamos?" : "¿A dónde vamos en la Hima?"))
                                .font(.system(size: compact ? 14 : 16, weight: .semibold))
                                .foregroundStyle(HimaTheme.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if appState.navigationEngine.isSearchingRoutes {
                                ProgressView().tint(HimaTheme.amber)
                            }
                        }
                        .padding(.leading, compact ? 12 : 16)
                        .padding(.trailing, 6)
                        .frame(minHeight: compact ? 44 : 54)
                    }

                    Button {
                        showVoiceSearchSheet = true
                    } label: {
                        Image(systemName: "mic.fill")
                            .font(.system(size: compact ? 15 : 18, weight: .bold))
                            .foregroundStyle(HimaTheme.amber)
                            .frame(width: compact ? 40 : 48, height: compact ? 44 : 54)
                    }
                }
                .himaCard(cornerRadius: compact ? 14 : 18, strokeColor: HimaTheme.amber.opacity(0.45))
                .shadow(color: .black.opacity(0.45), radius: compact ? 6 : 10, y: compact ? 2 : 4)

                if let err = appState.navigationEngine.searchErrorMessage {
                    Text(err)
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .padding(.horizontal, compact ? 10 : 12)
                        .padding(.vertical, compact ? 4 : 6)
                        .background(HimaTheme.alertRed.opacity(0.9))
                        .clipShape(Capsule())
                }
            }
        }
    }

    // MARK: - Waze-style Active Radar Banner

    private func activeRadarBanner(_ alert: ActiveRadarAlert, compact: Bool) -> some View {
        let bgColor: Color
        let borderColor: Color
        let textColor: Color
        if alert.isOverspeeding {
            bgColor = HimaTheme.alertRed
            borderColor = .white
            textColor = .white
        } else {
            switch alert.kind.category {
            case .radar:
                bgColor = alert.severity == .imminent ? HimaTheme.warningOrange : HimaTheme.bgCard
                borderColor = HimaTheme.amber
                textColor = alert.severity == .imminent ? .white : HimaTheme.textPrimary
            case .roadHazard:
                bgColor = Color(hex: "#3A2A06")
                borderColor = HimaTheme.amber
                textColor = .white
            case .attentionPoint:
                bgColor = Color(hex: "#0D2436")
                borderColor = alert.kind.color
                textColor = .white
            }
        }

        return HStack(spacing: compact ? 8 : 12) {
            Image(systemName: alert.kind.systemImage)
                .font(.system(size: compact ? 18 : 28, weight: .black))
                .foregroundStyle(alert.isOverspeeding ? .white : alert.kind.color)
                .frame(width: compact ? 32 : 48, height: compact ? 32 : 48)
                .background(Color.black.opacity(0.25))
                .clipShape(Circle())

            VStack(alignment: .leading, spacing: compact ? 1 : 2) {
                Text(alert.isOverspeeding ? "¡EXCESO!" : alert.kind.displayName.uppercased())
                    .font(.system(size: compact ? 10 : 12, weight: .black))
                    .foregroundStyle(textColor.opacity(0.9))
                    .lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: compact ? 5 : 8) {
                    Text(GeoMath.formatDistance(alert.distanceMeters))
                        .font(.system(size: compact ? 17 : 24, weight: .black, design: .rounded))
                        .foregroundStyle(textColor)
                        .lineLimit(1)
                    Text(alert.name)
                        .font((compact ? Font.caption2 : Font.caption).weight(.semibold))
                        .foregroundStyle(textColor.opacity(0.85))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)

            Button {
                appState.markActiveAlertGone(alert)
            } label: {
                VStack(spacing: 1) {
                    Image(systemName: "hand.thumbsdown.fill")
                        .font(.system(size: compact ? 11 : 13, weight: .bold))
                    if !compact {
                        Text("No está")
                            .font(.system(size: 8, weight: .black))
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, compact ? 7 : 8)
                .padding(.vertical, compact ? 6 : 6)
                .background(Color.black.opacity(0.32))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if let limit = alert.speedLimitKmh {
                ZStack {
                    Circle().fill(.white).frame(width: compact ? 36 : 50, height: compact ? 36 : 50)
                    Circle().stroke(HimaTheme.alertRed, lineWidth: compact ? 4 : 5).frame(width: compact ? 32 : 46, height: compact ? 32 : 46)
                    Text("\(limit)")
                        .font(.system(size: compact ? 14 : 19, weight: .black, design: .rounded))
                        .foregroundStyle(.black)
                }
            }
        }
        .padding(.horizontal, compact ? 10 : 14)
        .padding(.vertical, compact ? 7 : 12)
        .background(bgColor.opacity(0.96))
        .clipShape(RoundedRectangle(cornerRadius: compact ? 14 : 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: compact ? 14 : 20, style: .continuous)
                .stroke(borderColor, lineWidth: compact ? 1.5 : 2)
        )
        .shadow(color: bgColor.opacity(0.5), radius: compact ? 6 : 12, y: compact ? 2 : 4)
    }

    // MARK: - Route Options Preview Sheet

    private func routeOptionsCard(compact: Bool) -> some View {
        let bodyContent = VStack(spacing: compact ? 8 : 12) {
            if appState.navigationEngine.routeOptions.isEmpty && appState.navigationEngine.isSearchingRoutes {
                HStack(spacing: 10) {
                    ProgressView().tint(HimaTheme.amber)
                    Text("Recalculando opciones…")
                        .font(.subheadline)
                        .foregroundStyle(HimaTheme.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, compact ? 10 : 14)
            }

            ForEach(appState.navigationEngine.routeOptions) { opt in
                let isSelected = (opt.id == appState.navigationEngine.selectedOptionID)
                Button {
                    appState.navigationEngine.selectedOptionID = opt.id
                } label: {
                    HStack(spacing: compact ? 8 : 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                Text(opt.label)
                                    .font((compact ? Font.caption : Font.subheadline).bold())
                                    .foregroundStyle(isSelected ? HimaTheme.routeCyan : HimaTheme.textPrimary)
                                if opt.curviness.isCurvy {
                                    Text(opt.curviness.ratingLabel)
                                        .font(.caption2.bold())
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(HimaTheme.mountainPurple)
                                        .clipShape(Capsule())
                                }
                                if opt.radarsOnRouteCount > 0 {
                                    HStack(spacing: 3) {
                                        Image(systemName: "camera.metering.spot")
                                        Text("\(opt.radarsOnRouteCount)")
                                    }
                                    .font(.caption2.bold())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(HimaTheme.alertRed)
                                    .clipShape(Capsule())
                                } else {
                                    Text("Sin radares")
                                        .font(.caption2.bold())
                                        .foregroundStyle(HimaTheme.safeGreen)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(HimaTheme.safeGreen.opacity(0.18))
                                        .clipShape(Capsule())
                                }

                                if !opt.tollsOnRoute.isEmpty {
                                    Text("\(opt.tollsOnRoute.count) peaje\(opt.tollsOnRoute.count == 1 ? "" : "s")")
                                        .font(.caption2.bold())
                                        .foregroundStyle(.black)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(HimaTheme.amber)
                                        .clipShape(Capsule())
                                } else {
                                    Text("Sin peajes")
                                        .font(.caption2.bold())
                                        .foregroundStyle(HimaTheme.textSecondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(HimaTheme.bgPrimary.opacity(0.55))
                                        .clipShape(Capsule())
                                }
                            }
                            Text(opt.subtitle)
                                .font(.caption2)
                                .foregroundStyle(HimaTheme.textSecondary)
                                .lineLimit(1)
                            if isSelected && !opt.tollsOnRoute.isEmpty {
                                Text("MTOP: " + opt.tollsOnRoute.map(\.name).joined(separator: ", "))
                                    .font(.caption2.bold())
                                    .foregroundStyle(HimaTheme.amber)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(GeoMath.formatDuration(opt.totalTravelTimeSeconds))
                                .font((compact ? Font.caption : Font.subheadline).bold())
                                .foregroundStyle(HimaTheme.textPrimary)
                            Text(GeoMath.formatDistance(opt.totalDistanceMeters))
                                .font(.caption2)
                                .foregroundStyle(HimaTheme.textSecondary)
                        }
                    }
                    .padding(compact ? 9 : 12)
                    .background(isSelected ? HimaTheme.routeCyan.opacity(0.14) : HimaTheme.bgElevated)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(isSelected ? HimaTheme.routeCyan : .clear, lineWidth: 1.5)
                    )
                }
            }

            // Intermediate Waypoints Row
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(appState.navigationEngine.waypoints.enumerated()), id: \.element.id) { idx, wp in
                        HStack(spacing: 5) {
                            Text("\(idx + 1). \(wp.name)")
                                .font(.caption2.bold())
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Button {
                                let origin = appState.locationEngine.currentLocation?.coordinate
                                let cams = appState.allCamerasSnapshot()
                                Task {
                                    await appState.navigationEngine.removeWaypoint(
                                        id: wp.id,
                                        from: origin,
                                        cameras: cams,
                                        radarEngine: appState.radarEngine
                                    )
                                }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(HimaTheme.textSecondary)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(HimaTheme.bgElevated)
                        .clipShape(Capsule())
                    }

                    Button {
                        showAddWaypointSheet = true
                    } label: {
                        Label("Parada", systemImage: "plus.circle.fill")
                            .font(.caption2.bold())
                            .foregroundStyle(.black)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(HimaTheme.routeCyan)
                            .clipShape(Capsule())
                    }
                }
            }

            // 17L Tank Range Warning Banner (with on-route station suggestion)
            if let chosen = appState.navigationEngine.selectedOption {
                let tankStatus = liveTankStatus
                let selectedDistKm = chosen.totalDistanceMeters / 1000.0
                let needsStop = RouteFuelAdvisor.needsFuelForRoute(
                    remainingRangeKm: tankStatus.estimatedRemainingKm,
                    routeDistanceMeters: chosen.totalDistanceMeters,
                    hasFuelBaseline: tankStatus.hasFuelBaseline
                )
                if needsStop {
                    let nextStop = appState.navigationEngine.fuelStopsOnRoute.first
                    HStack(spacing: 8) {
                        Image(systemName: "fuelpump.fill")
                            .foregroundStyle(HimaTheme.amber)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Autonomía ~\(Int(tankStatus.estimatedRemainingKm.rounded())) km (ruta \(Int(selectedDistKm.rounded())) km)")
                                .font(.caption2.bold())
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            if let nextStop {
                                Text("En ruta: \(nextStop.name) a \(GeoMath.formatDistanceCompact(nextStop.distanceAheadMeters))")
                                    .font(.caption2)
                                    .foregroundStyle(HimaTheme.amber)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        Button(nextStop != nil ? "+ Parada" : "+ ANCAP") {
                            let origin = appState.locationEngine.currentLocation?.coordinate ?? CLLocationCoordinate2D(latitude: -34.9011, longitude: -56.1645)
                            let cams = appState.allCamerasSnapshot()
                            Task {
                                if let nextStop {
                                    await appState.navigationEngine.addWaypoint(
                                        RouteWaypoint(name: nextStop.name, coordinate: nextStop.coordinate),
                                        from: origin,
                                        cameras: cams,
                                        radarEngine: appState.radarEngine
                                    )
                                } else {
                                    await appState.navigationEngine.searchNearestPOIForWaypoint(
                                        query: "ANCAP",
                                        from: origin,
                                        cameras: cams,
                                        radarEngine: appState.radarEngine
                                    )
                                }
                            }
                        }
                        .font(.caption2.bold())
                        .foregroundStyle(.black)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(HimaTheme.amber)
                        .clipShape(Capsule())
                    }
                    .padding(8)
                    .background(HimaTheme.alertRed.opacity(0.26))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(HimaTheme.amber.opacity(0.6), lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }

            HStack(spacing: 8) {
                Toggle("Evitar peajes", isOn: Binding(
                    get: { appState.navigationEngine.avoidTolls },
                    set: { newValue in
                        appState.navigationEngine.avoidTolls = newValue
                        recalculateSelectedDestination()
                    }
                ))
                .font(.caption.bold())
                .tint(HimaTheme.amber)

                Button {
                    appState.navigationEngine.preferScenicCurvyRoutes.toggle()
                    recalculateSelectedDestination()
                } label: {
                    let active = appState.navigationEngine.preferScenicCurvyRoutes
                    Label("Curvas", systemImage: "mountain.2.fill")
                        .font(.caption.bold())
                        .foregroundStyle(active ? .white : HimaTheme.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(active ? HimaTheme.mountainPurple : HimaTheme.bgElevated)
                        .clipShape(Capsule())
                }

                Button {
                    if let chosen = appState.navigationEngine.selectedOption {
                        appState.prepareRouteOffline(coords: chosen.coordinates)
                    }
                } label: {
                    Label(appState.isPreparingOffline ? "Bajando…" : "Offline", systemImage: "arrow.down.circle.fill")
                        .font(.caption.bold())
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(HimaTheme.routeCyan)
                        .clipShape(Capsule())
                }
                .disabled(appState.isPreparingOffline)
            }

            if let report = appState.weatherService.routeWeatherReport {
                Button {
                    showRouteWeatherSheet = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: report.hasRainRisk ? "cloud.rain.fill" : (report.hasStrongCrosswind ? "wind" : "sun.max.fill"))
                            .foregroundStyle(report.hasRainRisk ? HimaTheme.routeCyan : (report.hasStrongCrosswind ? HimaTheme.warningOrange : HimaTheme.amber))
                        Text(report.summaryText)
                            .font(.caption2.bold())
                            .foregroundStyle(report.hasRainRisk || report.hasStrongCrosswind ? .white : HimaTheme.textSecondary)
                            .lineLimit(1)
                        Spacer()
                        Text("Ver tramos")
                            .font(.caption2.bold())
                            .foregroundStyle(HimaTheme.routeCyan)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background((report.hasRainRisk || report.hasStrongCrosswind) ? HimaTheme.warningOrange.opacity(0.2) : Color.white.opacity(0.05))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            } else if let destWx = appState.weatherService.destinationWeather {
                HStack(spacing: 6) {
                    Image(systemName: destWx.symbolName).foregroundStyle(HimaTheme.amber)
                    Text("Destino: \(Int(destWx.temperatureC.rounded()))°C • \(destWx.conditionLabel) • Viento \(Int(destWx.windSpeedKmh.rounded())) km/h")
                        .font(.caption2)
                        .foregroundStyle(HimaTheme.textSecondary)
                    Spacer()
                }
            }
        }

        return VStack(spacing: compact ? 8 : 12) {
            // Pinned Header
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(appState.navigationEngine.destinationName)
                        .font((compact ? Font.subheadline : Font.headline).bold())
                        .foregroundStyle(HimaTheme.textPrimary)
                        .lineLimit(1)
                    if !compact {
                        Text("Elegí una ruta • revisá radares en el camino")
                            .font(.caption)
                            .foregroundStyle(HimaTheme.textSecondary)
                    }
                }
                Spacer()
                if let destCoord = appState.navigationEngine.destinationCoordinate {
                    let existing = favorites.first { GeoMath.haversineDistance($0.coordinate, destCoord) < 80 }
                    Button {
                        if let existing {
                            modelContext.delete(existing)
                            try? modelContext.save()
                            appState.showToast("Favorito eliminado")
                        } else {
                            showSaveFavoriteSheet = true
                        }
                    } label: {
                        Image(systemName: existing != nil ? "star.fill" : "star")
                            .font(compact ? .body : .title3)
                            .foregroundStyle(existing != nil ? HimaTheme.amber : HimaTheme.textSecondary)
                    }
                    .padding(.trailing, 4)
                }
                Button {
                    appState.navigationEngine.stopNavigation()
                    appState.locationEngine.stopSimulation()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(compact ? .title3 : .title2)
                        .foregroundStyle(HimaTheme.textSecondary)
                }
            }

            if compact {
                ScrollView(.vertical, showsIndicators: false) {
                    bodyContent
                }
                .frame(maxHeight: 165)
            } else {
                bodyContent
            }

            // Pinned Action Buttons
            HStack(spacing: compact ? 8 : 10) {
                Button {
                    if let chosen = appState.navigationEngine.selectedOption {
                        appState.roadSpeedService.prefetch(around: chosen.coordinates)
                        appState.navigationEngine.startNavigation(option: chosen)
                        appState.locationEngine.setBackgroundTrackingEnabled(true)
                        appState.locationEngine.startSimulation(along: chosen.coordinates, speedKmh: 72)
                        appState.showToast("Simulación iniciada (probá Tablero TFT)")
                    }
                } label: {
                    Label("Simular", systemImage: "play.fill")
                        .font(compact ? .caption.bold() : .body.bold())
                        .padding(.horizontal, compact ? 10 : 0)
                        .frame(minHeight: compact ? 38 : nil)
                }
                .buttonStyle(GloveButtonStyle(background: HimaTheme.bgElevated, foreground: HimaTheme.routeCyan))
                .disabled(appState.navigationEngine.selectedOption == nil)

                Button {
                    appState.locationEngine.stopSimulation()
                    if let chosen = appState.navigationEngine.selectedOption {
                        appState.roadSpeedService.prefetch(around: chosen.coordinates)
                    }
                    appState.navigationEngine.startNavigation()
                    appState.locationEngine.setBackgroundTrackingEnabled(true)
                    if !appState.recorder.isRecording {
                        appState.recorder.startRecording(terrain: .ruta)
                    }
                } label: {
                    Label("INICIAR", systemImage: "location.north.fill")
                        .font(compact ? .caption.bold() : .body.bold())
                        .frame(maxWidth: .infinity, minHeight: compact ? 38 : nil)
                }
                .buttonStyle(GloveButtonStyle(background: HimaTheme.amber, foreground: .black))
                .disabled(appState.navigationEngine.selectedOption == nil)
            }
        }
        .padding(compact ? 10 : 14)
        .himaCard(cornerRadius: compact ? 18 : 22, strokeColor: HimaTheme.amber.opacity(0.5))
        .shadow(color: .black.opacity(0.6), radius: compact ? 8 : 14, y: compact ? 3 : 6)
    }

    // MARK: - Bottom Riding HUD (Portrait)

    private var bottomRidingHUD: some View {
        VStack(spacing: 10) {
            HStack(alignment: .bottom) {
                speedometerCluster(compact: false)
                Spacer()
                VStack(spacing: 10) {
                    floatingActionButtons(compact: false)
                }
            }

            if appState.navigationEngine.isNavigating {
                activeETAStrip(compact: false)
            }
        }
    }

    // MARK: - Bottom Riding HUD (Landscape — Single Non-Overlapping Row)

    private var landscapeBottomRidingHUD: some View {
        HStack(alignment: .bottom, spacing: 8) {
            speedometerCluster(compact: true)

            if appState.navigationEngine.isNavigating {
                activeETAStrip(compact: true)
                    .frame(maxWidth: 360)
            }

            Spacer(minLength: 6)

            HStack(spacing: 7) {
                floatingActionButtons(compact: true)
            }
        }
    }

    // MARK: - Shared Bottom HUD Components

    private func speedometerCluster(compact: Bool) -> some View {
        HStack(alignment: .bottom, spacing: compact ? 6 : 8) {
            VStack(spacing: compact ? 1 : 4) {
                Text("\(Int(appState.locationEngine.speedKmh.rounded()))")
                    .font(.system(size: compact ? 28 : 38, weight: .black, design: .rounded))
                    .foregroundStyle(appState.isOverspeedingNow ? HimaTheme.alertRed : .white)
                Text("KM/H")
                    .font(.system(size: compact ? 9 : 11, weight: .bold))
                    .foregroundStyle(HimaTheme.amber)
                if appState.recorder.isRecording {
                    HStack(spacing: 3) {
                        Circle().fill(HimaTheme.alertRed).frame(width: compact ? 5 : 7, height: compact ? 5 : 7)
                        Text(GeoMath.formatDistanceCompact(appState.recorder.distanceMeters))
                            .font(.system(size: compact ? 9 : 11, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    .padding(.top, compact ? 0 : 2)
                }
            }
            .frame(
                width: compact ? 68 : 88,
                height: compact ? (appState.recorder.isRecording ? 66 : 58) : (appState.recorder.isRecording ? 104 : 84)
            )
            .himaCard(
                cornerRadius: compact ? 15 : 20,
                strokeColor: (appState.isOverspeedingNow ? HimaTheme.alertRed : HimaTheme.amber).opacity(0.75)
            )
            .shadow(color: .black.opacity(0.55), radius: compact ? 6 : 10, y: compact ? 2 : 4)

            if let limit = appState.effectiveSpeedLimitKmh {
                VStack(spacing: 2) {
                    ZStack {
                        Circle()
                            .fill(.white)
                            .frame(width: compact ? 42 : 50, height: compact ? 42 : 50)
                        Circle()
                            .stroke(HimaTheme.alertRed, lineWidth: compact ? 4 : 5)
                            .frame(width: compact ? 38 : 46, height: compact ? 38 : 46)
                        Text("\(limit)")
                            .font(.system(size: compact ? 16 : 19, weight: .black, design: .rounded))
                            .foregroundStyle(.black)
                    }
                    .shadow(color: (appState.isOverspeedingNow ? HimaTheme.alertRed : .black).opacity(0.7), radius: appState.isOverspeedingNow ? 10 : 4)
                    if appState.roadSpeedService.isEstimatedFallback && appState.radarEngine.activeAlert?.speedLimitKmh == nil {
                        Text("EST.")
                            .font(.system(size: 8, weight: .black))
                            .foregroundStyle(HimaTheme.textSecondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func floatingActionButtons(compact: Bool) -> some View {
        let btnSize: CGFloat = compact ? 44 : 52
        let reportSize: CGFloat = compact ? 48 : 58

        if appState.locationEngine.isSimulating {
            Button {
                appState.locationEngine.stopSimulation()
                appState.showToast("Simulación detenida")
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "stop.fill")
                    Text("SIM")
                }
                .font(.caption.bold())
                .foregroundStyle(.black)
                .padding(.horizontal, compact ? 10 : 12)
                .frame(height: compact ? 36 : 40)
                .background(HimaTheme.routeCyan)
                .clipShape(Capsule())
            }
        }

        // Recenter map
        Button {
            recenterToken += 1
        } label: {
            if isMapFollowingUser {
                Image(systemName: "scope")
                    .font(.system(size: compact ? 17 : 20, weight: .bold))
                    .foregroundStyle(HimaTheme.textPrimary)
                    .frame(width: btnSize, height: btnSize)
                    .himaCard(cornerRadius: btnSize / 2)
            } else {
                Image(systemName: "location.north.fill")
                    .font(.system(size: compact ? 17 : 20, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: btnSize, height: btnSize)
                    .background(HimaTheme.amber)
                    .clipShape(Circle())
                    .shadow(color: HimaTheme.amber.opacity(0.55), radius: 8, y: 3)
            }
        }

        // Record Ride button
        Button {
            if appState.recorder.isRecording {
                pendingTerrain = .ruta
                pendingRouteName = ""
                showSaveRouteAlert = true
            } else {
                appState.locationEngine.setBackgroundTrackingEnabled(true)
                appState.recorder.startRecording(terrain: .ruta)
                appState.showToast("Grabando ruta GPS")
            }
        } label: {
            VStack(spacing: 1) {
                Image(systemName: appState.recorder.isRecording ? "stop.circle.fill" : "record.circle")
                    .font(.system(size: compact ? 18 : 22, weight: .bold))
                Text(appState.recorder.isRecording ? "FIN" : "REC")
                    .font(.system(size: compact ? 8 : 9, weight: .black))
            }
            .foregroundStyle(appState.recorder.isRecording ? .white : HimaTheme.alertRed)
            .frame(width: btnSize, height: btnSize)
            .background(appState.recorder.isRecording ? HimaTheme.alertRed : HimaTheme.bgCard)
            .clipShape(Circle())
            .overlay(Circle().stroke(HimaTheme.alertRed.opacity(0.75), lineWidth: 1.5))
        }

        // Waze-style Quick Report FAB
        Button {
            appState.showQuickReportSheet = true
        } label: {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: compact ? 19 : 22, weight: .bold))
                .foregroundStyle(.black)
                .frame(width: reportSize, height: reportSize)
                .background(HimaTheme.amber)
                .clipShape(Circle())
                .shadow(color: HimaTheme.amber.opacity(0.45), radius: 8, y: 4)
        }
    }

    private func activeETAStrip(compact: Bool) -> some View {
        HStack(spacing: compact ? 8 : 10) {
            VStack(alignment: .leading, spacing: compact ? 0 : 2) {
                Text(GeoMath.formatETA(remainingSeconds: appState.navigationEngine.remainingTimeSeconds))
                    .font(.system(size: compact ? 18 : 22, weight: .black, design: .rounded))
                    .foregroundStyle(HimaTheme.safeGreen)
                    .lineLimit(1)
                if !compact {
                    Text(appState.navigationEngine.waypoints.isEmpty ? "Llegada" : "Total")
                        .font(.caption2)
                        .foregroundStyle(HimaTheme.textSecondary)
                }
            }
            Divider().frame(height: compact ? 24 : 30)
            VStack(alignment: .leading, spacing: compact ? 0 : 2) {
                Text(GeoMath.formatDuration(appState.navigationEngine.remainingTimeSeconds))
                    .font(.system(size: compact ? 13 : 16, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let nextStop = appState.navigationEngine.waypoints.first {
                    Text("Parada: \(nextStop.name)")
                        .font(.system(size: compact ? 10 : 11, weight: .bold))
                        .foregroundStyle(HimaTheme.routeCyan)
                        .lineLimit(1)
                } else {
                    Text(GeoMath.formatDistance(appState.navigationEngine.remainingDistanceMeters))
                        .font(.system(size: compact ? 10 : 12))
                        .foregroundStyle(HimaTheme.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if !appState.navigationEngine.isFollowingGPXTrack {
                Button {
                    showAddWaypointSheet = true
                } label: {
                    if compact {
                        Image(systemName: "plus")
                            .font(.caption.bold())
                            .foregroundStyle(.black)
                            .frame(width: 34, height: 34)
                            .background(HimaTheme.routeCyan)
                            .clipShape(Circle())
                    } else {
                        Label("Parada", systemImage: "plus")
                            .font(.caption.bold())
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .frame(height: 40)
                            .background(HimaTheme.routeCyan)
                            .clipShape(Capsule())
                    }
                }
            }
            Button {
                appState.navigationEngine.stopNavigation()
                appState.locationEngine.stopSimulation()
            } label: {
                Text("Salir")
                    .font((compact ? Font.caption : Font.subheadline).bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, compact ? 12 : 16)
                    .frame(height: compact ? 34 : 40)
                    .background(HimaTheme.alertRed)
                    .clipShape(Capsule())
            }
        }
        .padding(.horizontal, compact ? 10 : 14)
        .padding(.vertical, compact ? 6 : 10)
        .himaCard(cornerRadius: compact ? 16 : 20, strokeColor: HimaTheme.borderSubtle)
    }

    private func recalculateSelectedDestination() {
        guard let dest = appState.navigationEngine.destinationCoordinate else { return }
        let name = appState.navigationEngine.destinationName
        let origin = appState.locationEngine.currentLocation?.coordinate
        let cams = appState.allCamerasSnapshot()
        Task {
            await appState.navigationEngine.calculateRoutes(
                to: dest,
                name: name,
                from: origin,
                cameras: cams,
                radarEngine: appState.radarEngine
            )
        }
    }
}

private struct RouteWeatherSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                HimaTheme.bgPrimary.ignoresSafeArea()
                if let report = appState.weatherService.routeWeatherReport, !report.checkpoints.isEmpty {
                    List {
                        Section {
                            HStack(spacing: 10) {
                                Image(systemName: report.hasRainRisk ? "cloud.rain.fill" : (report.hasStrongCrosswind ? "wind" : "sun.max.fill"))
                                    .font(.title2)
                                    .foregroundStyle(report.hasRainRisk ? HimaTheme.routeCyan : (report.hasStrongCrosswind ? HimaTheme.warningOrange : HimaTheme.safeGreen))
                                Text(report.summaryText)
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.white)
                            }
                            .listRowBackground(HimaTheme.bgCard)
                        }

                        Section("Pronóstico por tramo según hora estimada") {
                            ForEach(report.checkpoints) { cp in
                                HStack(spacing: 12) {
                                    Image(systemName: cp.symbolName)
                                        .font(.title3)
                                        .foregroundStyle(cp.isRainRisk ? HimaTheme.routeCyan : HimaTheme.amber)
                                        .frame(width: 28)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(cp.label)
                                                .font(.subheadline.bold())
                                                .foregroundStyle(.white)
                                            Text(String(format: "km %.0f", cp.distanceKm))
                                                .font(.caption2.bold())
                                                .foregroundStyle(HimaTheme.textSecondary)
                                        }
                                        HStack(spacing: 6) {
                                            Text(cp.eta, style: .time)
                                            Text("•")
                                            Text(cp.conditionLabel)
                                            Text("•")
                                            Text("\(cp.precipitationProbability)% lluvia")
                                                .foregroundStyle(cp.isRainRisk ? HimaTheme.routeCyan : HimaTheme.textSecondary)
                                        }
                                        .font(.caption2)
                                        .foregroundStyle(HimaTheme.textSecondary)
                                    }
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 2) {
                                        Text("\(Int(cp.temperatureC.rounded()))°C")
                                            .font(.subheadline.bold())
                                            .foregroundStyle(.white)
                                        Text("Lat. \(Int(cp.crosswindKmh.rounded())) km/h")
                                            .font(.caption2.bold())
                                            .foregroundStyle(cp.isStrongCrosswind ? HimaTheme.warningOrange : HimaTheme.textSecondary)
                                    }
                                }
                                .padding(.vertical, 3)
                                .listRowBackground(HimaTheme.bgCard)
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                } else {
                    Text("No hay datos de clima por tramo disponibles todavía.")
                        .foregroundStyle(HimaTheme.textSecondary)
                }
            }
            .navigationTitle("Clima en Ruta")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Listo") { dismiss() }
                        .foregroundStyle(HimaTheme.amber)
                }
            }
        }
    }
}
