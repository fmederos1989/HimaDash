import SwiftUI
import SwiftData
import MapKit
import CoreLocation
import UniformTypeIdentifiers

struct SearchDestinationSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \FavoritePlace.createdAt) private var favorites: [FavoritePlace]

    @State private var query: String = ""
    @State private var showGPXImporter = false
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
                        TextField("¿A dónde salimos en la Hima?", text: $query)
                            .foregroundStyle(HimaTheme.textPrimary)
                            .autocorrectionDisabled()
                            .focused($isFocused)
                            .onChange(of: query) { _, newValue in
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
                    }
                    .padding(14)
                    .himaCard(cornerRadius: 16, strokeColor: HimaTheme.amber.opacity(0.6))
                    .padding(.horizontal)

                    if query.trimmingCharacters(in: .whitespaces).count < 2 {
                        // Favorites Row (1-tap glove-friendly)
                        if !favorites.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(favorites) { fav in
                                        Button {
                                            let origin = appState.locationEngine.currentLocation?.coordinate
                                            let cams = appState.allCamerasSnapshot()
                                            dismiss()
                                            Task {
                                                await appState.navigationEngine.calculateRoutes(
                                                    to: fav.coordinate,
                                                    name: fav.name,
                                                    from: origin,
                                                    cameras: cams,
                                                    radarEngine: appState.radarEngine
                                                )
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
                                    }
                                }
                                .padding(.horizontal)
                            }
                        }

                        // Import GPX Track Button (Wikiloc / WhatsApp Adventure Route!)
                        Button {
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

                        // Quick Moto POIs
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                            ForEach(quickCategories, id: \.title) { cat in
                                Button {
                                    let origin = appState.locationEngine.currentLocation?.coordinate ?? CLLocationCoordinate2D(latitude: -34.9011, longitude: -56.1645)
                                    let cams = appState.allCamerasSnapshot()
                                    dismiss()
                                    Task {
                                        await appState.navigationEngine.searchNearestPOI(
                                            query: cat.query,
                                            from: origin,
                                            cameras: cams,
                                            radarEngine: appState.radarEngine
                                        )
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
                        Spacer()
                    } else {
                        List(appState.navigationEngine.searchResults, id: \.self) { completion in
                            Button {
                                let origin = appState.locationEngine.currentLocation?.coordinate
                                let cams = appState.allCamerasSnapshot()
                                dismiss()
                                Task {
                                    await appState.navigationEngine.resolveCompletion(
                                        completion,
                                        from: origin,
                                        cameras: cams,
                                        radarEngine: appState.radarEngine
                                    )
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "mappin.circle.fill")
                                        .font(.title3)
                                        .foregroundStyle(HimaTheme.amber)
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
                    }
                }
                .padding(.top, 10)
            }
            .navigationTitle("Buscar destino")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                        .foregroundStyle(HimaTheme.amber)
                }
            }
            .onAppear {
                isFocused = true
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
                    appState.showToast("No se encontraron puntos de ruta en el GPX")
                    return
                }
                appState.navigationEngine.startFollowingGPXTrack(track)
                appState.prepareRouteOffline(coords: track.coordinates)
                dismiss()
            }
        }
    }
}
