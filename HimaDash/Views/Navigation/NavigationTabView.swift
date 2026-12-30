import SwiftUI
import SwiftData
import MapKit
import CoreLocation

struct NavigationTabView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.modelContext) private var modelContext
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
    @State private var pendingRouteName = ""
    @State private var pendingTerrain: TerrainTag = .ruta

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
            // Full-screen interactive MapKit cockpit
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
                shouldCaptureSnapshots: appState.tripperManager.connectionState == .projecting || appState.tripperManager.isSimulatorPreviewActive,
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
            .ignoresSafeArea(edges: .top)

            // Overlay HUD controls
            VStack(spacing: 10) {
                topHUDArea
                    .padding(.horizontal, 12)
                    .padding(.top, 8)

                // Weather, Lean Telemetry, Day Sun & Utility Controls
                HStack(spacing: 6) {
                    if let wx = appState.weatherService.currentWeather {
                        HStack(spacing: 4) {
                            Image(systemName: wx.symbolName)
                                .foregroundStyle(HimaTheme.amber)
                            Text("\(Int(wx.temperatureC.rounded()))° • \(Int(wx.windSpeedKmh.rounded())) km/h")
                                .font(.caption2.bold())
                                .foregroundStyle(pillForeground)
                            if wx.precipitationProbability >= 25 {
                                Text("\(wx.precipitationProbability)%")
                                    .font(.caption2.bold())
                                    .foregroundStyle(appState.isDaySunModeActive ? .blue : HimaTheme.routeCyan)
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(pillBackground)
                        .clipShape(Capsule())
                    }

                    if appState.safetyService.isTelemetryEnabled &&
                        (appState.recorder.isRecording || appState.navigationEngine.isNavigating || appState.locationEngine.speedKmh >= 8) {
                        Button {
                            appState.safetyService.calibrateLeanZero()
                            appState.showToast("Inclinación calibrada en 0°")
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "angle")
                                    .foregroundStyle(HimaTheme.amber)
                                Text("\(Int(abs(appState.safetyService.leanAngleDegrees).rounded()))°")
                                    .font(.caption2.bold())
                                    .foregroundStyle(pillForeground)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(pillBackground)
                            .clipShape(Capsule())
                        }
                    }

                    if let avg = appState.radarEngine.activeSectionAvgSpeedKmh,
                       let lim = appState.radarEngine.activeSectionLimitKmh {
                        Text("TRAMO \(Int(avg.rounded()))/\(lim)")
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(avg > Double(lim) ? HimaTheme.alertRed : HimaTheme.warningOrange)
                            .clipShape(Capsule())
                    }

                    Spacer()

                    Button {
                        appState.cycleMapDisplayTheme()
                    } label: {
                        Image(systemName: appState.mapDisplayTheme.systemImage)
                            .font(.caption.bold())
                            .foregroundStyle(appState.isDaySunModeActive ? .orange : HimaTheme.amber)
                            .frame(minWidth: 40, minHeight: 40)
                            .background(pillBackground)
                            .clipShape(Circle())
                    }

                    Button {
                        appState.isPocketModeActive = true
                    } label: {
                        Image(systemName: "moon.fill")
                            .font(.caption.bold())
                            .foregroundStyle(appState.isDaySunModeActive ? .black : HimaTheme.amber)
                            .frame(minWidth: 40, minHeight: 40)
                            .background(pillBackground)
                            .clipShape(Circle())
                    }

                    Button {
                        if let url = appState.safetyService.whatsAppShareURL(coord: appState.locationEngine.currentLocation?.coordinate) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Image(systemName: "paperplane.fill")
                            .font(.caption.bold())
                            .foregroundStyle(appState.isDaySunModeActive ? .blue : HimaTheme.routeCyan)
                            .frame(minWidth: 40, minHeight: 40)
                            .background(pillBackground)
                            .clipShape(Circle())
                    }
                }
                .padding(.horizontal, 12)

                // Approaching Uruguay MTOP Toll Pill
                if let toll = appState.tollMonitor.activeApproachingToll {
                    HStack(spacing: 6) {
                        Image(systemName: "road.lanes")
                            .foregroundStyle(HimaTheme.amber)
                        Text("Peaje \(toll.booth.name) • \(GeoMath.formatDistanceCompact(toll.distanceMeters)) (Telepeaje)")
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.82))
                    .overlay(Capsule().stroke(HimaTheme.amber.opacity(0.75), lineWidth: 1))
                    .clipShape(Capsule())
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                // Waze-style Active Radar Alert Card
                if let alert = appState.radarEngine.activeAlert {
                    activeRadarBanner(alert)
                        .padding(.horizontal, 12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                // Active Tripper Dash pill when connected/simulating
                if appState.tripperManager.connectionState == .projecting {
                    HStack(spacing: 6) {
                        Circle().fill(HimaTheme.safeGreen).frame(width: 8, height: 8)
                        Text("Tripper Dash TFT en vivo • \(Int(appState.tripperManager.actualFPS.rounded())) FPS")
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.75))
                    .clipShape(Capsule())
                }

                Spacer()

                // Floating Long-Press Pin Card
                if let pinCoord = droppedPinCoord {
                    droppedPinCard(pinCoord)
                        .padding(.horizontal, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                // Bottom area: either RoutePreviewSheet card or Riding Controls HUD
                if !appState.navigationEngine.isNavigating &&
                    (!appState.navigationEngine.routeOptions.isEmpty ||
                     (appState.navigationEngine.isSearchingRoutes && appState.navigationEngine.destinationCoordinate != nil)) {
                    routeOptionsCard
                        .padding(.horizontal, 12)
                        .padding(.bottom, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    bottomRidingHUD
                        .padding(.horizontal, 12)
                        .padding(.bottom, 10)
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: appState.radarEngine.activeAlert?.id)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: appState.tollMonitor.activeApproachingToll?.booth.id)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: droppedPinCoord != nil)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: appState.navigationEngine.routeOptions.count)
            .animation(.spring(response: 0.35, dampingFraction: 0.85), value: appState.navigationEngine.isNavigating)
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

    private func droppedPinCard(_ coord: CLLocationCoordinate2D) -> some View {
        VStack(spacing: 10) {
            HStack {
                Image(systemName: "mappin.and.ellipse")
                    .foregroundStyle(HimaTheme.amber)
                VStack(alignment: .leading, spacing: 1) {
                    Text(droppedPinTitle)
                        .font(.subheadline.bold())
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
                        .font(.title3)
                        .foregroundStyle(HimaTheme.textSecondary)
                }
            }

            HStack(spacing: 8) {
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
                        .frame(maxWidth: .infinity, minHeight: 36)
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
                            .padding(.horizontal, 10)
                            .frame(minHeight: 36)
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
                        .frame(width: 38, height: 36)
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
                        .frame(width: 38, height: 36)
                        .background(HimaTheme.bgElevated)
                        .clipShape(Capsule())
                }
            }
        }
        .padding(12)
        .himaCard(cornerRadius: 18, strokeColor: HimaTheme.amber.opacity(0.65))
    }

    // MARK: - Top HUD

    @ViewBuilder
    private var topHUDArea: some View {
        if appState.navigationEngine.isNavigating {
            HStack(spacing: 14) {
                Image(systemName: appState.navigationEngine.currentManeuver.systemImage)
                    .font(.system(size: 36, weight: .black))
                    .foregroundStyle(HimaTheme.amber)
                    .frame(width: 58, height: 58)
                    .background(HimaTheme.bgElevated)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(GeoMath.formatDistance(appState.navigationEngine.distanceToNextTurnMeters))
                        .font(.system(size: 28, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                    Text(appState.navigationEngine.currentInstruction.isEmpty ? "Continuá por la ruta" : appState.navigationEngine.currentInstruction)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(HimaTheme.routeCyan)
                        .lineLimit(2)
                }
                Spacer()
            }
            .padding(14)
            .himaCard(cornerRadius: 22, strokeColor: HimaTheme.routeCyan.opacity(0.65))
            .shadow(color: .black.opacity(0.55), radius: 12, y: 6)
        } else {
            VStack(spacing: 8) {
                HStack(spacing: 0) {
                    Button {
                        showSearchSheet = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 18, weight: .bold))
                                .foregroundStyle(HimaTheme.amber)
                            Text(appState.navigationEngine.isSearchingRoutes ? "Calculando ruta…" : "¿A dónde vamos en la Hima?")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(HimaTheme.textPrimary)
                            Spacer()
                            if appState.navigationEngine.isSearchingRoutes {
                                ProgressView().tint(HimaTheme.amber)
                            }
                        }
                        .padding(.leading, 16)
                        .padding(.trailing, 8)
                        .frame(minHeight: 54)
                    }

                    Button {
                        showVoiceSearchSheet = true
                    } label: {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(HimaTheme.amber)
                            .frame(width: 48, height: 54)
                    }
                }
                .himaCard(cornerRadius: 18, strokeColor: HimaTheme.amber.opacity(0.45))
                .shadow(color: .black.opacity(0.45), radius: 10, y: 4)

                if let err = appState.navigationEngine.searchErrorMessage {
                    Text(err)
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(HimaTheme.alertRed.opacity(0.9))
                        .clipShape(Capsule())
                }
            }
        }
    }

    // MARK: - Waze-style Active Radar Banner

    private func activeRadarBanner(_ alert: ActiveRadarAlert) -> some View {
        let bgColor: Color = alert.isOverspeeding ? HimaTheme.alertRed : (alert.severity == .imminent ? HimaTheme.warningOrange : HimaTheme.bgCard)
        let borderColor: Color = alert.isOverspeeding ? .white : HimaTheme.amber
        let textColor: Color = (alert.isOverspeeding || alert.severity == .imminent) ? .white : HimaTheme.textPrimary

        return HStack(spacing: 12) {
            Image(systemName: alert.kind.systemImage)
                .font(.system(size: 28, weight: .black))
                .foregroundStyle(alert.isOverspeeding ? .white : alert.kind.color)
                .frame(width: 48, height: 48)
                .background(Color.black.opacity(0.25))
                .clipShape(Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(alert.isOverspeeding ? "¡EXCESO DE VELOCIDAD!" : alert.kind.displayName.uppercased())
                    .font(.system(size: 12, weight: .black))
                    .foregroundStyle(textColor.opacity(0.9))
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(GeoMath.formatDistance(alert.distanceMeters))
                        .font(.system(size: 24, weight: .black, design: .rounded))
                        .foregroundStyle(textColor)
                    Text(alert.name)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(textColor.opacity(0.85))
                        .lineLimit(1)
                }
            }
            Spacer()

            if let limit = alert.speedLimitKmh {
                ZStack {
                    Circle().fill(.white).frame(width: 50, height: 50)
                    Circle().stroke(HimaTheme.alertRed, lineWidth: 5).frame(width: 46, height: 46)
                    Text("\(limit)")
                        .font(.system(size: 19, weight: .black, design: .rounded))
                        .foregroundStyle(.black)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(bgColor.opacity(0.96))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(borderColor, lineWidth: 2)
        )
        .shadow(color: bgColor.opacity(0.5), radius: 12, y: 4)
    }

    // MARK: - Route Options Preview Sheet

    private var routeOptionsCard: some View {
        VStack(spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(appState.navigationEngine.destinationName)
                        .font(.headline.bold())
                        .foregroundStyle(HimaTheme.textPrimary)
                        .lineLimit(1)
                    Text("Elegí una ruta • revisá radares en el camino")
                        .font(.caption)
                        .foregroundStyle(HimaTheme.textSecondary)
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
                            .font(.title3)
                            .foregroundStyle(existing != nil ? HimaTheme.amber : HimaTheme.textSecondary)
                    }
                    .padding(.trailing, 4)
                }
                Button {
                    appState.navigationEngine.stopNavigation()
                    appState.locationEngine.stopSimulation()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(HimaTheme.textSecondary)
                }
            }

            if appState.navigationEngine.routeOptions.isEmpty && appState.navigationEngine.isSearchingRoutes {
                HStack(spacing: 10) {
                    ProgressView().tint(HimaTheme.amber)
                    Text("Recalculando opciones…")
                        .font(.subheadline)
                        .foregroundStyle(HimaTheme.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
            }

            ForEach(appState.navigationEngine.routeOptions) { opt in
                let isSelected = (opt.id == appState.navigationEngine.selectedOptionID)
                Button {
                    appState.navigationEngine.selectedOptionID = opt.id
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(opt.label)
                                    .font(.subheadline.bold())
                                    .foregroundStyle(isSelected ? HimaTheme.routeCyan : HimaTheme.textPrimary)
                                if opt.radarsOnRouteCount > 0 {
                                    HStack(spacing: 3) {
                                        Image(systemName: "camera.metering.spot")
                                        Text("\(opt.radarsOnRouteCount)")
                                    }
                                    .font(.caption2.bold())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(HimaTheme.alertRed)
                                    .clipShape(Capsule())
                                } else {
                                    Text("Sin radares")
                                        .font(.caption2.bold())
                                        .foregroundStyle(HimaTheme.safeGreen)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(HimaTheme.safeGreen.opacity(0.18))
                                        .clipShape(Capsule())
                                }

                                if !opt.tollsOnRoute.isEmpty {
                                    Text("\(opt.tollsOnRoute.count) peaje\(opt.tollsOnRoute.count == 1 ? "" : "s")")
                                        .font(.caption2.bold())
                                        .foregroundStyle(.black)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(HimaTheme.amber)
                                        .clipShape(Capsule())
                                } else {
                                    Text("Sin peajes")
                                        .font(.caption2.bold())
                                        .foregroundStyle(HimaTheme.textSecondary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(HimaTheme.bgPrimary.opacity(0.55))
                                        .clipShape(Capsule())
                                }
                            }
                            Text(opt.subtitle)
                                .font(.caption)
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
                                .font(.subheadline.bold())
                                .foregroundStyle(HimaTheme.textPrimary)
                            Text(GeoMath.formatDistance(opt.totalDistanceMeters))
                                .font(.caption)
                                .foregroundStyle(HimaTheme.textSecondary)
                        }
                    }
                    .padding(12)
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

            // 17L Tank Range Warning Banner
            if let chosen = appState.navigationEngine.selectedOption {
                let tankStatus = GarageStats.remainingTankStatus(
                    currentOdometerKm: appState.motorcycleOdometerKm,
                    entries: fuelLogs
                )
                let selectedDistKm = chosen.totalDistanceMeters / 1000.0
                if tankStatus.hasFuelBaseline && selectedDistKm > tankStatus.estimatedRemainingKm * 0.85 {
                    HStack(spacing: 8) {
                        Image(systemName: "fuelpump.fill")
                            .foregroundStyle(HimaTheme.amber)
                        Text("Autonomía est.: ~\(Int(tankStatus.estimatedRemainingKm.rounded())) km (ruta \(Int(selectedDistKm.rounded())) km)")
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .lineLimit(2)
                        Spacer()
                        Button("+ ANCAP") {
                            let origin = appState.locationEngine.currentLocation?.coordinate ?? CLLocationCoordinate2D(latitude: -34.9011, longitude: -56.1645)
                            let cams = appState.allCamerasSnapshot()
                            Task {
                                await appState.navigationEngine.searchNearestPOIForWaypoint(
                                    query: "ANCAP",
                                    from: origin,
                                    cameras: cams,
                                    radarEngine: appState.radarEngine
                                )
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
                        if let dest = appState.navigationEngine.destinationCoordinate {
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
                ))
                .font(.caption.bold())
                .tint(HimaTheme.amber)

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

            if let destWx = appState.weatherService.destinationWeather {
                HStack(spacing: 6) {
                    Image(systemName: destWx.symbolName).foregroundStyle(HimaTheme.amber)
                    Text("Destino: \(Int(destWx.temperatureC.rounded()))°C • \(destWx.conditionLabel) • Viento \(Int(destWx.windSpeedKmh.rounded())) km/h")
                        .font(.caption2)
                        .foregroundStyle(HimaTheme.textSecondary)
                    Spacer()
                }
            }

            HStack(spacing: 10) {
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
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(GloveButtonStyle(background: HimaTheme.amber, foreground: .black))
                .disabled(appState.navigationEngine.selectedOption == nil)
            }
        }
        .padding(14)
        .himaCard(cornerRadius: 22, strokeColor: HimaTheme.amber.opacity(0.5))
        .shadow(color: .black.opacity(0.6), radius: 14, y: 6)
    }

    // MARK: - Bottom Riding HUD

    private var bottomRidingHUD: some View {
        VStack(spacing: 10) {
            HStack(alignment: .bottom) {
                // Digital Speedometer + Live Street Speed Limit Sign
                HStack(alignment: .bottom, spacing: 8) {
                    VStack(spacing: 4) {
                        Text("\(Int(appState.locationEngine.speedKmh.rounded()))")
                            .font(.system(size: 38, weight: .black, design: .rounded))
                            .foregroundStyle(appState.isOverspeedingNow ? HimaTheme.alertRed : .white)
                        Text("KM/H")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(HimaTheme.amber)
                        if appState.recorder.isRecording {
                            HStack(spacing: 4) {
                                Circle().fill(HimaTheme.alertRed).frame(width: 7, height: 7)
                                Text(GeoMath.formatDistanceCompact(appState.recorder.distanceMeters))
                                    .font(.caption2.bold())
                                    .foregroundStyle(.white)
                            }
                            .padding(.top, 2)
                        }
                    }
                    .frame(width: 88, height: appState.recorder.isRecording ? 104 : 84)
                    .himaCard(cornerRadius: 20, strokeColor: (appState.isOverspeedingNow ? HimaTheme.alertRed : HimaTheme.amber).opacity(0.75))
                    .shadow(color: .black.opacity(0.55), radius: 10, y: 4)

                    if let limit = appState.effectiveSpeedLimitKmh {
                        VStack(spacing: 2) {
                            ZStack {
                                Circle()
                                    .fill(.white)
                                    .frame(width: 50, height: 50)
                                Circle()
                                    .stroke(HimaTheme.alertRed, lineWidth: 5)
                                    .frame(width: 46, height: 46)
                                Text("\(limit)")
                                    .font(.system(size: 19, weight: .black, design: .rounded))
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

                Spacer()

                // Right-side Glove-friendly floating buttons
                VStack(spacing: 10) {
                    if appState.locationEngine.isSimulating {
                        Button {
                            appState.locationEngine.stopSimulation()
                            appState.showToast("Simulación detenida")
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "stop.fill")
                                Text("SIM")
                            }
                            .font(.caption.bold())
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .frame(height: 40)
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
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(HimaTheme.textPrimary)
                                .frame(width: 52, height: 52)
                                .himaCard(cornerRadius: 26)
                        } else {
                            Image(systemName: "location.north.fill")
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(.black)
                                .frame(width: 52, height: 52)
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
                                .font(.system(size: 22, weight: .bold))
                            Text(appState.recorder.isRecording ? "FIN" : "REC")
                                .font(.system(size: 9, weight: .black))
                        }
                        .foregroundStyle(appState.recorder.isRecording ? .white : HimaTheme.alertRed)
                        .frame(width: 52, height: 52)
                        .background(appState.recorder.isRecording ? HimaTheme.alertRed : HimaTheme.bgCard)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(HimaTheme.alertRed.opacity(0.75), lineWidth: 1.5))
                    }

                    // Waze-style Quick Report FAB (+)
                    Button {
                        appState.showQuickReportSheet = true
                    } label: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 58, height: 58)
                            .background(HimaTheme.amber)
                            .clipShape(Circle())
                            .shadow(color: HimaTheme.amber.opacity(0.45), radius: 8, y: 4)
                    }
                }
            }

            // Glove-friendly Mini Music Controls Bar
            HStack(spacing: 6) {
                Image(systemName: "music.note")
                    .foregroundStyle(HimaTheme.amber)
                Text(appState.musicService.currentTitle)
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer()
                Button { appState.musicService.skipPrevious() } label: {
                    Image(systemName: "backward.fill")
                        .foregroundStyle(.white)
                        .frame(minWidth: 44, minHeight: 44)
                }
                Button { appState.musicService.togglePlayPause() } label: {
                    Image(systemName: appState.musicService.isPlaying ? "pause.fill" : "play.fill")
                        .foregroundStyle(HimaTheme.amber)
                        .frame(minWidth: 44, minHeight: 44)
                }
                Button { appState.musicService.skipNext() } label: {
                    Image(systemName: "forward.fill")
                        .foregroundStyle(.white)
                        .frame(minWidth: 44, minHeight: 44)
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 4)
            .padding(.vertical, 2)
            .himaCard(cornerRadius: 16)

            // Active Navigation Bottom ETA Strip
            if appState.navigationEngine.isNavigating {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(GeoMath.formatETA(remainingSeconds: appState.navigationEngine.remainingTimeSeconds))
                            .font(.system(size: 22, weight: .black, design: .rounded))
                            .foregroundStyle(HimaTheme.safeGreen)
                        Text(appState.navigationEngine.waypoints.isEmpty ? "Llegada" : "Total")
                            .font(.caption2)
                            .foregroundStyle(HimaTheme.textSecondary)
                    }
                    Divider().frame(height: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(GeoMath.formatDuration(appState.navigationEngine.remainingTimeSeconds))
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                        if let nextStop = appState.navigationEngine.waypoints.first {
                            Text("Parada: \(nextStop.name)")
                                .font(.caption2.bold())
                                .foregroundStyle(HimaTheme.routeCyan)
                                .lineLimit(1)
                        } else {
                            Text(GeoMath.formatDistance(appState.navigationEngine.remainingDistanceMeters))
                                .font(.caption)
                                .foregroundStyle(HimaTheme.textSecondary)
                        }
                    }
                    Spacer()
                    if !appState.navigationEngine.isFollowingGPXTrack {
                        Button {
                            showAddWaypointSheet = true
                        } label: {
                            Label("Parada", systemImage: "plus")
                                .font(.caption.bold())
                                .foregroundStyle(.black)
                                .padding(.horizontal, 12)
                                .frame(height: 40)
                                .background(HimaTheme.routeCyan)
                                .clipShape(Capsule())
                        }
                    }
                    Button {
                        appState.navigationEngine.stopNavigation()
                        appState.locationEngine.stopSimulation()
                    } label: {
                        Text("Salir")
                            .font(.subheadline.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .frame(height: 40)
                            .background(HimaTheme.alertRed)
                            .clipShape(Capsule())
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .himaCard(cornerRadius: 20, strokeColor: HimaTheme.borderSubtle)
            }
        }
    }
}
