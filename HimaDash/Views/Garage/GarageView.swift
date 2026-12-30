import SwiftUI
import SwiftData
import CoreLocation

struct GarageView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \MaintenanceItem.title) private var items: [MaintenanceItem]
    @Query(sort: \FuelLogEntry.date, order: .reverse) private var fuelLogs: [FuelLogEntry]
    @Query(sort: \FavoritePlace.createdAt) private var favorites: [FavoritePlace]

    @AppStorage("himadash.fuel.pricePerLiter") private var currentFuelPricePerLiter: Double = 78.5
    @State private var showFuelSheet = false
    @State private var showFuelPriceAlert = false
    @State private var fuelPriceDraft = ""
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
                    Section("Mantenimiento") {
                        ForEach(items) { item in
                            maintenanceRow(item)
                                .listRowBackground(HimaTheme.bgCard)
                        }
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
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("\(log.stationName) • \(String(format: "%.1f L", log.liters))")
                                        .font(.subheadline.bold())
                                        .foregroundStyle(.white)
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
                            .listRowBackground(HimaTheme.bgCard)
                        }
                        .onDelete { offsets in
                            let toDelete = offsets.map { fuelLogs[$0] }
                            for entry in toDelete {
                                modelContext.delete(entry)
                            }
                            try? modelContext.save()
                            appState.showToast("Carga eliminada")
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
                            appState.safetyService.triggerCrashAlert()
                        } label: {
                            Label("Probar alerta SOS (30 s)", systemImage: "sos")
                                .foregroundStyle(HimaTheme.alertRed)
                        }
                    }
                    .listRowBackground(HimaTheme.bgCard)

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
        let progress = item.progressFraction(currentOdo: appState.motorcycleOdometerKm)
        let rem = item.remainingKm(currentOdo: appState.motorcycleOdometerKm)
        let docColor: Color = {
            guard let due = item.dueDate else { return HimaTheme.safeGreen }
            let days = Calendar.current.dateComponents([.day], from: Date(), to: due).day ?? 999
            if due < Date() { return HimaTheme.alertRed }
            if days <= 30 { return HimaTheme.amber }
            return HimaTheme.safeGreen
        }()
        let barColor: Color = item.intervalKm > 0
            ? (progress >= 0.9 ? HimaTheme.alertRed : (progress >= 0.7 ? HimaTheme.amber : HimaTheme.safeGreen))
            : docColor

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
                    if item.intervalKm == 0, let due = item.dueDate {
                        item.dueDate = Calendar.current.date(byAdding: .year, value: 1, to: max(Date(), due))
                    }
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
                let isExpired = due < Date()
                HStack(spacing: 4) {
                    Text(isExpired ? "¡Vencido!" : "Vence:")
                    Text(due, style: .date)
                }
                .font(.caption2.bold())
                .foregroundStyle(barColor)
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
