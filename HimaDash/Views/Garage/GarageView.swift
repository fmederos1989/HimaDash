import SwiftUI
import SwiftData
import CoreLocation

struct GarageView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \MaintenanceItem.title) private var items: [MaintenanceItem]
    @Query(sort: \FuelLogEntry.date, order: .reverse) private var fuelLogs: [FuelLogEntry]
    @Query(sort: \FavoritePlace.createdAt) private var favorites: [FavoritePlace]

    @State private var showFuelSheet = false
    @State private var showAddFavoriteSheet = false
    @State private var showOdoSheet = false
    @State private var odoDraft = ""

    private var fuelSummary: GarageStats.FuelSummary {
        GarageStats.computeFuelSummary(entries: fuelLogs)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                HimaTheme.bgPrimary.ignoresSafeArea()

                List {
                    // Odometer & Fuel Economy Summary
                    Section {
                        VStack(spacing: 12) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("ROYAL ENFIELD HIMALAYAN 450")
                                        .font(.caption2.bold())
                                        .foregroundStyle(HimaTheme.amber)
                                    Text("\(Int(appState.motorcycleOdometerKm.rounded())) km")
                                        .font(.system(size: 32, weight: .black, design: .rounded))
                                        .foregroundStyle(.white)
                                }
                                Spacer()
                                Button {
                                    odoDraft = "\(Int(appState.motorcycleOdometerKm.rounded()))"
                                    showOdoSheet = true
                                } label: {
                                    Label("Editar", systemImage: "pencil")
                                        .font(.caption.bold())
                                        .foregroundStyle(.black)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(HimaTheme.amber)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }

                            HStack(spacing: 8) {
                                statMini(value: String(format: "%.1f km/L", fuelSummary.averageKmPerLiter), label: "Consumo")
                                statMini(value: "\(Int(fuelSummary.estimatedRangeKm.rounded())) km", label: "Autonomía 17L")
                                statMini(value: fuelSummary.costPerKm > 0 ? String(format: "$%.1f/km", fuelSummary.costPerKm) : "--", label: "Costo")
                            }
                        }
                        .padding(.vertical, 6)
                        .listRowBackground(HimaTheme.bgCard)
                    }

                    // Favorite Destinations
                    Section("Destinos Favoritos") {
                        Button {
                            showAddFavoriteSheet = true
                        } label: {
                            Label("Agregar destino favorito", systemImage: "star.fill")
                                .fontWeight(.bold)
                                .foregroundStyle(HimaTheme.amber)
                        }
                        .listRowBackground(HimaTheme.bgCard)

                        ForEach(favorites) { fav in
                            HStack(spacing: 10) {
                                Image(systemName: fav.iconName)
                                    .foregroundStyle(HimaTheme.amber)
                                    .frame(width: 24)
                                Text(fav.name)
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Spacer()
                                Button("Ir") {
                                    let origin = appState.locationEngine.currentLocation?.coordinate
                                    let cams = appState.allCamerasSnapshot()
                                    appState.showToast("Trazando ruta a \(fav.name)…")
                                    Task {
                                        await appState.navigationEngine.calculateRoutes(
                                            to: fav.coordinate,
                                            name: fav.name,
                                            from: origin,
                                            cameras: cams,
                                            radarEngine: appState.radarEngine
                                        )
                                    }
                                }
                                .font(.caption.bold())
                                .foregroundStyle(.black)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(HimaTheme.amber)
                                .clipShape(Capsule())
                                .buttonStyle(.plain)
                            }
                            .listRowBackground(HimaTheme.bgCard)
                        }
                        .onDelete { offsets in
                            for idx in offsets {
                                modelContext.delete(favorites[idx])
                            }
                            try? modelContext.save()
                            appState.showToast("Favorito eliminado")
                        }
                    }

                    // Maintenance Checklist
                    Section("Mantenimiento") {
                        ForEach(items) { item in
                            maintenanceRow(item)
                                .listRowBackground(HimaTheme.bgCard)
                        }
                    }

                    // Fuel Log (ANCAP / Nafta)
                    Section {
                        Button {
                            showFuelSheet = true
                        } label: {
                            Label("Registrar carga de nafta", systemImage: "fuelpump.fill")
                                .fontWeight(.bold)
                                .foregroundStyle(HimaTheme.safeGreen)
                        }
                        .listRowBackground(HimaTheme.bgCard)

                        ForEach(fuelLogs.prefix(5)) { log in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(log.stationName) • \(String(format: "%.1f L", log.liters))")
                                        .font(.subheadline.bold())
                                        .foregroundStyle(.white)
                                    Text("\(Int(log.odometerKm)) km • \(log.date, style: .date)")
                                        .font(.caption)
                                        .foregroundStyle(HimaTheme.textSecondary)
                                }
                                Spacer()
                                if log.priceTotal > 0 {
                                    Text(String(format: "$%.0f", log.priceTotal))
                                        .font(.subheadline.bold())
                                        .foregroundStyle(HimaTheme.amber)
                                }
                            }
                            .listRowBackground(HimaTheme.bgCard)
                        }
                    } header: {
                        Text("Combustible (Tanque 17 L)")
                    }

                    // Safety & SOS
                    Section("Seguridad en Ruta (SOS)") {
                        Toggle("Detección de caída (CoreMotion)", isOn: Binding(
                            get: { appState.safetyService.isCrashDetectionEnabled },
                            set: { appState.safetyService.isCrashDetectionEnabled = $0 }
                        ))
                        .tint(HimaTheme.alertRed)

                        TextField("Contacto emergencia (nombre)", text: Binding(
                            get: { appState.safetyService.emergencyContactName },
                            set: { appState.safetyService.emergencyContactName = $0 }
                        ))
                        TextField("Teléfono WhatsApp (ej: 59899123456)", text: Binding(
                            get: { appState.safetyService.emergencyContactPhone },
                            set: { appState.safetyService.emergencyContactPhone = $0 }
                        ))
                        .keyboardType(.phonePad)

                        Button {
                            if let url = appState.safetyService.whatsAppShareURL(coord: appState.locationEngine.currentLocation?.coordinate) {
                                UIApplication.shared.open(url)
                            }
                        } label: {
                            Label("Compartir ubicación por WhatsApp", systemImage: "paperplane.fill")
                                .foregroundStyle(HimaTheme.routeCyan)
                        }

                        Button {
                            appState.safetyService.triggerCrashAlert()
                        } label: {
                            Label("Probar alerta SOS (30 s)", systemImage: "sos")
                                .foregroundStyle(HimaTheme.alertRed)
                        }
                    }
                    .listRowBackground(HimaTheme.bgCard)
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Mi Himalayan 450")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showFuelSheet) {
                AddFuelSheet(defaultOdo: appState.motorcycleOdometerKm)
            }
            .sheet(isPresented: $showAddFavoriteSheet) {
                AddFavoritePlaceSheet()
            }
            .alert("Actualizar Odómetro", isPresented: $showOdoSheet) {
                TextField("Kilómetros totales", text: $odoDraft)
                    .keyboardType(.numberPad)
                Button("Cancelar", role: .cancel) {}
                Button("Guardar") {
                    if let val = Double(odoDraft), val >= 0 {
                        appState.motorcycleOdometerKm = val
                    }
                }
            }
        }
    }

    private func maintenanceRow(_ item: MaintenanceItem) -> some View {
        let progress = item.progressFraction(currentOdo: appState.motorcycleOdometerKm)
        let rem = item.remainingKm(currentOdo: appState.motorcycleOdometerKm)
        let barColor: Color = progress >= 0.9 ? HimaTheme.alertRed : (progress >= 0.7 ? HimaTheme.amber : HimaTheme.safeGreen)

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: item.category.systemImage)
                    .foregroundStyle(barColor)
                Text(item.title)
                    .font(.subheadline.bold())
                    .foregroundStyle(.white)
                Spacer()
                Button("Hecho") {
                    item.lastDoneKm = appState.motorcycleOdometerKm
                    item.lastDoneDate = Date()
                    try? modelContext.save()
                    appState.showToast("\(item.title) marcado al día")
                }
                .font(.caption.bold())
                .foregroundStyle(.black)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(HimaTheme.safeGreen)
                .clipShape(Capsule())
                .buttonStyle(.plain)
            }

            if item.intervalKm > 0 {
                ProgressView(value: progress)
                    .tint(barColor)
                Text(rem > 0 ? "Faltan \(Int(rem.rounded())) km (cada \(Int(item.intervalKm)) km)" : "¡Vencido hace \(Int(abs(rem).rounded())) km!")
                    .font(.caption2)
                    .foregroundStyle(rem > 0 ? HimaTheme.textSecondary : HimaTheme.alertRed)
            } else if let due = item.dueDate {
                Text("Vence: \(due, style: .date)")
                    .font(.caption2)
                    .foregroundStyle(HimaTheme.amber)
            }
        }
        .padding(.vertical, 4)
    }

    private func statMini(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 13, weight: .black, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.caption2)
                .foregroundStyle(HimaTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(HimaTheme.bgElevated)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct AddFuelSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    let defaultOdo: Double
    @State private var odoText = ""
    @State private var litersText = "12.5"
    @State private var priceText = ""
    @State private var station = "ANCAP"

    var body: some View {
        NavigationStack {
            Form {
                TextField("Odómetro (km)", text: $odoText)
                    .keyboardType(.decimalPad)
                TextField("Litros cargados", text: $litersText)
                    .keyboardType(.decimalPad)
                TextField("Costo total (opcional)", text: $priceText)
                    .keyboardType(.decimalPad)
                TextField("Estación", text: $station)
            }
            .scrollContentBackground(.hidden)
            .background(HimaTheme.bgPrimary)
            .navigationTitle("Carga de Nafta")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        let odo = Double(odoText.replacingOccurrences(of: ",", with: ".")) ?? defaultOdo
                        let liters = Double(litersText.replacingOccurrences(of: ",", with: ".")) ?? 0
                        let price = Double(priceText.replacingOccurrences(of: ",", with: ".")) ?? 0
                        guard liters > 0 else { return }
                        modelContext.insert(FuelLogEntry(odometerKm: odo, liters: liters, priceTotal: price, stationName: station))
                        if odo > appState.motorcycleOdometerKm {
                            appState.motorcycleOdometerKm = odo
                        }
                        try? modelContext.save()
                        appState.showToast("Carga de \(String(format: "%.1f L", liters)) guardada")
                        dismiss()
                    }
                    .foregroundStyle(HimaTheme.amber)
                    .fontWeight(.bold)
                }
            }
            .onAppear {
                odoText = "\(Int(defaultOdo.rounded()))"
            }
        }
    }
}
