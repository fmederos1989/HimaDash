import SwiftUI
import SwiftData
import CoreLocation
import UniformTypeIdentifiers

struct GarageView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \MaintenanceItem.title) private var items: [MaintenanceItem]
    @Query(sort: \MaintenanceRecord.performedAt, order: .reverse) private var maintenanceRecords: [MaintenanceRecord]
    @Query(sort: \FuelLogEntry.date, order: .reverse) private var fuelLogs: [FuelLogEntry]
    @Query(sort: \FavoritePlace.createdAt) private var favorites: [FavoritePlace]
    @Query(sort: \RideRoute.startedAt, order: .reverse) private var routes: [RideRoute]

    @AppStorage("himadash.fuel.pricePerLiter") private var currentFuelPricePerLiter: Double = 78.5
    @State private var showFuelSheet = false
    @State private var editingFuelLog: FuelLogEntry?
    @State private var showFuelPriceAlert = false
    @State private var fuelPriceDraft = ""
    @State private var showAddFavoriteSheet = false
    @State private var showParkedBikeSheet = false
    @State private var showAddDocumentSheet = false
    @State private var viewingDocument: BikeDocumentEntry?
    @State private var showOdoSheet = false
    @State private var odoDraft = ""
    @State private var showCreateMaintenanceSheet = false
    @State private var editingMaintenanceItem: MaintenanceItem?
    @State private var loggingMaintenanceItem: MaintenanceItem?
    @State private var showMaintenanceHistorySheet = false
    @State private var historyFilterItemID: UUID? = nil
    @State private var exportedBackupURL: URL?
    @State private var showBackupImporter = false

    private var fuelSummary: GarageStats.FuelSummary {
        GarageStats.computeFuelSummary(entries: fuelLogs)
    }

    private var totalRecordedRoutesKm: Double {
        routes.reduce(0.0) { $0 + max(0.0, $1.distanceMeters) } / 1000.0
    }

    private var totalCostSummary: GarageStats.TotalCostSummary {
        GarageStats.computeTotalCostSummary(
            fuelLogs: fuelLogs,
            maintenanceRecords: maintenanceRecords,
            currentOdometerKm: appState.motorcycleOdometerKm,
            recordedRoutesKm: totalRecordedRoutesKm
        )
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
                                statMini(value: fuelSummary.costPerKm > 0 ? String(format: "$%.1f/km", fuelSummary.costPerKm) : "--", label: "Nafta/km")
                            }

                            let tankStatus = GarageStats.remainingTankStatus(
                                currentOdometerKm: appState.liveOdometerKm,
                                entries: fuelLogs
                            )
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Image(systemName: "fuelpump.fill")
                                        .font(.caption.bold())
                                        .foregroundStyle(
                                            !tankStatus.hasFuelBaseline ? HimaTheme.textSecondary :
                                                (tankStatus.estimatedRemainingKm <= 60 ? HimaTheme.alertRed :
                                                    (tankStatus.estimatedRemainingKm <= 110 ? HimaTheme.amber : HimaTheme.safeGreen))
                                        )
                                    Text("AUTONOMÍA RESTANTE (TANQUE 17 L)")
                                        .font(.system(size: 10, weight: .black))
                                        .foregroundStyle(HimaTheme.textSecondary)
                                    Spacer()
                                    if tankStatus.hasFuelBaseline {
                                        Text("~\(Int(tankStatus.estimatedRemainingKm.rounded())) km")
                                            .font(.caption.bold())
                                            .foregroundStyle(
                                                tankStatus.estimatedRemainingKm <= 60 ? HimaTheme.alertRed :
                                                    (tankStatus.estimatedRemainingKm <= 110 ? HimaTheme.amber : HimaTheme.safeGreen)
                                            )
                                    }
                                }

                                if tankStatus.hasFuelBaseline {
                                    let fraction = max(0.0, min(1.0, tankStatus.estimatedRemainingLiters / GarageStats.himalayan450TankLiters))
                                    let barColor: Color = tankStatus.estimatedRemainingKm <= 60
                                        ? HimaTheme.alertRed
                                        : (tankStatus.estimatedRemainingKm <= 110 ? HimaTheme.amber : HimaTheme.safeGreen)
                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            Capsule().fill(HimaTheme.bgPrimary.opacity(0.75))
                                            Capsule()
                                                .fill(barColor)
                                                .frame(width: max(6, geo.size.width * fraction))
                                        }
                                    }
                                    .frame(height: 8)

                                    Text("~\(Int(tankStatus.estimatedRemainingKm.rounded())) km restantes (~\(String(format: "%.1f", tankStatus.estimatedRemainingLiters)) L)")
                                        .font(.caption2)
                                        .foregroundStyle(HimaTheme.textSecondary)
                                } else {
                                    Text("Registrá una carga con 'Tanque lleno' para activar la alerta de autonomía en ruta.")
                                        .font(.caption2)
                                        .foregroundStyle(HimaTheme.textSecondary)
                                }
                            }
                            .padding(10)
                            .background(HimaTheme.bgElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                            // Total Cost of Ownership (Fuel + Maintenance)
                            let tco = totalCostSummary
                            if tco.totalSpend > 0 {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text("COSTO REAL TOTAL")
                                            .font(.system(size: 10, weight: .black))
                                            .foregroundStyle(HimaTheme.textSecondary)
                                        Spacer()
                                        Text(tco.totalCostPerKm > 0 ? String(format: "$%.2f / km", tco.totalCostPerKm) : String(format: "$%.0f total", tco.totalSpend))
                                            .font(.caption.bold())
                                            .foregroundStyle(HimaTheme.routeCyan)
                                    }
                                    GeometryReader { geo in
                                        HStack(spacing: 2) {
                                            if tco.fuelShareFraction > 0 {
                                                Capsule()
                                                    .fill(HimaTheme.amber)
                                                    .frame(width: max(4, (geo.size.width - 2) * tco.fuelShareFraction))
                                            }
                                            if tco.maintenanceShareFraction > 0 {
                                                Capsule()
                                                    .fill(HimaTheme.routeCyan)
                                                    .frame(width: max(4, (geo.size.width - 2) * tco.maintenanceShareFraction))
                                            }
                                        }
                                    }
                                    .frame(height: 8)
                                    HStack {
                                        Text(String(format: "Nafta $%.0f (%d%%)", tco.fuelSpend, Int((tco.fuelShareFraction * 100).rounded())))
                                            .foregroundStyle(HimaTheme.amber)
                                        Spacer()
                                        Text(String(format: "Mant. $%.0f (%d%%)", tco.maintenanceSpend, Int((tco.maintenanceShareFraction * 100).rounded())))
                                            .foregroundStyle(HimaTheme.routeCyan)
                                    }
                                    .font(.caption2.bold())
                                }
                                .padding(10)
                                .background(HimaTheme.bgElevated)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                        }
                        .padding(.vertical, 6)
                        .listRowBackground(HimaTheme.bgCard)
                    }

                    // Parked Bike Location
                    Section("Dónde estacioné la moto") {
                        if let parked = appState.parkedBikeLocation {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 10) {
                                    Image(systemName: "mappin.and.ellipse")
                                        .font(.title3.bold())
                                        .foregroundStyle(HimaTheme.safeGreen)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 4) {
                                            Text(parked.isAutomatic ? "Guardado automático" : "Ubicación guardada")
                                                .font(.subheadline.bold())
                                                .foregroundStyle(.white)
                                            if parked.photoFileName != nil {
                                                Image(systemName: "camera.fill")
                                                    .font(.caption2)
                                                    .foregroundStyle(HimaTheme.amber)
                                            }
                                        }
                                        HStack(spacing: 4) {
                                            Text(parked.savedAt, style: .date)
                                            Text(parked.savedAt, style: .time)
                                            if let loc = appState.locationEngine.currentLocation {
                                                let dist = GeoMath.haversineDistance(loc.coordinate, parked.coordinate)
                                                Text("• a \(GeoMath.formatDistanceCompact(dist))")
                                                    .foregroundStyle(HimaTheme.routeCyan)
                                            }
                                        }
                                        .font(.caption2)
                                        .foregroundStyle(HimaTheme.textSecondary)
                                        if !parked.note.isEmpty {
                                            Text(parked.note)
                                                .font(.caption2)
                                                .foregroundStyle(HimaTheme.amber)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                }

                                HStack(spacing: 8) {
                                    Button {
                                        let origin = appState.locationEngine.currentLocation?.coordinate
                                        let cams = appState.allCamerasSnapshot()
                                        appState.selectedTab = 0
                                        Task {
                                            await appState.navigationEngine.calculateRoutes(
                                                to: parked.coordinate,
                                                name: "Moto estacionada",
                                                from: origin,
                                                cameras: cams,
                                                radarEngine: appState.radarEngine
                                            )
                                        }
                                    } label: {
                                        Label("Ir", systemImage: "location.north.fill")
                                            .font(.caption.bold())
                                            .foregroundStyle(.black)
                                            .frame(maxWidth: .infinity, minHeight: 34)
                                            .background(HimaTheme.safeGreen)
                                            .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        showParkedBikeSheet = true
                                    } label: {
                                        Label("Ver / Foto", systemImage: "photo")
                                            .font(.caption.bold())
                                            .foregroundStyle(.white)
                                            .frame(maxWidth: .infinity, minHeight: 34)
                                            .background(HimaTheme.bgElevated)
                                            .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        appState.saveParkedBike(note: parked.note, automatic: false)
                                        appState.showToast("Ubicación actualizada")
                                    } label: {
                                        Text("Aquí")
                                            .font(.caption.bold())
                                            .foregroundStyle(.black)
                                            .padding(.horizontal, 12)
                                            .frame(minHeight: 34)
                                            .background(HimaTheme.amber)
                                            .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 4)
                            .listRowBackground(HimaTheme.bgCard)
                        } else {
                            Button {
                                appState.saveParkedBike(automatic: false)
                                if appState.parkedBikeLocation != nil {
                                    appState.showToast("Ubicación de la moto guardada")
                                }
                            } label: {
                                Label("Guardar dónde estacioné la moto", systemImage: "mappin.and.ellipse")
                                    .fontWeight(.bold)
                                    .foregroundStyle(HimaTheme.safeGreen)
                            }
                            .listRowBackground(HimaTheme.bgCard)
                        }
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
                                    appState.selectedTab = 0
                                    appState.showToast("Trazando ruta a \(fav.name)…")
                                    Task {
                                        await appState.weatherService.refreshDestination(at: fav.coordinate)
                                    }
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
                            let toDelete = offsets.map { favorites[$0] }
                            for fav in toDelete {
                                modelContext.delete(fav)
                            }
                            try? modelContext.save()
                            appState.showToast("Favorito eliminado")
                        }
                    }

                    // Maintenance Checklist
                    Section {
                        HStack(spacing: 10) {
                            Button {
                                showCreateMaintenanceSheet = true
                            } label: {
                                Label("Nuevo", systemImage: "plus.circle.fill")
                                    .font(.caption.bold())
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(HimaTheme.amber)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                historyFilterItemID = nil
                                showMaintenanceHistorySheet = true
                            } label: {
                                Label("Historial (\(maintenanceRecords.count))", systemImage: "clock.arrow.circlepath")
                                    .font(.caption.bold())
                                    .foregroundStyle(HimaTheme.routeCyan)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(HimaTheme.bgElevated)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            Spacer()
                        }
                        .listRowBackground(HimaTheme.bgCard)

                        Toggle("Recordatorios locales (km / fecha)", isOn: Binding(
                            get: { appState.maintenanceNotificationService.isEnabled },
                            set: { newValue in
                                Task {
                                    let ok = await appState.maintenanceNotificationService.setEnabled(
                                        newValue,
                                        items: items,
                                        currentOdometerKm: appState.motorcycleOdometerKm
                                    )
                                    if newValue && !ok {
                                        appState.showToast("Habilitá notificaciones en Ajustes del iPhone")
                                    } else if newValue {
                                        appState.showToast("Recordatorios de mantenimiento activados")
                                    }
                                }
                            }
                        ))
                        .font(.caption.bold())
                        .tint(HimaTheme.safeGreen)
                        .listRowBackground(HimaTheme.bgCard)

                        ForEach(items) { item in
                            maintenanceRow(item)
                                .listRowBackground(HimaTheme.bgCard)
                        }
                    } header: {
                        Text("Mantenimiento")
                    }

                    // Fuel Log (ANCAP / Nafta)
                    Section {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Precio actual de la nafta")
                                    .font(.caption)
                                    .foregroundStyle(HimaTheme.textSecondary)
                                Text(String(format: "$%.1f / L", currentFuelPricePerLiter))
                                    .font(.headline.bold())
                                    .foregroundStyle(HimaTheme.amber)
                            }
                            Spacer()
                            Button("Editar $/L") {
                                fuelPriceDraft = String(format: "%.1f", currentFuelPricePerLiter)
                                showFuelPriceAlert = true
                            }
                            .font(.caption.bold())
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(HimaTheme.amber)
                            .clipShape(Capsule())
                            .buttonStyle(.plain)
                        }
                        .listRowBackground(HimaTheme.bgCard)

                        Button {
                            showFuelSheet = true
                        } label: {
                            Label("Registrar carga de nafta", systemImage: "fuelpump.fill")
                                .fontWeight(.bold)
                                .foregroundStyle(HimaTheme.safeGreen)
                        }
                        .listRowBackground(HimaTheme.bgCard)

                        if !fuelLogs.isEmpty {
                            let totalLiters = fuelLogs.reduce(0) { $0 + $1.liters }
                            let totalSpent = fuelLogs.reduce(0) { $0 + $1.priceTotal }
                            HStack {
                                Text("\(fuelLogs.count) cargas")
                                Spacer()
                                Text(String(format: "%.1f L totales", totalLiters))
                                Spacer()
                                Text(String(format: "$%.0f total", totalSpent))
                                    .foregroundStyle(HimaTheme.amber)
                            }
                            .font(.caption.bold())
                            .foregroundStyle(HimaTheme.textSecondary)
                            .listRowBackground(HimaTheme.bgElevated)
                        }

                        ForEach(fuelLogs) { log in
                            let eff = GarageStats.kmPerLiter(for: log, in: fuelLogs)
                            Button {
                                editingFuelLog = log
                            } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 4) {
                                            Text("\(log.stationName) • \(String(format: "%.1f L", log.liters))")
                                                .font(.subheadline.bold())
                                                .foregroundStyle(.white)
                                            Image(systemName: "pencil")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(HimaTheme.textSecondary.opacity(0.75))
                                        }
                                        let unitPrice = log.effectivePricePerLiter
                                        let priceTxt = unitPrice > 0 ? String(format: " • $%.1f/L", unitPrice) : ""
                                        Text("\(log.date, style: .date) • \(Int(log.odometerKm.rounded())) km\(priceTxt)")
                                            .font(.caption2)
                                            .foregroundStyle(HimaTheme.textSecondary)
                                    }
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 3) {
                                        if log.priceTotal > 0 {
                                            Text(String(format: "$%.0f", log.priceTotal))
                                                .font(.subheadline.bold())
                                                .foregroundStyle(HimaTheme.amber)
                                        }
                                        if !log.isFullTank {
                                            Text("PARCIAL")
                                                .font(.caption2.bold())
                                                .foregroundStyle(HimaTheme.amber)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(HimaTheme.amber.opacity(0.16))
                                                .clipShape(Capsule())
                                        } else if let eff {
                                            Text(String(format: "%.1f km/L", eff))
                                                .font(.caption2.bold())
                                                .foregroundStyle(HimaTheme.safeGreen)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(HimaTheme.safeGreen.opacity(0.16))
                                                .clipShape(Capsule())
                                        } else {
                                            Text("LLENO (base)")
                                                .font(.caption2.bold())
                                                .foregroundStyle(HimaTheme.routeCyan)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(HimaTheme.routeCyan.opacity(0.15))
                                                .clipShape(Capsule())
                                        }
                                    }
                                }
                                .padding(.vertical, 2)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    modelContext.delete(log)
                                    try? modelContext.save()
                                    appState.showToast("Carga eliminada")
                                } label: {
                                    Label("Eliminar", systemImage: "trash")
                                }
                                Button {
                                    editingFuelLog = log
                                } label: {
                                    Label("Editar", systemImage: "pencil")
                                }
                                .tint(HimaTheme.amber)
                            }
                            .listRowBackground(HimaTheme.bgCard)
                        }
                    } header: {
                        Text("Combustible e Historial (Tanque 17 L)")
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
                            if appState.navigationEngine.isNavigating {
                                if let url = appState.safetyService.whatsAppETAURL(
                                    destinationName: appState.navigationEngine.destinationName,
                                    remainingTimeSeconds: appState.navigationEngine.remainingTimeSeconds,
                                    remainingDistanceMeters: appState.navigationEngine.remainingDistanceMeters,
                                    coord: appState.locationEngine.currentLocation?.coordinate
                                ) {
                                    UIApplication.shared.open(url)
                                }
                            } else if let url = appState.safetyService.whatsAppShareURL(coord: appState.locationEngine.currentLocation?.coordinate) {
                                appState.showToast("Iniciá una ruta para incluir hora de llegada")
                                UIApplication.shared.open(url)
                            }
                        } label: {
                            Label("Enviar 'Voy en camino (ETA)' por WhatsApp", systemImage: "clock.badge.checkmark.fill")
                                .foregroundStyle(HimaTheme.safeGreen)
                        }

                        Button {
                            appState.safetyService.triggerCrashAlert()
                        } label: {
                            Label("Probar alerta SOS (30 s)", systemImage: "sos")
                                .foregroundStyle(HimaTheme.alertRed)
                        }

                        Toggle("Telemetría de inclinación y Fuerza G", isOn: Binding(
                            get: { appState.safetyService.isTelemetryEnabled },
                            set: { appState.safetyService.isTelemetryEnabled = $0 }
                        ))
                        .tint(HimaTheme.amber)

                        if appState.safetyService.isTelemetryEnabled {
                            HStack {
                                Text("Inclinación: \(Int(abs(appState.safetyService.leanAngleDegrees).rounded()))° • Máx I:\(Int(appState.safetyService.maxLeftLeanDegrees.rounded()))° D:\(Int(appState.safetyService.maxRightLeanDegrees.rounded()))° • \(String(format: "%.1f", appState.safetyService.currentGForce))G")
                                    .font(.caption2.bold())
                                    .foregroundStyle(HimaTheme.textSecondary)
                                Spacer()
                                Button("Calibrar 0°") {
                                    appState.safetyService.calibrateLeanZero()
                                    appState.showToast("Inclinación calibrada en 0° (moto derecha)")
                                }
                                .font(.caption2.bold())
                                .foregroundStyle(.black)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(HimaTheme.amber)
                                .clipShape(Capsule())
                                .buttonStyle(.plain)
                            }
                        }

                        Toggle("Alertas de peajes MTOP Uruguay", isOn: Binding(
                            get: { appState.tollMonitor.tollAlertsEnabled },
                            set: { appState.tollMonitor.tollAlertsEnabled = $0 }
                        ))
                        .tint(HimaTheme.routeCyan)
                    }
                    .listRowBackground(HimaTheme.bgCard)

                    // Offline Document Vault & Roadside Assistance
                    Section {
                        TextField("Auxilio / Aseguradora", text: Binding(
                            get: { appState.documentVault.roadsideAssistanceName },
                            set: { appState.documentVault.roadsideAssistanceName = $0 }
                        ))
                        .listRowBackground(HimaTheme.bgCard)

                        TextField("Teléfono auxilio / seguro", text: Binding(
                            get: { appState.documentVault.roadsideAssistancePhone },
                            set: { appState.documentVault.roadsideAssistancePhone = $0 }
                        ))
                        .keyboardType(.phonePad)
                        .listRowBackground(HimaTheme.bgCard)

                        if let callURL = appState.documentVault.callAssistanceURL {
                            Button {
                                UIApplication.shared.open(callURL)
                            } label: {
                                Label("Llamar a \(appState.documentVault.roadsideAssistanceName)", systemImage: "phone.fill")
                                    .fontWeight(.bold)
                                    .foregroundStyle(HimaTheme.safeGreen)
                            }
                            .listRowBackground(HimaTheme.bgCard)
                        }

                        Button {
                            showAddDocumentSheet = true
                        } label: {
                            Label("Agregar documento offline (Foto / PDF)", systemImage: "doc.badge.plus")
                                .fontWeight(.bold)
                                .foregroundStyle(HimaTheme.amber)
                        }
                        .listRowBackground(HimaTheme.bgCard)

                        ForEach(appState.documentVault.documents) { doc in
                            Button {
                                viewingDocument = doc
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: doc.kind.systemImage)
                                        .font(.body.bold())
                                        .foregroundStyle(HimaTheme.routeCyan)
                                        .frame(width: 28)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(doc.title)
                                            .font(.subheadline.bold())
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        Text("\(doc.kind.displayName) • \(doc.isPDF ? "PDF" : "Foto")")
                                            .font(.caption2)
                                            .foregroundStyle(HimaTheme.textSecondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(HimaTheme.textSecondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    appState.documentVault.deleteDocument(doc)
                                    appState.showToast("Documento eliminado")
                                } label: {
                                    Label("Eliminar", systemImage: "trash")
                                }
                            }
                            .listRowBackground(HimaTheme.bgCard)
                        }
                    } header: {
                        Text("Bóveda de Documentos Offline & Auxilio")
                    } footer: {
                        Text("Guardá fotos o PDF de SOA, libreta de propiedad, licencia y póliza para tenerlos disponibles sin señal en ruta.")
                    }

                    // App Updates (SideStore / AltStore Source)
                    Section {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Versión instalada")
                                    .font(.caption)
                                    .foregroundStyle(HimaTheme.textSecondary)
                                Text(appState.updateService.currentVersionDisplay)
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.white)
                            }
                            Spacer()
                            if let update = appState.updateService.availableUpdate {
                                Text("v\(update.version) disponible")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(HimaTheme.amber)
                                    .clipShape(Capsule())
                            } else {
                                Text("Al día")
                                    .font(.caption2.bold())
                                    .foregroundStyle(HimaTheme.safeGreen)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(HimaTheme.safeGreen.opacity(0.16))
                                    .clipShape(Capsule())
                            }
                        }
                        .listRowBackground(HimaTheme.bgCard)

                        if let update = appState.updateService.availableUpdate {
                            VStack(alignment: .leading, spacing: 10) {
                                if !update.releaseNotes.isEmpty {
                                    Text(update.releaseNotes)
                                        .font(.caption)
                                        .foregroundStyle(HimaTheme.textSecondary)
                                        .lineLimit(5)
                                }
                                Button {
                                    appState.showToast(appState.updateService.openUpdateInstaller())
                                } label: {
                                    Label("Actualizar a v\(update.version)", systemImage: "arrow.down.circle.fill")
                                        .font(.subheadline.bold())
                                        .foregroundStyle(.black)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .background(HimaTheme.amber)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 4)
                            .listRowBackground(HimaTheme.bgCard)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Button {
                                Task {
                                    await appState.updateService.checkForUpdates(manual: true)
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    if appState.updateService.isChecking {
                                        ProgressView()
                                            .controlSize(.small)
                                            .tint(HimaTheme.amber)
                                    } else {
                                        Image(systemName: "arrow.clockwise")
                                    }
                                    Text("Buscar actualizaciones ahora")
                                        .fontWeight(.semibold)
                                }
                                .foregroundStyle(HimaTheme.amber)
                            }
                            .disabled(appState.updateService.isChecking)

                            if let status = appState.updateService.lastStatusMessage {
                                Text(status)
                                    .font(.caption2)
                                    .foregroundStyle(HimaTheme.textSecondary)
                            }
                        }
                        .listRowBackground(HimaTheme.bgCard)

                        Toggle("Buscar automáticamente", isOn: Binding(
                            get: { appState.updateService.autoCheckEnabled },
                            set: { appState.updateService.autoCheckEnabled = $0 }
                        ))
                        .tint(HimaTheme.amber)
                        .listRowBackground(HimaTheme.bgCard)

                        Button {
                            if !appState.updateService.openSourceInSideStore() {
                                UIPasteboard.general.string = AppUpdateService.sourceURLString
                                appState.showToast("SideStore no detectado — link copiado")
                            }
                        } label: {
                            Label("Agregar Source a SideStore", systemImage: "plus.app.fill")
                                .foregroundStyle(HimaTheme.routeCyan)
                        }
                        .listRowBackground(HimaTheme.bgCard)

                        Button {
                            if !appState.updateService.openSourceInAltStore() {
                                UIPasteboard.general.string = AppUpdateService.sourceURLString
                                appState.showToast("AltStore no detectado — link copiado")
                            }
                        } label: {
                            Label("Agregar Source a AltStore", systemImage: "plus.square.fill")
                                .foregroundStyle(HimaTheme.routeCyan)
                        }
                        .listRowBackground(HimaTheme.bgCard)

                        Button {
                            UIPasteboard.general.string = AppUpdateService.sourceURLString
                            appState.showToast("Link del Source copiado")
                        } label: {
                            Label("Copiar link del Source (apps.json)", systemImage: "doc.on.doc")
                                .foregroundStyle(.white)
                        }
                        .listRowBackground(HimaTheme.bgCard)
                    } header: {
                        Text("Actualizaciones (SideStore / AltStore)")
                    } footer: {
                        Text("Agregá el Source una sola vez en SideStore (ideal, sin Mac ni cable) o AltStore. Cada mejora publicada aparece para actualizar con 1 toque conservando tus rutas, radares y ajustes.")
                    }

                    // Full JSON Backup & Restore (ideal for SideStore reinstalls)
                    Section {
                        Button {
                            do {
                                let url = try BackupService.exportToTemporaryFile(
                                    modelContext: modelContext,
                                    odometerKm: appState.motorcycleOdometerKm,
                                    fuelPricePerLiter: currentFuelPricePerLiter
                                )
                                exportedBackupURL = url
                                appState.showToast("Backup listo para compartir o guardar")
                            } catch {
                                appState.showToast("Error generando backup: \(error.localizedDescription)")
                            }
                        } label: {
                            Label("Preparar backup completo (.json)", systemImage: "externaldrive.badge.plus")
                                .fontWeight(.semibold)
                                .foregroundStyle(HimaTheme.amber)
                        }
                        .listRowBackground(HimaTheme.bgCard)

                        if let backupURL = exportedBackupURL {
                            ShareLink(item: backupURL) {
                                Label("Exportar / Guardar backup (.json)", systemImage: "square.and.arrow.up")
                                    .fontWeight(.bold)
                                    .foregroundStyle(HimaTheme.safeGreen)
                            }
                            .listRowBackground(HimaTheme.bgCard)
                        }

                        Button {
                            showBackupImporter = true
                        } label: {
                            Label("Restaurar desde archivo .json", systemImage: "arrow.down.doc.fill")
                                .foregroundStyle(HimaTheme.routeCyan)
                        }
                        .listRowBackground(HimaTheme.bgCard)
                    } header: {
                        Text("Respaldo de Datos (Backup JSON)")
                    } footer: {
                        Text("Exportá tus rutas, radares, cargas de nafta, favoritos y mantenimientos antes de reinstalar con SideStore.")
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Mi Himalayan 450")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showFuelSheet) {
                AddFuelSheet(
                    defaultOdo: appState.motorcycleOdometerKm,
                    currentFuelPricePerLiter: $currentFuelPricePerLiter
                )
            }
            .sheet(item: $editingFuelLog) { log in
                EditFuelSheet(
                    entry: log,
                    currentFuelPricePerLiter: $currentFuelPricePerLiter
                )
            }
            .sheet(isPresented: $showParkedBikeSheet) {
                ParkedBikeDetailSheet()
            }
            .sheet(isPresented: $showAddDocumentSheet) {
                AddBikeDocumentSheet()
            }
            .sheet(item: $viewingDocument) { doc in
                BikeDocumentViewerSheet(document: doc)
            }
            .sheet(isPresented: $showCreateMaintenanceSheet) {
                EditMaintenanceItemSheet(existingItem: nil)
            }
            .sheet(item: $editingMaintenanceItem) { item in
                EditMaintenanceItemSheet(existingItem: item)
            }
            .sheet(item: $loggingMaintenanceItem) { item in
                LogMaintenanceSheet(item: item)
            }
            .sheet(isPresented: $showMaintenanceHistorySheet) {
                MaintenanceHistorySheet(initialItemID: historyFilterItemID)
            }
            .fileImporter(
                isPresented: $showBackupImporter,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                guard case .success(let urls) = result, let url = urls.first else { return }
                let secured = url.startAccessingSecurityScopedResource()
                defer { if secured { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url),
                      let backup = try? BackupService.decodeBackup(from: data) else {
                    appState.showToast("El archivo JSON no es un backup válido.")
                    return
                }
                do {
                    let summary = try BackupService.importBackup(
                        backup,
                        into: modelContext,
                        currentOdometerKm: appState.motorcycleOdometerKm,
                        onOdometerUpdate: { newOdo in
                            appState.motorcycleOdometerKm = newOdo
                        },
                        onFuelPriceUpdate: { newPrice in
                            currentFuelPricePerLiter = newPrice
                        }
                    )
                    appState.refreshCameraCache()
                    appState.syncMaintenanceNotifications()
                    appState.showToast(summary.summaryText)
                } catch {
                    appState.showToast("Error restaurando backup: \(error.localizedDescription)")
                }
            }
            .alert("Precio actual de la nafta", isPresented: $showFuelPriceAlert) {
                TextField("Pesos por litro (ej: 78.5)", text: $fuelPriceDraft)
                    .keyboardType(.decimalPad)
                Button("Cancelar", role: .cancel) {}
                Button("Guardar") {
                    let raw = fuelPriceDraft.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
                    if let val = Double(raw), val.isFinite, val > 0 {
                        currentFuelPricePerLiter = val
                        appState.showToast(String(format: "Precio actualizado: $%.1f / L", val))
                    }
                }
            } message: {
                Text("Se usará para calcular automáticamente el costo en cada nueva carga.")
            }
            .sheet(isPresented: $showAddFavoriteSheet) {
                AddFavoritePlaceSheet()
            }
            .alert("Actualizar Odómetro", isPresented: $showOdoSheet) {
                TextField("Kilómetros totales", text: $odoDraft)
                    .keyboardType(.decimalPad)
                Button("Cancelar", role: .cancel) {}
                Button("Guardar") {
                    let raw = odoDraft.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
                    if let val = Double(raw), val.isFinite, val >= 0 {
                        appState.motorcycleOdometerKm = val
                    }
                }
            }
        }
    }

    private func maintenanceRow(_ item: MaintenanceItem) -> some View {
        let currentOdo = appState.motorcycleOdometerKm
        let hasBaseline = item.hasRecordedService || item.dueDate != nil
        let progress = item.progressFraction(currentOdo: currentOdo)
        let rem = item.remainingKm(currentOdo: currentOdo)
        let overdue = item.isOverdue(currentOdo: currentOdo)
        let dueSoon = item.isDueSoon(currentOdo: currentOdo)
        let barColor: Color = !hasBaseline
            ? HimaTheme.textSecondary
            : (overdue ? HimaTheme.alertRed : (dueSoon ? HimaTheme.amber : HimaTheme.safeGreen))
        let historyCount = maintenanceRecords.filter { $0.maintenanceItemID == item.id }.count

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        editingMaintenanceItem = item
                    } label: {
                        Image(systemName: item.category.systemImage)
                            .foregroundStyle(barColor)
                            .frame(width: 20)
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 2) {
                        Button {
                            editingMaintenanceItem = item
                        } label: {
                            Text(item.title)
                                .font(.subheadline.bold())
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)

                        HStack(spacing: 4) {
                            if item.hasRecordedService {
                                Text("Últ.: \(Int(item.lastDoneKm.rounded())) km")
                                Text("•")
                                Text(item.lastDoneDate, style: .date)
                            } else if item.intervalKm > 0 {
                                Text("Sin registros aún • cada \(Int(item.intervalKm.rounded())) km")
                            } else if item.dueDate == nil && item.intervalMonths > 0 {
                                Text("Sin fecha cargada • cada \(item.intervalMonths) m")
                            } else if item.dueDate == nil {
                                Text("Sin registros aún")
                            }

                            if historyCount > 0 {
                                Button {
                                    historyFilterItemID = item.id
                                    showMaintenanceHistorySheet = true
                                } label: {
                                    Text("• \(historyCount) reg.")
                                        .fontWeight(.semibold)
                                        .foregroundStyle(HimaTheme.routeCyan)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(HimaTheme.textSecondary)
                        .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                Button {
                    editingMaintenanceItem = item
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.caption.bold())
                        .foregroundStyle(HimaTheme.textSecondary)
                        .padding(7)
                        .background(HimaTheme.bgElevated)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)

                Button("Registrar") {
                    loggingMaintenanceItem = item
                }
                .font(.caption.bold())
                .foregroundStyle(.black)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(HimaTheme.safeGreen)
                .clipShape(Capsule())
                .buttonStyle(.plain)
            }

            if item.hasRecordedService && item.intervalKm > 0 {
                ProgressView(value: progress)
                    .tint(barColor)
                HStack {
                    Text(rem > 0 ? "Faltan \(Int(rem.rounded())) km" : "¡Vencido hace \(Int(abs(rem).rounded())) km!")
                        .foregroundStyle(rem > 0 ? HimaTheme.textSecondary : HimaTheme.alertRed)
                    Spacer()
                    if let target = item.nextDueKm() {
                        Text("Próximo: \(Int(target.rounded())) km • cada \(Int(item.intervalKm.rounded())) km")
                            .foregroundStyle(HimaTheme.textSecondary)
                    }
                }
                .font(.caption2)
            }

            if let due = item.dueDate {
                let days = item.remainingDays() ?? 0
                HStack(spacing: 4) {
                    Text(days < 0 ? "¡Vencido!" : "Vence:")
                    Text(due, style: .date)
                    if item.intervalMonths > 0 {
                        Text("• cada \(item.intervalMonths) m")
                    }
                }
                .font(.caption2.bold())
                .foregroundStyle(days < 0 ? HimaTheme.alertRed : (days <= max(1, item.reminderLeadDays) ? HimaTheme.amber : HimaTheme.safeGreen))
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
    enum FuelField {
        case odo, price, total, liters
    }

    @EnvironmentObject private var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    let defaultOdo: Double
    @Binding var currentFuelPricePerLiter: Double

    @State private var odoText = ""
    @State private var pricePerLiterText = ""
    @State private var litersText = "12.5"
    @State private var totalPriceText = ""
    @State private var station = "ANCAP Super 95"
    @State private var isFullTank = true
    @State private var lastEditedAnchor: FuelField = .liters
    @FocusState private var focusedField: FuelField?

    private let stationPresets = ["ANCAP 95", "ANCAP 97", "AXION", "DISA"]

    private var canSave: Bool {
        guard let liters = parseNumber(litersText), liters.isFinite, liters > 0 else { return false }
        if !odoText.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let odo = parseNumber(odoText), odo.isFinite, odo >= 0 else { return false }
        }
        return true
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Estación / Combustible") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(stationPresets, id: \.self) { preset in
                                Button(preset) {
                                    station = preset == "ANCAP 95" ? "ANCAP Super 95" : (preset == "ANCAP 97" ? "ANCAP Premium 97" : preset)
                                }
                                .font(.caption.bold())
                                .foregroundStyle(station.contains(preset.components(separatedBy: " ").last ?? preset) ? .black : .white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(station.contains(preset.components(separatedBy: " ").last ?? preset) ? HimaTheme.amber : HimaTheme.bgElevated)
                                .clipShape(Capsule())
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    TextField("Estación", text: $station)
                }
                .listRowBackground(HimaTheme.bgCard)

                Section("Datos de la carga") {
                    HStack {
                        Text("Odómetro (km)")
                        Spacer()
                        TextField("0", text: $odoText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .odo)
                    }
                    HStack {
                        Text("Precio actual ($/L)")
                        Spacer()
                        TextField("78.5", text: $pricePerLiterText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(HimaTheme.amber)
                            .focused($focusedField, equals: .price)
                            .onChange(of: pricePerLiterText) { _, _ in
                                if focusedField == .price {
                                    recalculateForPriceChange()
                                }
                            }
                    }
                    HStack {
                        Text("Costo total ($)")
                        Spacer()
                        TextField("0", text: $totalPriceText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .fontWeight(.bold)
                            .foregroundStyle(HimaTheme.safeGreen)
                            .focused($focusedField, equals: .total)
                            .onChange(of: totalPriceText) { _, _ in
                                if focusedField == .total {
                                    recalculateLitersFromTotal()
                                }
                            }
                    }
                    HStack {
                        Text("Litros cargados (auto)")
                        Spacer()
                        TextField("12.5", text: $litersText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .liters)
                            .onChange(of: litersText) { _, _ in
                                if focusedField == .liters {
                                    recalculateTotalFromLiters()
                                }
                            }
                    }
                    Toggle("Tanque lleno (Full Tank)", isOn: $isFullTank)
                        .tint(HimaTheme.safeGreen)
                    Text("Activado para calcular el rendimiento real (km/L) entre cargas llenas. Si es parcial, sus litros se suman en la próxima carga llena.")
                        .font(.caption2)
                        .foregroundStyle(HimaTheme.textSecondary)
                }
                .listRowBackground(HimaTheme.bgCard)
            }
            .scrollContentBackground(.hidden)
            .background(HimaTheme.bgPrimary)
            .navigationTitle("Carga de Nafta")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        let odo = parseNumber(odoText) ?? defaultOdo
                        guard odo.isFinite, odo >= 0,
                              let liters = parseNumber(litersText), liters.isFinite, liters > 0 else { return }
                        let parsedPrice = parseNumber(pricePerLiterText)
                        let unitPrice = (parsedPrice?.isFinite == true && (parsedPrice ?? 0) > 0) ? (parsedPrice ?? 0) : currentFuelPricePerLiter
                        let parsedTotal = parseNumber(totalPriceText)
                        let total = (parsedTotal?.isFinite == true && (parsedTotal ?? 0) >= 0) ? (parsedTotal ?? 0) : (liters * unitPrice)

                        if unitPrice > 0 {
                            currentFuelPricePerLiter = unitPrice
                        }
                        modelContext.insert(
                            FuelLogEntry(
                                odometerKm: odo,
                                liters: liters,
                                priceTotal: total,
                                pricePerLiter: unitPrice,
                                stationName: station.trimmingCharacters(in: .whitespaces).isEmpty ? "ANCAP" : station,
                                isFullTank: isFullTank
                            )
                        )
                        if odo > appState.motorcycleOdometerKm {
                            appState.motorcycleOdometerKm = odo
                        }
                        try? modelContext.save()
                        appState.showToast(String(format: "Carga %@: %.2f L • $%.0f", isFullTank ? "llena" : "parcial", liters, total))
                        dismiss()
                    }
                    .foregroundStyle(HimaTheme.amber)
                    .fontWeight(.bold)
                    .disabled(!canSave)
                }
            }
            .onAppear {
                odoText = "\(Int(defaultOdo.rounded()))"
                pricePerLiterText = String(format: "%.1f", currentFuelPricePerLiter)
                recalculateTotalFromLiters()
            }
        }
    }

    private func parseNumber(_ raw: String) -> Double? {
        Double(raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
    }

    private func recalculateTotalFromLiters() {
        lastEditedAnchor = .liters
        guard let liters = parseNumber(litersText), let unitPrice = parseNumber(pricePerLiterText), liters > 0, unitPrice > 0 else { return }
        totalPriceText = String(format: "%.0f", liters * unitPrice)
    }

    private func recalculateLitersFromTotal() {
        lastEditedAnchor = .total
        guard let total = parseNumber(totalPriceText), let unitPrice = parseNumber(pricePerLiterText), total > 0, unitPrice > 0 else { return }
        litersText = String(format: "%.2f", total / unitPrice)
    }

    private func recalculateForPriceChange() {
        if lastEditedAnchor == .total {
            recalculateLitersFromTotal()
        } else {
            recalculateTotalFromLiters()
        }
    }
}

