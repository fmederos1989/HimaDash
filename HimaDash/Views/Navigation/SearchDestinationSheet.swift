import SwiftUI
import SwiftData
import MapKit
import CoreLocation
import UniformTypeIdentifiers

struct SearchDestinationSheet: View {
    enum SearchMode {
        case destination
        case addWaypoint
    }

    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \FavoritePlace.createdAt) private var favorites: [FavoritePlace]

    var mode: SearchMode = .destination
    var startVoiceImmediately: Bool = false

    @State private var query: String = ""
    @State private var showGPXImporter = false
    @State private var showAddFavoriteSheet = false
    @State private var inlineError: String?
    @Environment(\.modelContext) private var modelContext
    @FocusState private var isFocused: Bool

    private let quickCategories: [(title: String, query: String, icon: String, color: Color)] = [
        ("ANCAP / Nafta", "Estación de servicio", "fuelpump.fill", HimaTheme.safeGreen),
        ("Taller Moto", "Taller de motos", "wrench.and.screwdriver.fill", HimaTheme.amber),
        ("Gomería", "Gomería", "circle.dotted", HimaTheme.routeCyan),
        ("Café", "Cafetería", "cup.and.saucer.fill", HimaTheme.warningOrange),
        ("Hospital", "Hospital", "cross.case.fill", HimaTheme.alertRed),
        ("Hotel", "Hotel", "bed.double.fill", HimaTheme.mountainPurple)
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                HimaTheme.bgPrimary.ignoresSafeArea()

                VStack(spacing: 14) {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(HimaTheme.amber)
                        TextField(mode == .addWaypoint ? "Buscar parada intermedia…" : "¿A dónde salimos en la Hima?", text: $query)
                            .foregroundStyle(HimaTheme.textPrimary)
                            .autocorrectionDisabled()
                            .focused($isFocused)
                            .onChange(of: query) { _, newValue in
                                inlineError = nil
                                appState.navigationEngine.updateSearchQuery(
                                    newValue,
                                    near: appState.locationEngine.currentLocation?.coordinate
                                )
                            }
                        if !query.isEmpty {
                            Button {
                                query = ""
                                appState.navigationEngine.searchResults = []
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(HimaTheme.textSecondary)
                            }
                        }
                        Button {
                            isFocused = false
                            appState.voiceSearchService.toggleListening()
                        } label: {
                            Image(systemName: appState.voiceSearchService.isListening ? "waveform.circle.fill" : "mic.circle.fill")
                                .font(.title2)
                                .foregroundStyle(appState.voiceSearchService.isListening ? HimaTheme.alertRed : HimaTheme.amber)
                        }
                    }
                    .padding(14)
                    .himaCard(cornerRadius: 16, strokeColor: appState.voiceSearchService.isListening ? HimaTheme.alertRed : HimaTheme.amber.opacity(0.6))
                    .padding(.horizontal)

                    if appState.voiceSearchService.isListening {
                        HStack(spacing: 8) {
                            Circle().fill(HimaTheme.alertRed).frame(width: 8, height: 8)
                            Text("Escuchando… decí el destino o tocá el micrófono para frenar")
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(HimaTheme.alertRed.opacity(0.28))
                        .clipShape(Capsule())
                        .padding(.horizontal)
                    }

                    if let voiceErr = appState.voiceSearchService.errorMessage {
                        Text(voiceErr)
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(HimaTheme.warningOrange.opacity(0.9))
                            .clipShape(Capsule())
                            .padding(.horizontal)
                    }

                    if let inlineError {
                        Text(inlineError)
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(HimaTheme.alertRed.opacity(0.9))
                            .clipShape(Capsule())
                            .padding(.horizontal)
                    }

                    if query.trimmingCharacters(in: .whitespaces).count < 2 {
                        ScrollView {
                            VStack(spacing: 14) {
                                // Favorites Row (1-tap glove-friendly + parked moto + quick add button)
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 8) {
                                        if mode == .destination, let parked = appState.parkedBikeLocation {
                                            Button {
                                                let origin = appState.locationEngine.currentLocation?.coordinate
                                                let cams = appState.allCamerasSnapshot()
                                                dismiss()
                                                Task {
                                                    appState.navigationEngine.waypoints = []
                                                    await appState.navigationEngine.calculateRoutes(
                                                        to: parked.coordinate,
                                                        name: "Moto estacionada",
                                                        from: origin,
                                                        cameras: cams,
                                                        radarEngine: appState.radarEngine
                                                    )
                                                }
                                            } label: {
                                                HStack(spacing: 6) {
                                                    Image(systemName: "mappin.and.ellipse").foregroundStyle(.black)
                                                    Text("Moto estacionada").font(.caption.bold()).foregroundStyle(.black)
                                                }
                                                .padding(.horizontal, 12)
                                                .frame(height: 36)
                                                .background(HimaTheme.safeGreen)
                                                .clipShape(Capsule())
                                            }
                                        }

                                        ForEach(favorites) { fav in
                                            Button {
                                                let origin = appState.locationEngine.currentLocation?.coordinate
                                                let cams = appState.allCamerasSnapshot()
                                                dismiss()
                                                if mode == .addWaypoint {
                                                    Task {
                                                        await appState.navigationEngine.addWaypoint(
                                                            RouteWaypoint(name: fav.name, coordinate: fav.coordinate),
                                                            from: origin,
                                                            cameras: cams,
                                                            radarEngine: appState.radarEngine
                                                        )
                                                    }
                                                } else {
                                                    Task {
                                                        await appState.weatherService.refreshDestination(at: fav.coordinate)
                                                    }
                                                    Task {
                                                        appState.navigationEngine.waypoints = []
                                                        await appState.navigationEngine.calculateRoutes(
                                                            to: fav.coordinate,
                                                            name: fav.name,
                                                            from: origin,
                                                            cameras: cams,
                                                            radarEngine: appState.radarEngine
                                                        )
                                                    }
                                                }
                                            } label: {
                                                HStack(spacing: 6) {
                                                    Image(systemName: fav.iconName).foregroundStyle(HimaTheme.amber)
                                                    Text(fav.name).font(.caption.bold()).foregroundStyle(.white)
                                                }
                                                .padding(.horizontal, 12)
                                                .frame(height: 36)
                                                .himaCard(cornerRadius: 18, strokeColor: HimaTheme.amber.opacity(0.45))
                                            }
                                            .contextMenu {
                                                Button(role: .destructive) {
                                                    modelContext.delete(fav)
                                                    try? modelContext.save()
                                                    appState.showToast("Favorito eliminado")
                                                } label: {
                                                    Label("Eliminar", systemImage: "trash")
                                                }
                                            }
                                        }

                                        if mode == .destination {
                                            Button {
                                                showAddFavoriteSheet = true
                                            } label: {
                                                HStack(spacing: 5) {
                                                    Image(systemName: "plus.circle.fill").foregroundStyle(.black)
                                                    Text("Favorito").font(.caption.bold()).foregroundStyle(.black)
                                                }
                                                .padding(.horizontal, 12)
                                                .frame(height: 36)
                                                .background(HimaTheme.amber)
                                                .clipShape(Capsule())
                                            }
                                        }
                                    }
                                    .padding(.horizontal)
                                }

                                if mode == .destination {
                                    // Scenic Curvy Uruguay Presets
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text("RUTAS ESCÉNICAS UY (CURVAS)")
                                            .font(.caption2.bold())
                                            .foregroundStyle(HimaTheme.mountainPurple)
                                            .padding(.horizontal)

                                        ScrollView(.horizontal, showsIndicators: false) {
                                            HStack(spacing: 8) {
                                                ForEach(ScenicUruguayPreset.all) { preset in
                                                    Button {
                                                        let origin = appState.locationEngine.currentLocation?.coordinate
                                                        let cams = appState.allCamerasSnapshot()
                                                        appState.navigationEngine.preferScenicCurvyRoutes = true
                                                        appState.navigationEngine.waypoints = []
                                                        dismiss()
                                                        Task {
                                                            await appState.weatherService.refreshDestination(at: preset.coordinate)
                                                        }
                                                        Task {
                                                            await appState.navigationEngine.calculateRoutes(
                                                                to: preset.coordinate,
                                                                name: preset.name,
                                                                from: origin,
                                                                cameras: cams,
                                                                radarEngine: appState.radarEngine
                                                            )
                                                        }
                                                    } label: {
                                                        VStack(alignment: .leading, spacing: 2) {
                                                            HStack(spacing: 4) {
                                                                Image(systemName: "mountain.2.fill")
                                                                    .font(.caption2)
                                                                    .foregroundStyle(HimaTheme.mountainPurple)
                                                                Text(preset.name)
                                                                    .font(.caption.bold())
                                                                    .foregroundStyle(.white)
                                                                    .lineLimit(1)
                                                            }
                                                            Text(preset.subtitle)
                                                                .font(.caption2)
                                                                .foregroundStyle(HimaTheme.textSecondary)
                                                                .lineLimit(1)
                                                        }
                                                        .padding(.horizontal, 12)
                                                        .padding(.vertical, 8)
                                                        .himaCard(cornerRadius: 14, strokeColor: HimaTheme.mountainPurple.opacity(0.45))
                                                    }
                                                }
                                            }
                                            .padding(.horizontal)
                                        }
                                    }

                                    // Import GPX Track Button (Wikiloc / WhatsApp Adventure Route!)
                                    Button {
                                        inlineError = nil
                                        showGPXImporter = true
                                    } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: "point.topleft.down.curvedto.point.bottomright.up")
                                                .foregroundStyle(HimaTheme.safeGreen)
                                            Text("Importar y seguir ruta .GPX (Wikiloc / WhatsApp)")
                                                .font(.caption.bold())
                                                .foregroundStyle(.white)
                                            Spacer()
                                            Image(systemName: "doc.badge.plus").foregroundStyle(HimaTheme.safeGreen)
                                        }
                                        .padding(12)
                                        .himaCard(cornerRadius: 14, strokeColor: HimaTheme.safeGreen.opacity(0.45))
                                    }
                                    .padding(.horizontal)
                                }

                                // Quick Moto POIs
                                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                                    ForEach(quickCategories, id: \.title) { cat in
                                        Button {
                                            let origin = appState.locationEngine.currentLocation?.coordinate ?? CLLocationCoordinate2D(latitude: -34.9011, longitude: -56.1645)
                                            let cams = appState.allCamerasSnapshot()
                                            dismiss()
                                            Task {
                                                if mode == .addWaypoint {
                                                    await appState.navigationEngine.searchNearestPOIForWaypoint(
                                                        query: cat.query,
                                                        from: origin,
                                                        cameras: cams,
                                                        radarEngine: appState.radarEngine
                                                    )
                                                } else {
                                                    await appState.navigationEngine.searchNearestPOI(
                                                        query: cat.query,
                                                        from: origin,
                                                        cameras: cams,
                                                        radarEngine: appState.radarEngine
                                                    )
                                                }
                                            }
                                        } label: {
                                            VStack(spacing: 8) {
                                                Image(systemName: cat.icon)
                                                    .font(.system(size: 22, weight: .bold))
                                                    .foregroundStyle(cat.color)
                                                Text(cat.title)
                                                    .font(.system(size: 13, weight: .semibold))
                                                    .foregroundStyle(HimaTheme.textPrimary)
                                            }
                                            .frame(maxWidth: .infinity, minHeight: 82)
                                            .himaCard(cornerRadius: 16)
                                        }
                                    }
                                }
                                .padding(.horizontal)

                                if mode == .destination {
                                    // Quick Demo Trip (perfect for testing from Windows/home!)
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text("RECORRIDO DE PRUEBA")
                                            .font(.caption.bold())
                                            .foregroundStyle(HimaTheme.textSecondary)

                                        Button {
                                            let origin = appState.locationEngine.currentLocation?.coordinate ?? CLLocationCoordinate2D(latitude: -34.8812, longitude: -56.0772)
                                            let dest = CLLocationCoordinate2D(latitude: -34.9065, longitude: -56.1997)
                                            let cams = appState.allCamerasSnapshot()
                                            dismiss()
                                            Task {
                                                appState.navigationEngine.waypoints = []
                                                await appState.navigationEngine.calculateRoutes(
                                                    to: dest,
                                                    name: "Plaza Independencia (Demo MVD)",
                                                    from: origin,
                                                    cameras: cams,
                                                    radarEngine: appState.radarEngine
                                                )
                                            }
                                        } label: {
                                            HStack(spacing: 12) {
                                                Image(systemName: "play.circle.fill")
                                                    .font(.title2)
                                                    .foregroundStyle(HimaTheme.routeCyan)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text("Ruta Demo con Radares (Montevideo)")
                                                        .font(.subheadline.bold())
                                                        .foregroundStyle(HimaTheme.textPrimary)
                                                    Text("Probá navegación, voz y Tripper Dash sin la moto")
                                                        .font(.caption)
                                                        .foregroundStyle(HimaTheme.textSecondary)
                                                }
                                                Spacer()
                                                Image(systemName: "chevron.right")
                                                    .foregroundStyle(HimaTheme.textSecondary)
                                            }
                                            .padding(14)
                                            .himaCard(cornerRadius: 16, strokeColor: HimaTheme.routeCyan.opacity(0.45))
                                        }
                                    }
                                    .padding(.horizontal)
                                    .padding(.top, 8)
                                }
                            }
                            .padding(.bottom, 16)
                        }
                        .scrollDismissesKeyboard(.interactively)
                    } else {
                        List(appState.navigationEngine.searchResults, id: \.self) { completion in
                            Button {
                                let origin = appState.locationEngine.currentLocation?.coordinate
                                let cams = appState.allCamerasSnapshot()
                                dismiss()
                                Task {
                                    if mode == .addWaypoint {
                                        await appState.navigationEngine.resolveCompletionForWaypoint(
                                            completion,
                                            from: origin,
                                            cameras: cams,
                                            radarEngine: appState.radarEngine
                                        )
                                    } else {
                                        await appState.navigationEngine.resolveCompletion(
                                            completion,
                                            from: origin,
                                            cameras: cams,
                                            radarEngine: appState.radarEngine
                                        )
                                    }
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: mode == .addWaypoint ? "flag.fill" : "mappin.circle.fill")
                                        .font(.title3)
                                        .foregroundStyle(mode == .addWaypoint ? HimaTheme.routeCyan : HimaTheme.amber)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(completion.title)
                                            .font(.subheadline.bold())
                                            .foregroundStyle(HimaTheme.textPrimary)
                                        if !completion.subtitle.isEmpty {
                                            Text(completion.subtitle)
                                                .font(.caption)
                                                .foregroundStyle(HimaTheme.textSecondary)
                                        }
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                            .listRowBackground(HimaTheme.bgCard)
                        }
                        .scrollContentBackground(.hidden)
                        .scrollDismissesKeyboard(.interactively)
                    }
                }
                .padding(.top, 10)
            }
            .navigationTitle(mode == .addWaypoint ? "Agregar parada intermedia" : "Buscar destino")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                        .foregroundStyle(HimaTheme.amber)
                }
            }
            .onChange(of: appState.voiceSearchService.transcript) { _, newText in
                if !newText.isEmpty {
                    query = newText
                }
            }
            .onAppear {
                if startVoiceImmediately {
                    Task {
                        await appState.voiceSearchService.startListening()
                    }
                }
            }
            .onDisappear {
                appState.voiceSearchService.stopListening(emitFinal: false)
            }
            .sheet(isPresented: $showAddFavoriteSheet) {
                AddFavoritePlaceSheet()
            }
            .fileImporter(
                isPresented: $showGPXImporter,
                allowedContentTypes: [UTType(filenameExtension: "gpx") ?? .xml, .xml],
                allowsMultipleSelection: false
            ) { result in
                guard case .success(let urls) = result, let url = urls.first else { return }
                let secured = url.startAccessingSecurityScopedResource()
                defer { if secured { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url),
                      let track = GPXService.parseGPXTrack(data: data) else {
                    inlineError = "No se encontraron puntos de ruta válidos en el archivo GPX."
                    return
                }
                inlineError = nil
                appState.navigationEngine.startFollowingGPXTrack(track)
                appState.locationEngine.setBackgroundTrackingEnabled(true)
                appState.prepareRouteOffline(coords: track.coordinates)
                dismiss()
            }
        }
    }
}

