import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import CoreLocation

struct RadarsHubView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \SpeedCamera.createdAt, order: .reverse) private var cameras: [SpeedCamera]

    @State private var searchText = ""
    @State private var categoryFilter: AlertCategory? = nil
    @State private var sourceFilter: CameraSource? = nil
    @State private var isFetchingOSM = false
    @State private var isFetchingOSMHazards = false
    @State private var showFileImporter = false
    @State private var showManualAddSheet = false
    @State private var editingCamera: SpeedCamera?
    @State private var statusBanner: String?
    @State private var statusIsError = false

    private var filteredCameras: [SpeedCamera] {
        cameras.filter { cam in
            if let cat = categoryFilter, cam.kind.category != cat { return false }
            if let filter = sourceFilter, cam.source != filter { return false }
            if searchText.trimmingCharacters(in: .whitespaces).isEmpty { return true }
            return cam.name.localizedCaseInsensitiveContains(searchText) ||
                   cam.notes.localizedCaseInsensitiveContains(searchText) ||
                   cam.kind.displayName.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                HimaTheme.bgPrimary.ignoresSafeArea()

                List {
                    // Summary + Actions
                    Section {
                        HStack(spacing: 8) {
                            summaryPill(count: cameras.count, label: "Total", color: HimaTheme.amber)
                            summaryPill(count: cameras.filter { $0.source == .officialUY || $0.source == .samplePack }.count, label: "Oficial UY", color: HimaTheme.safeGreen)
                            summaryPill(count: cameras.filter { $0.source == .osm }.count, label: "OSM", color: HimaTheme.routeCyan)
                            summaryPill(count: cameras.filter { $0.source == .userReport || $0.source == .importedGPX || $0.source == .importedCSV }.count, label: "Propios", color: HimaTheme.warningOrange)
                        }
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                        .listRowBackground(Color.clear)

                        VStack(spacing: 6) {
                            Button {
                                syncAllUruguay()
                            } label: {
                                HStack(spacing: 10) {
                                    if appState.isSyncingUruguayRadars {
                                        ProgressView().tint(.black)
                                    } else {
                                        Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                                    }
                                    Text(appState.isSyncingUruguayRadars ? "Descargando radares de todo Uruguay…" : "Actualizar TODO Uruguay (MTOP + IM + OSM)")
                                        .font(.subheadline.bold())
                                        .lineLimit(2)
                                        .multilineTextAlignment(.center)
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(GloveButtonStyle(background: HimaTheme.amber, foreground: .black))
                            .disabled(appState.isSyncingUruguayRadars || isFetchingOSM || isFetchingOSMHazards)

                            if let lastSync = appState.lastUruguayRadarSyncDate {
                                HStack(spacing: 4) {
                                    Text("Última actualización Uruguay:")
                                    Text(lastSync, style: .date)
                                    Text(lastSync, style: .time)
                                }
                                .font(.caption2)
                                .foregroundStyle(HimaTheme.textSecondary)
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 4, trailing: 0))
                        .listRowBackground(Color.clear)

                        HStack(spacing: 8) {
                            Button {
                                fetchOSMCameras()
                            } label: {
                                VStack(spacing: 4) {
                                    if isFetchingOSM {
                                        ProgressView().tint(HimaTheme.routeCyan)
                                    } else {
                                        Image(systemName: "arrow.down.circle.fill")
                                    }
                                    Text("OSM zona")
                                        .font(.caption.bold())
                                }
                                .foregroundStyle(HimaTheme.routeCyan)
                                .frame(maxWidth: .infinity, minHeight: 50)
                                .himaCard(cornerRadius: 14, strokeColor: HimaTheme.routeCyan.opacity(0.5))
                            }
                            .buttonStyle(.plain)
                            .disabled(isFetchingOSM || isFetchingOSMHazards || appState.isSyncingUruguayRadars)

                            Button {
                                fetchOSMHazards()
                            } label: {
                                VStack(spacing: 4) {
                                    if isFetchingOSMHazards {
                                        ProgressView().tint(HimaTheme.amber)
                                    } else {
                                        Image(systemName: "exclamationmark.triangle.fill")
                                    }
                                    Text("Peligros OSM")
                                        .font(.caption2.bold())
                                        .lineLimit(1)
                                }
                                .foregroundStyle(HimaTheme.amber)
                                .frame(maxWidth: .infinity, minHeight: 50)
                                .himaCard(cornerRadius: 14, strokeColor: HimaTheme.amber.opacity(0.55))
                            }
                            .buttonStyle(.plain)
                            .disabled(isFetchingOSM || isFetchingOSMHazards || appState.isSyncingUruguayRadars)

                            Button {
                                showFileImporter = true
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: "doc.badge.plus")
                                    Text("GPX / CSV")
                                        .font(.caption.bold())
                                }
                                .foregroundStyle(HimaTheme.textPrimary)
                                .frame(maxWidth: .infinity, minHeight: 50)
                                .himaCard(cornerRadius: 14, strokeColor: HimaTheme.amber.opacity(0.5))
                            }
                            .buttonStyle(.plain)

                            Button {
                                _ = appState.loadUruguaySamplePack()
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: "flag.fill")
                                    Text("Pack UY")
                                        .font(.caption.bold())
                                }
                                .foregroundStyle(HimaTheme.safeGreen)
                                .frame(maxWidth: .infinity, minHeight: 50)
                                .himaCard(cornerRadius: 14, strokeColor: HimaTheme.borderSubtle)
                            }
                            .buttonStyle(.plain)
                        }
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                        .listRowBackground(Color.clear)

                        if let banner = statusBanner {
                            Text(banner)
                                .font(.caption.bold())
                                .foregroundStyle(statusIsError ? HimaTheme.alertRed : HimaTheme.safeGreen)
                                .listRowBackground(HimaTheme.bgCard)
                        }
                    }

                    // Alert Preferences
                    Section("Alertas y Voz (Español)") {
                        Toggle("Alertas de voz (TTS)", isOn: Binding(
                            get: { appState.voiceService.isVoiceEnabled },
                            set: { appState.voiceService.isVoiceEnabled = $0 }
                        ))
                        .tint(HimaTheme.amber)

                        Picker("Estilo de voz", selection: Binding(
                            get: { appState.voiceService.voiceStyle },
                            set: { appState.voiceService.voiceStyle = $0 }
                        )) {
                            ForEach(VoiceStyle.allCases) { style in
                                Text(style.displayName).tag(style)
                            }
                        }

                        Picker("Voz en español", selection: Binding(
                            get: { appState.voiceService.selectedVoiceIdentifier },
                            set: { appState.voiceService.selectedVoiceIdentifier = $0 }
                        )) {
                            Text("Automática (Mejor HD)").tag("")
                            ForEach(appState.voiceService.availableFemaleSpanishVoices(), id: \.identifier) { voice in
                                Text(appState.voiceService.voiceDisplayName(voice)).tag(voice.identifier)
                            }
                        }

                        Text("Voz activa: \(appState.voiceService.activeVoiceLabel)")
                            .font(.caption2.bold())
                            .foregroundStyle(appState.voiceService.isUsingCompactVoice ? HimaTheme.amber : HimaTheme.safeGreen)

                        if appState.voiceService.isUsingCompactVoice {
                            Text("Para que suene súper fluida y natural, descargá Paulina (Mejorada) o Sofía / Mónica (Premium) en Ajustes → Accesibilidad → Contenido leído → Voces → Español.")
                                .font(.caption2)
                                .foregroundStyle(HimaTheme.textSecondary)
                        }

                        Picker("Volumen / Boost de voz", selection: Binding(
                            get: { appState.voiceService.volumeBoost },
                            set: { appState.voiceService.volumeBoost = $0 }
                        )) {
                            ForEach(VoiceVolumeBoost.allCases) { boost in
                                Text(boost.displayName).tag(boost)
                            }
                        }

                        let mediaVolPct = Int((appState.voiceService.systemMediaVolume * 100).rounded())
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text("Volumen multimedia iPhone")
                                    .font(.caption)
                                    .foregroundStyle(HimaTheme.textSecondary)
                                Spacer()
                                Text("\(mediaVolPct)%")
                                    .font(.caption.bold())
                                    .foregroundStyle(mediaVolPct < 60 ? HimaTheme.amber : HimaTheme.safeGreen)
                            }
                            if mediaVolPct < 60 {
                                Text("Subí el volumen lateral del iPhone para escuchar bien en la moto")
                                    .font(.caption2)
                                    .foregroundStyle(HimaTheme.amber)
                            }
                        }

                        Toggle("Sonido de radar (chime)", isOn: Binding(
                            get: { appState.voiceService.isChimeEnabled },
                            set: { appState.voiceService.isChimeEnabled = $0 }
                        ))
                        .tint(HimaTheme.amber)

                        Toggle("Vibración háptica", isOn: Binding(
                            get: { appState.voiceService.isHapticsEnabled },
                            set: { appState.voiceService.isHapticsEnabled = $0 }
                        ))
                        .tint(HimaTheme.amber)

                        Picker("Tolerancia exceso", selection: Binding(
                            get: { appState.radarEngine.config.overspeedToleranceKmh },
                            set: { appState.radarEngine.config.overspeedToleranceKmh = $0 }
                        )) {
                            Text("+0 km/h").tag(0.0)
                            Text("+5 km/h").tag(5.0)
                            Text("+10 km/h").tag(10.0)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Anticipación base: \(Int(appState.radarEngine.config.baseWarningMeters)) m")
                                .font(.subheadline)
                            Slider(value: Binding(
                                get: { appState.radarEngine.config.baseWarningMeters },
                                set: { appState.radarEngine.config.baseWarningMeters = $0 }
                            ), in: 300...1200, step: 50)
                            .tint(HimaTheme.amber)
                        }

                        Toggle("Silenciar radares debajo de la máxima", isOn: Binding(
                            get: { appState.radarEngine.config.silenceRadarVoiceBelowLimit },
                            set: { appState.radarEngine.config.silenceRadarVoiceBelowLimit = $0 }
                        ))
                        .tint(HimaTheme.safeGreen)

                        Toggle("Avisar peligros en la vía", isOn: Binding(
                            get: { appState.radarEngine.config.enableRoadHazardAlerts },
                            set: { appState.radarEngine.config.enableRoadHazardAlerts = $0 }
                        ))
                        .tint(HimaTheme.amber)

                        Toggle("Avisar puntos de atención", isOn: Binding(
                            get: { appState.radarEngine.config.enableAttentionPointAlerts },
                            set: { appState.radarEngine.config.enableAttentionPointAlerts = $0 }
                        ))
                        .tint(HimaTheme.routeCyan)

                        Text("Radares: máx. 2 avisos (lejos y cerca) solo si superás la máxima. Peligros y puntos de atención: 1 aviso breve.")
                            .font(.caption2)
                            .foregroundStyle(HimaTheme.textSecondary)

                        Toggle("Respaldo urbano Uruguay (45 km/h)", isOn: Binding(
                            get: { appState.roadSpeedService.useUruguayUrbanFallback },
                            set: { appState.roadSpeedService.useUruguayUrbanFallback = $0 }
                        ))
                        .tint(HimaTheme.amber)

                        HStack {
                            Text("Calles OSM con máxima en caché")
                                .font(.caption)
                                .foregroundStyle(HimaTheme.textSecondary)
                            Spacer()
                            Text("\(appState.roadSpeedService.cachedSegmentsCount)")
                                .font(.caption.bold())
                                .foregroundStyle(HimaTheme.routeCyan)
                        }

                        Button {
                            appState.voiceService.testAlert()
                        } label: {
                            Label("Probar alerta de voz", systemImage: "speaker.wave.2.fill")
                                .foregroundStyle(HimaTheme.amber)
                        }
                    }
                    .listRowBackground(HimaTheme.bgCard)

                    // Cameras List
                    Section("Base de Alertas (\(filteredCameras.count))") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                categoryPill(title: "Todos", category: nil)
                                ForEach(AlertCategory.allCases) { cat in
                                    categoryPill(title: cat.displayName, category: cat)
                                }
                            }
                        }
                        .listRowBackground(HimaTheme.bgPrimary)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                sourcePill(title: "Todos", source: nil)
                                ForEach(CameraSource.allCases) { src in
                                    sourcePill(title: src.displayName, source: src)
                                }
                            }
                        }
                        .listRowBackground(HimaTheme.bgPrimary)

                        ForEach(filteredCameras) { cam in
                            HStack(spacing: 12) {
                                Button {
                                    editingCamera = cam
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: cam.kind.systemImage)
                                            .font(.system(size: 18, weight: .bold))
                                            .foregroundStyle(cam.isEnabled ? cam.kind.color : HimaTheme.textSecondary)
                                            .frame(width: 38, height: 38)
                                            .background(cam.kind.color.opacity(0.15))
                                            .clipShape(Circle())

                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 5) {
                                                Text(cam.name)
                                                    .font(.subheadline.bold())
                                                    .foregroundStyle(cam.isEnabled ? HimaTheme.textPrimary : HimaTheme.textSecondary)
                                                    .lineLimit(1)
                                                Image(systemName: "pencil")
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundStyle(HimaTheme.textSecondary.opacity(0.7))
                                            }
                                            HStack(spacing: 6) {
                                                if let limit = cam.speedLimitKmh {
                                                    Text("Máx \(limit)")
                                                        .font(.caption2.bold())
                                                        .foregroundStyle(.white)
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 2)
                                                        .background(HimaTheme.alertRed)
                                                        .clipShape(Capsule())
                                                } else {
                                                    Text(cam.kind.shortLabel)
                                                        .font(.caption2.bold())
                                                        .foregroundStyle(.white)
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 2)
                                                        .background(cam.kind.color.opacity(0.85))
                                                        .clipShape(Capsule())
                                                }
                                                Text(cam.source.displayName)
                                                    .font(.caption2)
                                                    .foregroundStyle(HimaTheme.textSecondary)
                                                if let loc = appState.locationEngine.currentLocation {
                                                    let d = GeoMath.haversineDistance(loc.coordinate, cam.coordinate)
                                                    Text("• \(GeoMath.formatDistanceCompact(d))")
                                                        .font(.caption2)
                                                        .foregroundStyle(HimaTheme.routeCyan)
                                                }
                                            }
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Toggle("", isOn: Binding(
                                    get: { cam.isEnabled },
                                    set: { val in
                                        cam.isEnabled = val
                                        try? modelContext.save()
                                        appState.refreshCameraCache()
                                    }
                                ))
                                .labelsHidden()
                                .tint(HimaTheme.safeGreen)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    modelContext.delete(cam)
                                    try? modelContext.save()
                                    appState.refreshCameraCache()
                                } label: {
                                    Label("Eliminar", systemImage: "trash")
                                }
                                Button {
                                    editingCamera = cam
                                } label: {
                                    Label("Editar", systemImage: "pencil")
                                }
                                .tint(HimaTheme.amber)
                            }
                            .listRowBackground(HimaTheme.bgCard)
                        }
                        .onDelete { offsets in
                            let toDelete = offsets.map { filteredCameras[$0] }
                            for cam in toDelete {
                                modelContext.delete(cam)
                            }
                            try? modelContext.save()
                            appState.refreshCameraCache()
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .searchable(text: $searchText, prompt: "Buscar radar o ruta…")
            }
            .navigationTitle("Radares y Alertas")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showManualAddSheet = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .foregroundStyle(HimaTheme.amber)
                    }
                }
            }
            .sheet(isPresented: $showManualAddSheet) {
                ManualCameraAddSheet()
            }
            .sheet(item: $editingCamera) { cam in
                EditCameraSheet(camera: cam)
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [
                    UTType(filenameExtension: "gpx") ?? .xml,
                    .commaSeparatedText,
                    .plainText,
                    .xml
                ],
                allowsMultipleSelection: false
            ) { result in
                handleFileImport(result)
            }
        }
    }

    private func syncAllUruguay() {
        statusBanner = nil
        statusIsError = false
        Task {
            let report = await appState.syncAllUruguayRadars()
            let totalFetched = report.mtopCount + report.imCount + report.osmCount
            if totalFetched == 0 {
                statusIsError = true
                statusBanner = report.errors.isEmpty
                    ? "No se pudieron descargar radares. Verificá tu conexión."
                    : "Error descargando radares: \(report.errors.joined(separator: " • "))"
                return
            }
            statusIsError = !report.errors.isEmpty && report.added == 0 && report.updated == 0
            var msg = "Uruguay sincronizado: +\(report.added) nuevos, \(report.updated) enriquecidos • MTOP \(report.mtopCount) · IM \(report.imCount) · OSM \(report.osmCount)"
            if !report.errors.isEmpty {
                msg += " (aviso: \(report.errors.joined(separator: " · ")))"
            }
            statusBanner = msg
        }
    }

    private func fetchOSMCameras() {
        let center = appState.locationEngine.currentLocation?.coordinate ?? CLLocationCoordinate2D(latitude: -34.9011, longitude: -56.1645)
        isFetchingOSM = true
        statusBanner = nil
        statusIsError = false
        Task {
            do {
                let dtos = try await appState.overpassService.fetchSpeedCameras(around: center, halfSpanDegrees: 0.55)
                let res = appState.importCameras(dtos)
                statusIsError = false
                statusBanner = "OpenStreetMap: +\(res.added) radares nuevos (\(res.skipped) ya existían)."
                appState.showToast("OSM: +\(res.added) radares")
            } catch {
                statusIsError = true
                statusBanner = error.localizedDescription
                appState.showToast("Error consultando OSM")
            }
            isFetchingOSM = false
        }
    }

    private func fetchOSMHazards() {
        let center = appState.locationEngine.currentLocation?.coordinate ?? CLLocationCoordinate2D(latitude: -34.9011, longitude: -56.1645)
        isFetchingOSMHazards = true
        statusBanner = nil
        statusIsError = false
        Task {
            do {
                let dtos = try await appState.overpassService.fetchRoadHazardsAndAttentionPoints(around: center, halfSpanDegrees: 0.25)
                let tollAdded = appState.syncUruguayTollAttentionPoints()
                let res = appState.importCameras(dtos)
                let totalAdded = res.added + tollAdded
                statusIsError = false
                statusBanner = "Peligros y atención OSM: +\(totalAdded) nuevos (\(res.skipped) ya existían)."
                appState.showToast("OSM peligros: +\(totalAdded)")
            } catch {
                statusIsError = true
                statusBanner = error.localizedDescription
                appState.showToast("Error consultando peligros OSM")
            }
            isFetchingOSMHazards = false
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        let secured = url.startAccessingSecurityScopedResource()
        defer { if secured { url.stopAccessingSecurityScopedResource() } }

        do {
            let data = try Data(contentsOf: url)
            let ext = url.pathExtension.lowercased()
            let parsed: [ImportedCameraDTO]
            if ext == "gpx" || ext == "xml" {
                parsed = GPXService.parseGPXWaypoints(data: data, source: .importedGPX)
            } else {
                let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
                parsed = GPXService.parseCSVRadars(text: text, source: .importedCSV)
            }
            let res = appState.importCameras(parsed)
            statusIsError = false
            statusBanner = "Archivo importado: +\(res.added) radares nuevos (\(res.skipped) duplicados)."
            appState.showToast("+\(res.added) radares importados")
        } catch {
            statusIsError = true
            statusBanner = "No se pudo leer el archivo: \(error.localizedDescription)"
        }
    }

    private func summaryPill(count: Int, label: String, color: Color) -> some View {
        VStack(spacing: 2) {
            Text("\(count)")
                .font(.system(size: 18, weight: .black, design: .rounded))
                .foregroundStyle(color)
            Text(label)
                .font(.caption2)
                .foregroundStyle(HimaTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .himaCard(cornerRadius: 12)
    }

    private func categoryPill(title: String, category: AlertCategory?) -> some View {
        let active = (categoryFilter == category)
        let activeColor = category?.color ?? HimaTheme.routeCyan
        return Button {
            categoryFilter = category
        } label: {
            Text(title)
                .font(.caption.bold())
                .foregroundStyle(active ? .black : HimaTheme.textPrimary)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(active ? activeColor : HimaTheme.bgElevated)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func sourcePill(title: String, source: CameraSource?) -> some View {
        let active = (sourceFilter == source)
        return Button {
            sourceFilter = source
        } label: {
            Text(title)
                .font(.caption.bold())
                .foregroundStyle(active ? .black : HimaTheme.textPrimary)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(active ? HimaTheme.amber : HimaTheme.bgElevated)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct ManualCameraAddSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var kind: CameraKind = .fixedRadar
    @State private var speedLimitText = "80"
    @State private var latText = ""
    @State private var lonText = ""
    @State private var notes = ""
    @State private var validationError: String?

    var body: some View {
        NavigationStack {
            Form {
                if let validationError {
                    Text(validationError)
                        .font(.caption.bold())
                        .foregroundStyle(HimaTheme.alertRed)
                }
                TextField("Nombre (ej: Curva Ruta 8 km 102)", text: $name)
                Picker("Tipo", selection: $kind) {
                    ForEach(CameraKind.allCases) { k in
                        Text(k.displayName).tag(k)
                    }
                }
                .onChange(of: kind) { _, newKind in
                    if newKind.category != .radar {
                        speedLimitText = ""
                    } else if speedLimitText.isEmpty {
                        speedLimitText = "60"
                    }
                }
                TextField("Velocidad máxima (km/h, opcional)", text: $speedLimitText)
                    .keyboardType(.numberPad)
                TextField("Latitud", text: $latText)
                    .keyboardType(.numbersAndPunctuation)
                TextField("Longitud", text: $lonText)
                    .keyboardType(.numbersAndPunctuation)
                TextField("Notas", text: $notes)
            }
            .scrollContentBackground(.hidden)
            .background(HimaTheme.bgPrimary)
            .navigationTitle("Nuevo Radar Manual")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                        .foregroundStyle(HimaTheme.textSecondary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        let latRaw = latText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
                        let lonRaw = lonText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
                        guard let lat = Double(latRaw),
                              let lon = Double(lonRaw),
                              lat.isFinite,
                              lon.isFinite,
                              GPXService.isValidCoordinate(lat: lat, lon: lon) else {
                            validationError = "Ingresá coordenadas numéricas válidas."
                            return
                        }
                        let trimmedSpeed = speedLimitText.trimmingCharacters(in: .whitespaces)
                        var limit: Int? = nil
                        if !trimmedSpeed.isEmpty {
                            guard let parsed = Int(trimmedSpeed), (20...160).contains(parsed) else {
                                validationError = "Velocidad inválida (20–160 km/h)."
                                return
                            }
                            limit = parsed
                        }
                        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let dto = ImportedCameraDTO(
                            externalID: nil,
                            name: cleanName.isEmpty ? kind.displayName : cleanName,
                            kind: kind,
                            source: .userReport,
                            latitude: lat,
                            longitude: lon,
                            speedLimitKmh: limit,
                            directionDegrees: nil,
                            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                        let res = appState.importCameras([dto])
                        if res.added > 0 {
                            validationError = nil
                            appState.showToast("Radar agregado")
                            dismiss()
                        } else {
                            validationError = "Ya existe un radar similar cerca de esa ubicación."
                        }
                    }
                    .foregroundStyle(HimaTheme.amber)
                    .fontWeight(.bold)
                }
            }
            .onAppear {
                if let loc = appState.locationEngine.currentLocation?.coordinate {
                    latText = String(format: "%.6f", loc.latitude)
                    lonText = String(format: "%.6f", loc.longitude)
                }
            }
        }
    }
}

private struct EditCameraSheet: View {
    @Bindable var camera: SpeedCamera
    @EnvironmentObject private var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var selectedCategory: AlertCategory = .radar
    @State private var kind: CameraKind = .fixedRadar
    @State private var speedLimitText = ""
    @State private var directionText = ""
    @State private var latText = ""
    @State private var lonText = ""
    @State private var notes = ""
    @State private var isEnabled = true
    @State private var validationError: String?
    @State private var showDeleteConfirm = false

    var body: some View {
        NavigationStack {
            Form {
                if let validationError {
                    Text(validationError)
                        .font(.caption.bold())
                        .foregroundStyle(HimaTheme.alertRed)
                }

                Section("Alerta") {
                    TextField("Nombre", text: $name)
                    Picker("Categoría", selection: $selectedCategory) {
                        ForEach(AlertCategory.allCases) { cat in
                            Text(cat.displayName).tag(cat)
                        }
                    }
                    .onChange(of: selectedCategory) { _, newCat in
                        let validKinds = CameraKind.kinds(in: newCat)
                        if !validKinds.contains(kind), let first = validKinds.first {
                            kind = first
                        }
                        if newCat != .radar {
                            speedLimitText = ""
                        }
                    }
                    Picker("Tipo", selection: $kind) {
                        ForEach(CameraKind.kinds(in: selectedCategory)) { k in
                            Text(k.displayName).tag(k)
                        }
                    }
                    Toggle("Alerta activa", isOn: $isEnabled)
                        .tint(HimaTheme.safeGreen)
                }
                .listRowBackground(HimaTheme.bgCard)

                Section("Velocidad y Rumbo") {
                    TextField("Velocidad máxima (km/h, opcional)", text: $speedLimitText)
                        .keyboardType(.numberPad)
                    TextField("Rumbo en grados (0–359, opcional)", text: $directionText)
                        .keyboardType(.numbersAndPunctuation)
                }
                .listRowBackground(HimaTheme.bgCard)

                Section("Ubicación") {
                    TextField("Latitud", text: $latText)
                        .keyboardType(.numbersAndPunctuation)
                    TextField("Longitud", text: $lonText)
                        .keyboardType(.numbersAndPunctuation)
                    Button {
                        if let loc = appState.locationEngine.currentLocation?.coordinate {
                            latText = String(format: "%.6f", loc.latitude)
                            lonText = String(format: "%.6f", loc.longitude)
                            appState.showToast("Coordenadas actualizadas al GPS actual")
                        } else {
                            validationError = "Esperando señal GPS actual."
                        }
                    } label: {
                        Label("Usar mi ubicación GPS actual", systemImage: "location.fill")
                            .foregroundStyle(HimaTheme.routeCyan)
                    }
                }
                .listRowBackground(HimaTheme.bgCard)

                Section("Notas") {
                    TextField("Detalles (opcional)", text: $notes, axis: .vertical)
                        .lineLimit(2...4)
                }
                .listRowBackground(HimaTheme.bgCard)

                Section {
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label("Eliminar esta alerta", systemImage: "trash.fill")
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
                .listRowBackground(HimaTheme.bgCard)
            }
            .scrollContentBackground(.hidden)
            .background(HimaTheme.bgPrimary)
            .navigationTitle("Editar Alerta")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                        .foregroundStyle(HimaTheme.textSecondary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        saveChanges()
                    }
                    .fontWeight(.bold)
                    .foregroundStyle(HimaTheme.amber)
                }
            }
            .confirmationDialog("¿Eliminar esta alerta?", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("Eliminar", role: .destructive) {
                    modelContext.delete(camera)
                    try? modelContext.save()
                    appState.refreshCameraCache()
                    appState.showToast("Alerta eliminada")
                    dismiss()
                }
                Button("Cancelar", role: .cancel) {}
            }
            .onAppear {
                name = camera.name
                kind = camera.kind
                selectedCategory = camera.kind.category
                speedLimitText = camera.speedLimitKmh.map(String.init) ?? ""
                directionText = camera.directionDegrees.map { String(Int($0.rounded())) } ?? ""
                latText = String(format: "%.6f", camera.latitude)
                lonText = String(format: "%.6f", camera.longitude)
                notes = camera.notes
                isEnabled = camera.isEnabled
            }
        }
    }

    private func saveChanges() {
        let latRaw = latText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let lonRaw = lonText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let lat = Double(latRaw),
              let lon = Double(lonRaw),
              lat.isFinite,
              lon.isFinite,
              GPXService.isValidCoordinate(lat: lat, lon: lon) else {
            validationError = "Ingresá coordenadas numéricas válidas."
            return
        }

        let trimmedSpeed = speedLimitText.trimmingCharacters(in: .whitespaces)
        var limit: Int? = nil
        if !trimmedSpeed.isEmpty {
            guard let parsed = Int(trimmedSpeed), (20...160).contains(parsed) else {
                validationError = "Velocidad inválida (20–160 km/h)."
                return
            }
            limit = parsed
        }

        let trimmedDir = directionText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        var dir: Double? = nil
        if !trimmedDir.isEmpty {
            guard let parsedDir = Double(trimmedDir), parsedDir.isFinite, (0...360).contains(parsedDir) else {
                validationError = "Rumbo inválido (0–360°)."
                return
            }
            dir = parsedDir.truncatingRemainder(dividingBy: 360.0)
        }

        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        camera.name = cleanName.isEmpty ? kind.displayName : cleanName
        camera.kind = kind
        camera.speedLimitKmh = limit
        camera.directionDegrees = dir
        camera.latitude = lat
        camera.longitude = lon
        camera.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        camera.isEnabled = isEnabled
        try? modelContext.save()
        appState.refreshCameraCache()
        appState.showToast("Alerta actualizada")
        dismiss()
    }
}