private struct EditFuelSheet: View {
    enum FuelField {
        case odo, price, total, liters
    }

    @Bindable var entry: FuelLogEntry
    @Binding var currentFuelPricePerLiter: Double
    @EnvironmentObject private var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var date = Date()
    @State private var odoText = ""
    @State private var pricePerLiterText = ""
    @State private var litersText = ""
    @State private var totalPriceText = ""
    @State private var station = "ANCAP Super 95"
    @State private var isFullTank = true
    @State private var lastEditedAnchor: FuelField = .liters
    @State private var showDeleteConfirm = false
    @FocusState private var focusedField: FuelField?

    private let stationPresets = ["ANCAP 95", "ANCAP 97", "AXION", "DISA"]

    private var canSave: Bool {
        guard let liters = parseNumber(litersText), liters.isFinite, liters > 0 else { return false }
        guard let odo = parseNumber(odoText), odo.isFinite, odo >= 0 else { return false }
        return true
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Estación / Fecha") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(stationPresets, id: \.self) { preset in
                                Button(preset) {
                                    station = preset == "ANCAP 95" ? "ANCAP Super 95" : (preset == "ANCAP 97" ? "ANCAP Premium 97" : preset)
                                }
                                .font(.caption.bold())
                                .foregroundStyle(station.contains(preset.components(separatedBy: " ").last ?? preset) ? .black : .white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(station.contains(preset.components(separatedBy: " ").last ?? preset) ? HimaTheme.amber : HimaTheme.bgElevated)
                                .clipShape(Capsule())
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    TextField("Estación", text: $station)
                    DatePicker("Fecha", selection: $date, displayedComponents: [.date, .hourAndMinute])
                }
                .listRowBackground(HimaTheme.bgCard)

                Section("Datos de la carga") {
                    HStack {
                        Text("Odómetro (km)")
                        Spacer()
                        TextField("0", text: $odoText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .odo)
                    }
                    HStack {
                        Text("Precio ($/L)")
                        Spacer()
                        TextField("78.5", text: $pricePerLiterText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(HimaTheme.amber)
                            .focused($focusedField, equals: .price)
                            .onChange(of: pricePerLiterText) { _, _ in
                                if focusedField == .price {
                                    recalculateForPriceChange()
                                }
                            }
                    }
                    HStack {
                        Text("Costo total ($)")
                        Spacer()
                        TextField("0", text: $totalPriceText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .fontWeight(.bold)
                            .foregroundStyle(HimaTheme.safeGreen)
                            .focused($focusedField, equals: .total)
                            .onChange(of: totalPriceText) { _, _ in
                                if focusedField == .total {
                                    recalculateLitersFromTotal()
                                }
                            }
                    }
                    HStack {
                        Text("Litros cargados (auto)")
                        Spacer()
                        TextField("0", text: $litersText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .liters)
                            .onChange(of: litersText) { _, _ in
                                if focusedField == .liters {
                                    recalculateTotalFromLiters()
                                }
                            }
                    }
                    Toggle("Tanque lleno (Full Tank)", isOn: $isFullTank)
                        .tint(HimaTheme.safeGreen)
                }
                .listRowBackground(HimaTheme.bgCard)

                Section {
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label("Eliminar esta carga", systemImage: "trash.fill")
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
                .listRowBackground(HimaTheme.bgCard)
            }
            .scrollContentBackground(.hidden)
            .background(HimaTheme.bgPrimary)
            .navigationTitle("Editar Carga")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        saveChanges()
                    }
                    .foregroundStyle(HimaTheme.amber)
                    .fontWeight(.bold)
                    .disabled(!canSave)
                }
            }
            .confirmationDialog("¿Eliminar esta carga de combustible?", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("Eliminar", role: .destructive) {
                    modelContext.delete(entry)
                    try? modelContext.save()
                    appState.showToast("Carga eliminada")
                    dismiss()
                }
                Button("Cancelar", role: .cancel) {}
            }
            .onAppear {
                date = entry.date
                odoText = "\(Int(entry.odometerKm.rounded()))"
                let unitPrice = entry.effectivePricePerLiter > 0 ? entry.effectivePricePerLiter : currentFuelPricePerLiter
                pricePerLiterText = String(format: "%.1f", unitPrice)
                litersText = String(format: "%.2f", entry.liters)
                totalPriceText = String(format: "%.0f", entry.priceTotal)
                station = entry.stationName
                isFullTank = entry.isFullTank
            }
        }
    }

    private func saveChanges() {
        guard let odo = parseNumber(odoText), odo.isFinite, odo >= 0,
              let liters = parseNumber(litersText), liters.isFinite, liters > 0 else { return }
        let parsedPrice = parseNumber(pricePerLiterText)
        let unitPrice = (parsedPrice?.isFinite == true && (parsedPrice ?? 0) > 0) ? (parsedPrice ?? 0) : currentFuelPricePerLiter
        let parsedTotal = parseNumber(totalPriceText)
        let total = (parsedTotal?.isFinite == true && (parsedTotal ?? 0) >= 0) ? (parsedTotal ?? 0) : (liters * unitPrice)

        entry.date = date
        entry.odometerKm = odo
        entry.liters = liters
        entry.pricePerLiter = unitPrice
        entry.priceTotal = total
        let cleanStation = station.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.stationName = cleanStation.isEmpty ? "ANCAP" : cleanStation
        entry.isFullTank = isFullTank
        if odo > appState.motorcycleOdometerKm {
            appState.motorcycleOdometerKm = odo
        }
        try? modelContext.save()
        appState.showToast("Carga actualizada")
        dismiss()
    }

    private func parseNumber(_ raw: String) -> Double? {
        Double(raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
    }

    private func recalculateTotalFromLiters() {
        lastEditedAnchor = .liters
        guard let liters = parseNumber(litersText), let unitPrice = parseNumber(pricePerLiterText), liters > 0, unitPrice > 0 else { return }
        totalPriceText = String(format: "%.0f", liters * unitPrice)
    }

    private func recalculateLitersFromTotal() {
        lastEditedAnchor = .total
        guard let total = parseNumber(totalPriceText), let unitPrice = parseNumber(pricePerLiterText), total > 0, unitPrice > 0 else { return }
        litersText = String(format: "%.2f", total / unitPrice)
    }

    private func recalculateForPriceChange() {
        if lastEditedAnchor == .total {
            recalculateLitersFromTotal()
        } else {
            recalculateTotalFromLiters()
        }
    }
}