struct AddFavoritePlaceSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \FavoritePlace.createdAt) private var existingFavorites: [FavoritePlace]

    var initialName: String = ""
    var initialCoordinate: CLLocationCoordinate2D? = nil

    @State private var name: String = ""
    @State private var selectedIcon: String = "star.fill"
    @State private var coordinate: CLLocationCoordinate2D?
    @State private var coordLabel: String = "Sin ubicación seleccionada"
    @State private var addressQuery: String = ""
    @State private var searchResults: [MKMapItem] = []
    @State private var isSearching: Bool = false
    @State private var inlineError: String?

    private let iconOptions: [(title: String, symbol: String)] = [
        ("Casa", "house.fill"),
        ("Trabajo", "briefcase.fill"),
        ("Taller", "wrench.and.screwdriver.fill"),
        ("Favorito", "star.fill"),
        ("Playa", "sun.max.fill"),
        ("Café", "cup.and.saucer.fill")
    ]

    var body: some View {
        NavigationStack {
            Form {
                if let inlineError {
                    Text(inlineError)
                        .font(.caption.bold())
                        .foregroundStyle(HimaTheme.alertRed)
                        .listRowBackground(HimaTheme.bgCard)
                }

                Section("Nombre e Ícono") {
                    TextField("Ej: Casa, Trabajo, Taller…", text: $name)
                        .autocorrectionDisabled()

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(iconOptions, id: \.symbol) { opt in
                                let active = selectedIcon == opt.symbol
                                Button {
                                    selectedIcon = opt.symbol
                                    if name.trimmingCharacters(in: .whitespaces).isEmpty {
                                        name = opt.title
                                    }
                                } label: {
                                    VStack(spacing: 4) {
                                        Image(systemName: opt.symbol)
                                            .font(.system(size: 16, weight: .bold))
                                        Text(opt.title)
                                            .font(.caption2.bold())
                                    }
                                    .foregroundStyle(active ? .black : .white)
                                    .frame(width: 62, height: 50)
                                    .background(active ? HimaTheme.amber : HimaTheme.bgElevated)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                .listRowBackground(HimaTheme.bgCard)

                Section("Ubicación") {
                    HStack(spacing: 8) {
                        Image(systemName: coordinate != nil ? "mappin.circle.fill" : "mappin.slash")
                            .foregroundStyle(coordinate != nil ? HimaTheme.safeGreen : HimaTheme.textSecondary)
                        Text(coordLabel)
                            .font(.caption.bold())
                            .foregroundStyle(coordinate != nil ? .white : HimaTheme.textSecondary)
                    }

                    Button {
                        if let loc = appState.locationEngine.currentLocation?.coordinate {
                            coordinate = loc
                            inlineError = nil
                            coordLabel = "Ubicación actual (\(String(format: "%.4f, %.4f", loc.latitude, loc.longitude)))"
                        } else {
                            inlineError = "GPS no disponible aún. Buscá una dirección abajo."
                        }
                    } label: {
                        Label("Usar ubicación actual GPS", systemImage: "location.fill")
                            .foregroundStyle(HimaTheme.routeCyan)
                    }

                    HStack(spacing: 8) {
                        TextField("Buscar dirección en Uruguay…", text: $addressQuery)
                            .autocorrectionDisabled()
                            .onSubmit { searchAddress() }
                        Button {
                            searchAddress()
                        } label: {
                            if isSearching {
                                ProgressView()
                            } else {
                                Text("Buscar")
                                    .font(.caption.bold())
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(HimaTheme.amber)
                                    .clipShape(Capsule())
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(isSearching || addressQuery.trimmingCharacters(in: .whitespaces).count < 2)
                    }

                    ForEach(searchResults, id: \.self) { item in
                        Button {
                            coordinate = item.placemark.coordinate
                            inlineError = nil
                            let placeName = item.name ?? addressQuery
                            coordLabel = placeName
                            if name.trimmingCharacters(in: .whitespaces).isEmpty {
                                name = placeName
                            }
                            searchResults = []
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name ?? "Ubicación")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.white)
                                if let sub = item.placemark.title, !sub.isEmpty {
                                    Text(sub)
                                        .font(.caption2)
                                        .foregroundStyle(HimaTheme.textSecondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                }
                .listRowBackground(HimaTheme.bgCard)
            }
            .scrollContentBackground(.hidden)
            .background(HimaTheme.bgPrimary)
            .navigationTitle("Nuevo Favorito")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        saveFavorite()
                    }
                    .fontWeight(.bold)
                    .foregroundStyle(HimaTheme.amber)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || coordinate == nil)
                }
            }
            .onAppear {
                if !initialName.isEmpty && name.isEmpty {
                    name = initialName
                }
                if let initialCoordinate, coordinate == nil {
                    coordinate = initialCoordinate
                    coordLabel = "Destino seleccionado (\(String(format: "%.4f, %.4f", initialCoordinate.latitude, initialCoordinate.longitude)))"
                }
            }
        }
    }

    private func searchAddress() {
        let q = addressQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { return }
        isSearching = true
        inlineError = nil
        Task {
            let req = MKLocalSearch.Request()
            req.naturalLanguageQuery = q
            if let gps = appState.locationEngine.currentLocation?.coordinate {
                req.region = MKCoordinateRegion(center: gps, latitudinalMeters: 80_000, longitudinalMeters: 80_000)
            } else {
                req.region = MKCoordinateRegion(
                    center: CLLocationCoordinate2D(latitude: -32.8, longitude: -56.0),
                    latitudinalMeters: 450_000,
                    longitudinalMeters: 450_000
                )
            }
            do {
                let response = try await MKLocalSearch(request: req).start()
                searchResults = Array(response.mapItems.prefix(5))
                if searchResults.isEmpty {
                    inlineError = "No se encontraron resultados para '\(q)'."
                }
            } catch {
                inlineError = "Error buscando dirección: \(error.localizedDescription)"
            }
            isSearching = false
        }
    }

    private func saveFavorite() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, let coord = coordinate else { return }
        if existingFavorites.contains(where: { GeoMath.haversineDistance($0.coordinate, coord) < 60 }) {
            inlineError = "Ya tenés un favorito guardado en esa misma ubicación."
            return
        }
        let fav = FavoritePlace(
            name: trimmedName,
            iconName: selectedIcon,
            latitude: coord.latitude,
            longitude: coord.longitude
        )
        modelContext.insert(fav)
        try? modelContext.save()
        appState.showToast("Favorito '\(trimmedName)' guardado")
        dismiss()
    }
}
