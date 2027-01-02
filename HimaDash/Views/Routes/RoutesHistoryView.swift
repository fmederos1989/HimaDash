import SwiftUI
import SwiftData
import Charts

struct RoutesHistoryView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \RideRoute.startedAt, order: .reverse) private var routes: [RideRoute]

    @State private var displayMode: Int = 0 // 0 = Global Map, 1 = List, 2 = Stats
    @State private var terrainFilter: TerrainTag? = nil
    @State private var statsPeriod: RideStatisticsPeriod = .thisYear
    @State private var selectedRouteID: UUID? = nil
    @State private var fitAllToken: Int = 0
    @State private var routeToOpen: RideRoute? = nil

    private var filteredRoutes: [RideRoute] {
        guard let filter = terrainFilter else { return routes }
        return routes.filter { $0.terrainTag == filter }
    }

    private var totalDistanceKm: Double {
        routes.reduce(0) { $0 + $1.distanceMeters } / 1000.0
    }

    private var totalHours: Double {
        routes.reduce(0) { $0 + $1.movingDurationSeconds } / 3600.0
    }

    private var maxSpeedRecord: Double {
        routes.map { $0.maxSpeedKmh }.max() ?? 0
    }

    var body: some View {
        NavigationStack {
            ZStack {
                HimaTheme.bgPrimary.ignoresSafeArea()

                VStack(spacing: 10) {
                    // Lifetime Odometer Stats Strip
                    HStack(spacing: 8) {
                        statChip(value: String(format: "%.0f km", totalDistanceKm), label: "Total")
                        statChip(value: "\(routes.count)", label: "Rutas")
                        statChip(value: String(format: "%.1f h", totalHours), label: "Tiempo")
                        statChip(value: "\(Int(maxSpeedRecord.rounded())) km/h", label: "Máx.")
                    }
                    .padding(.horizontal)

                    // Mode Switcher & Terrain Filter
                    HStack(spacing: 10) {
                        Picker("Vista", selection: $displayMode) {
                            Text("Mapa Global").tag(0)
                            Text("Mis Viajes").tag(1)
                            Text("Estadísticas").tag(2)
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.horizontal)

                    if displayMode != 2 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                filterPill(title: "Todas", isSelected: terrainFilter == nil, color: HimaTheme.amber) {
                                    terrainFilter = nil
                                }
                                ForEach(TerrainTag.allCases) { tag in
                                    filterPill(title: tag.displayName, isSelected: terrainFilter == tag, color: tag.color) {
                                        terrainFilter = (terrainFilter == tag) ? nil : tag
                                        if let sel = selectedRouteID, !filteredRoutes.contains(where: { $0.id == sel }) {
                                            selectedRouteID = nil
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal)
                        }
                    }

                    // Active recording status bar
                    if appState.recorder.isRecording {
                        activeRecordingBar
                            .padding(.horizontal)
                    }

                    if displayMode == 0 {
                        globalMapView
                    } else if displayMode == 1 {
                        routeListView
                    } else {
                        rideStatsView
                    }
                }
                .padding(.top, 8)
            }
            .navigationTitle("Mis Rutas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if displayMode == 0 {
                        Button {
                            fitAllToken += 1
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .foregroundStyle(HimaTheme.amber)
                        }
                    } else if displayMode == 1 {
                        Button {
                            if appState.recorder.isRecording {
                                if let saved = appState.recorder.finishAndSave() {
                                    appState.showToast("Ruta '\(saved.name)' guardada")
                                } else {
                                    appState.showToast("Recorrido muy corto (<15 m), no se guardó")
                                }
                            } else {
                                appState.locationEngine.setBackgroundTrackingEnabled(true)
                                appState.recorder.startRecording(terrain: .ruta)
                                appState.showToast("Grabando ruta GPS")
                            }
                        } label: {
                            Image(systemName: appState.recorder.isRecording ? "stop.circle.fill" : "record.circle")
                                .foregroundStyle(HimaTheme.alertRed)
                        }
                    }
                }
            }
            .navigationDestination(item: $routeToOpen) { route in
                RouteDetailView(route: route)
            }
        }
    }

    private var globalMapView: some View {
        ZStack(alignment: .bottom) {
            AllRoutesMapRepresentable(
                routes: filteredRoutes,
                selectedRouteID: $selectedRouteID,
                fitAllToken: fitAllToken
            )
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.horizontal, 10)
            .padding(.bottom, 10)

            if let selID = selectedRouteID, let route = filteredRoutes.first(where: { $0.id == selID }) {
                Button {
                    routeToOpen = route
                } label: {
                    HStack(spacing: 12) {
                        Circle()
                            .fill(Color(hex: route.colorHex))
                            .frame(width: 14, height: 14)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(route.name)
                                .font(.subheadline.bold())
                                .foregroundStyle(HimaTheme.textPrimary)
                                .lineLimit(1)
                            Text("\(GeoMath.formatDistance(route.distanceMeters)) • \(GeoMath.formatDuration(route.movingDurationSeconds)) • \(route.terrainTag.displayName)")
                                .font(.caption)
                                .foregroundStyle(HimaTheme.textSecondary)
                        }
                        Spacer()
                        Text("Ver")
                            .font(.caption.bold())
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(HimaTheme.amber)
                            .clipShape(Capsule())
                    }
                    .padding(14)
                    .himaCard(cornerRadius: 18, strokeColor: Color(hex: route.colorHex).opacity(0.75))
                    .shadow(color: .black.opacity(0.55), radius: 10, y: 4)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 22)
            } else if routes.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "map.fill")
                        .font(.title2)
                        .foregroundStyle(HimaTheme.amber)
                    Text("Tocá REC en Navegar para grabar tus primeras rutas")
                        .font(.caption.bold())
                        .foregroundStyle(HimaTheme.textPrimary)
                        .multilineTextAlignment(.center)
                }
                .padding(14)
                .himaCard(cornerRadius: 16)
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
        }
    }

    private var routeListView: some View {
        Group {
            if filteredRoutes.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "road.lanes")
                        .font(.system(size: 46))
                        .foregroundStyle(HimaTheme.textSecondary)
                    Text("No hay rutas guardadas todavía")
                        .font(.headline)
                        .foregroundStyle(HimaTheme.textPrimary)
                    Text("Activá REC cuando salgas en la Himalayan 450 y después vas a ver cada recorrido acá y en el Mapa Global.")
                        .font(.subheadline)
                        .foregroundStyle(HimaTheme.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 36)
                    Toggle("Auto-grabar al salir a rodar (>15 km/h)", isOn: Binding(
                        get: { appState.recorder.autoRecordEnabled },
                        set: { appState.recorder.autoRecordEnabled = $0 }
                    ))
                        .padding()
                        .himaCard(cornerRadius: 16)
                        .padding(.horizontal, 24)
                    Spacer()
                }
            } else {
                List {
                    Section {
                        Toggle("Auto-grabar al detectar viaje", isOn: Binding(
                            get: { appState.recorder.autoRecordEnabled },
                            set: { appState.recorder.autoRecordEnabled = $0 }
                        ))
                            .tint(HimaTheme.amber)
                    }
                    .listRowBackground(HimaTheme.bgCard)

                    Section {
                        ForEach(filteredRoutes) { route in
                            Button {
                                routeToOpen = route
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: route.terrainTag.systemImage)
                                        .font(.system(size: 18, weight: .bold))
                                        .foregroundStyle(Color(hex: route.colorHex))
                                        .frame(width: 42, height: 42)
                                        .background(Color(hex: route.colorHex).opacity(0.15))
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(route.name)
                                            .font(.subheadline.bold())
                                            .foregroundStyle(HimaTheme.textPrimary)
                                        HStack(spacing: 8) {
                                            Text(GeoMath.formatDistance(route.distanceMeters))
                                            Text("•")
                                            Text(GeoMath.formatDuration(route.movingDurationSeconds))
                                            Text("•")
                                            Text(route.startedAt, style: .date)
                                        }
                                        .font(.caption)
                                        .foregroundStyle(HimaTheme.textSecondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(HimaTheme.textSecondary)
                                }
                                .padding(.vertical, 4)
                            }
                            .listRowBackground(HimaTheme.bgCard)
                        }
                        .onDelete { offsets in
                            let toDelete = offsets.map { filteredRoutes[$0] }
                            for deleted in toDelete {
                                if selectedRouteID == deleted.id {
                                    selectedRouteID = nil
                                }
                                modelContext.delete(deleted)
                            }
                            try? modelContext.save()
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
    }

    private var activeRecordingBar: some View {
        HStack(spacing: 10) {
            Circle().fill(appState.recorder.isPaused ? HimaTheme.amber : HimaTheme.alertRed).frame(width: 10, height: 10)
            Text("\(appState.recorder.isPaused ? "PAUSADO" : "GRABANDO") • \(GeoMath.formatDistanceCompact(appState.recorder.distanceMeters)) • \(GeoMath.formatChrono(appState.recorder.movingDurationSeconds))")
                .font(.caption.bold())
                .foregroundStyle(.white)
            Spacer()
            Button(appState.recorder.isPaused ? "Reanudar" : "Pausa") {
                appState.recorder.togglePause()
            }
            .font(.caption.bold())
            .foregroundStyle(HimaTheme.amber)
            Button("Guardar") {
                if let saved = appState.recorder.finishAndSave() {
                    appState.showToast("Ruta '\(saved.name)' guardada")
                } else {
                    appState.showToast("Recorrido muy corto (<15 m), no se guardó")
                }
            }
            .font(.caption.bold())
            .foregroundStyle(.black)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(HimaTheme.safeGreen)
            .clipShape(Capsule())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(HimaTheme.bgElevated)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func statChip(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 15, weight: .black, design: .rounded))
                .foregroundStyle(HimaTheme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.caption2)
                .foregroundStyle(HimaTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
        .himaCard(cornerRadius: 12)
    }

    private var rideStatsView: some View {
        let stats = RideStatisticsCalculator.compute(routes: routes, period: statsPeriod)
        return ScrollView {
            VStack(spacing: 14) {
                Picker("Período", selection: $statsPeriod) {
                    ForEach(RideStatisticsPeriod.allCases) { p in
                        Text(p.displayName).tag(p)
                    }
                }
                .pickerStyle(.segmented)

                if stats.rideCount == 0 {
                    VStack(spacing: 10) {
                        Image(systemName: "chart.bar.xaxis")
                            .font(.system(size: 40))
                            .foregroundStyle(HimaTheme.textSecondary)
                        Text("Sin rodadas en \(statsPeriod.displayName.lowercased())")
                            .font(.headline)
                            .foregroundStyle(HimaTheme.textPrimary)
                        Text("Cuando grabes recorridos con REC o Auto-Rec vas a ver tus estadísticas mensuales, terrenos y récords acá.")
                            .font(.caption)
                            .foregroundStyle(HimaTheme.textSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity)
                    .himaCard(cornerRadius: 18)
                } else {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        statChip(value: String(format: "%.0f km", stats.totalDistanceKm), label: "Distancia")
                        statChip(value: "\(stats.rideCount)", label: "Rodadas")
                        statChip(value: String(format: "%.1f h", stats.totalHours), label: "Tiempo")
                        statChip(value: String(format: "%.0f m", stats.totalElevationGainMeters), label: "Desnivel +")
                        statChip(value: String(format: "%.1f km", stats.longestRideKm), label: "Más larga")
                        statChip(value: stats.maxLeanDegrees >= 1 ? "\(Int(stats.maxLeanDegrees.rounded()))°" : "--", label: "Inclin. máx.")
                    }

                    if !stats.monthlyBuckets.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("KILÓMETROS POR MES")
                                .font(.caption.bold())
                                .foregroundStyle(HimaTheme.textSecondary)
                            Chart(stats.monthlyBuckets) { bucket in
                                BarMark(
                                    x: .value("Mes", bucket.monthLabel),
                                    y: .value("km", bucket.distanceKm)
                                )
                                .foregroundStyle(HimaTheme.amber)
                                .cornerRadius(6)
                            }
                            .frame(height: 170)
                        }
                        .padding(14)
                        .himaCard(cornerRadius: 16)
                    }

                    if !stats.terrainBreakdown.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("TERRENO RECORRIDO")
                                .font(.caption.bold())
                                .foregroundStyle(HimaTheme.textSecondary)
                            ForEach(stats.terrainBreakdown) { item in
                                VStack(spacing: 4) {
                                    HStack {
                                        Label(item.tag.displayName, systemImage: item.tag.systemImage)
                                            .font(.caption.bold())
                                            .foregroundStyle(item.tag.color)
                                        Spacer()
                                        Text("\(String(format: "%.1f", item.distanceKm)) km • \(Int((item.fraction * 100).rounded()))%")
                                            .font(.caption2.bold())
                                            .foregroundStyle(HimaTheme.textPrimary)
                                    }
                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            Capsule().fill(HimaTheme.bgElevated)
                                            Capsule()
                                                .fill(item.tag.color)
                                                .frame(width: max(6, geo.size.width * item.fraction))
                                        }
                                    }
                                    .frame(height: 8)
                                }
                            }
                        }
                        .padding(14)
                        .himaCard(cornerRadius: 16)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("RÉCORDS PERSONALES (\(statsPeriod.displayName.uppercased()))")
                            .font(.caption.bold())
                            .foregroundStyle(HimaTheme.textSecondary)
                        HStack {
                            Text("Velocidad máxima registrada")
                                .font(.caption)
                                .foregroundStyle(HimaTheme.textSecondary)
                            Spacer()
                            Text("\(Int(stats.maxSpeedKmh.rounded())) km/h")
                                .font(.caption.bold())
                                .foregroundStyle(HimaTheme.routeCyan)
                        }
                        HStack {
                            Text("Rodada más larga")
                                .font(.caption)
                                .foregroundStyle(HimaTheme.textSecondary)
                            Spacer()
                            Text(String(format: "%.1f km", stats.longestRideKm))
                                .font(.caption.bold())
                                .foregroundStyle(HimaTheme.safeGreen)
                        }
                    }
                    .padding(14)
                    .himaCard(cornerRadius: 16)
                }
            }
            .padding(.horizontal)
            .padding(.bottom, 20)
        }
    }

    private func filterPill(title: String, isSelected: Bool, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.bold())
                .foregroundStyle(isSelected ? .black : HimaTheme.textPrimary)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(isSelected ? color : HimaTheme.bgElevated)
                .clipShape(Capsule())
        }
    }
}
