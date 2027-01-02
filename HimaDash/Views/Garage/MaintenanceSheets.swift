import SwiftUI
import SwiftData
import PhotosUI
import PDFKit
import MapKit
import UniformTypeIdentifiers

struct EditMaintenanceItemSheet: View {
    enum ControlMode: String, CaseIterable, Identifiable {
        case byKm = "Por km"
        case byDate = "Por fecha"
        case both = "Ambos"
        var id: String { rawValue }
    }

    @EnvironmentObject private var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    let existingItem: MaintenanceItem?

    @State private var title: String = ""
    @State private var category: MaintenanceCategory = .service
    @State private var controlMode: ControlMode = .byKm
    @State private var intervalKmText: String = "5000"
    @State private var intervalMonthsText: String = "0"
    @State private var hasDueDate: Bool = false
    @State private var dueDate: Date = Calendar.current.date(byAdding: .month, value: 6, to: Date()) ?? Date()
    @State private var lastDoneKmText: String = ""
    @State private var reminderLeadKmText: String = "200"
    @State private var reminderLeadDaysText: String = "15"
    @State private var notes: String = ""
    @State private var showDeleteConfirm = false

    private let kmPresets: [Int] = [500, 600, 1000, 3000, 5000, 10000]
    private let monthPresets: [Int] = [0, 3, 6, 12]

    private var canSave: Bool {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if controlMode == .byKm || controlMode == .both {
            guard let km = parseDouble(intervalKmText), km > 0 else { return false }
        }
        return true
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Datos del mantenimiento") {
                    TextField("Ej: Lubricar cadena, Aceite, Filtro de aire…", text: $title)
                    Picker("Categoría", selection: $category) {
                        ForEach(MaintenanceCategory.allCases) { cat in
                            Label(cat.displayName, systemImage: cat.systemImage).tag(cat)
                        }
                    }
                    Picker("Tipo de control", selection: $controlMode) {
                        ForEach(ControlMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .listRowBackground(HimaTheme.bgCard)

                if controlMode == .byKm || controlMode == .both {
                    Section("Período por kilómetros") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(kmPresets, id: \.self) { preset in
                                    let selected = Int((parseDouble(intervalKmText) ?? -1).rounded()) == preset
                                    Button("\(preset) km") {
                                        intervalKmText = "\(preset)"
                                    }
                                    .font(.caption.bold())
                                    .foregroundStyle(selected ? .black : .white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(selected ? HimaTheme.amber : HimaTheme.bgElevated)
                                    .clipShape(Capsule())
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 2)
                        }

                        HStack {
                            Text("Cada cuántos km")
                            Spacer()
                            TextField("5000", text: $intervalKmText)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .foregroundStyle(HimaTheme.amber)
                        }

                        HStack {
                            Text("Último realizado (km)")
                            Spacer()
                            TextField("Sin registro", text: $lastDoneKmText)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                        }

                        HStack {
                            Text("Avisar antes (km)")
                            Spacer()
                            TextField("200", text: $reminderLeadKmText)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    .listRowBackground(HimaTheme.bgCard)
                }

                if controlMode == .byDate || controlMode == .both {
                    Section("Período por fecha / vencimiento") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(monthPresets, id: \.self) { months in
                                    let selected = (Int(intervalMonthsText) ?? -1) == months
                                    Button(months == 0 ? "Sin repetir" : "\(months) meses") {
                                        intervalMonthsText = "\(months)"
                                        if months > 0 && !hasDueDate {
                                            hasDueDate = true
                                            dueDate = Calendar.current.date(byAdding: .month, value: months, to: Date()) ?? Date()
                                        }
                                    }
                                    .font(.caption.bold())
                                    .foregroundStyle(selected ? .black : .white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(selected ? HimaTheme.routeCyan : HimaTheme.bgElevated)
                                    .clipShape(Capsule())
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 2)
                        }

                        HStack {
                            Text("Repetir cada (meses)")
                            Spacer()
                            TextField("0", text: $intervalMonthsText)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .foregroundStyle(HimaTheme.routeCyan)
                        }

                        Toggle("Fecha de próximo vencimiento", isOn: $hasDueDate)
                            .tint(HimaTheme.amber)

                        if hasDueDate {
                            DatePicker("Vence el", selection: $dueDate, displayedComponents: .date)
                        }

                        HStack {
                            Text("Avisar antes (días)")
                            Spacer()
                            TextField("15", text: $reminderLeadDaysText)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    .listRowBackground(HimaTheme.bgCard)
                }

                Section("Notas") {
                    TextField("Ej: Aceite 10W-40 semisintético, par de apriete…", text: $notes, axis: .vertical)
                        .lineLimit(2...4)
                }
                .listRowBackground(HimaTheme.bgCard)

                if existingItem != nil {
                    Section {
                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Label("Eliminar mantenimiento", systemImage: "trash.fill")
                                .foregroundStyle(HimaTheme.alertRed)
                        }
                    }
                    .listRowBackground(HimaTheme.bgCard)
                }
            }
            .scrollContentBackground(.hidden)
            .background(HimaTheme.bgPrimary)
            .navigationTitle(existingItem == nil ? "Nuevo Mantenimiento" : "Editar Mantenimiento")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        saveItem()
                    }
                    .fontWeight(.bold)
                    .foregroundStyle(HimaTheme.amber)
                    .disabled(!canSave)
                }
            }
            .confirmationDialog("¿Eliminar este mantenimiento?", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("Eliminar", role: .destructive) {
                    if let existingItem {
                        modelContext.delete(existingItem)
                        try? modelContext.save()
                        appState.syncMaintenanceNotifications()
                        appState.showToast("Mantenimiento eliminado")
                    }
                    dismiss()
                }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("Los trabajos ya registrados en el historial se conservarán.")
            }
            .onAppear {
                loadInitialValues()
            }
        }
    }

    private func loadInitialValues() {
        if let item = existingItem {
            title = item.title
            category = item.category
            intervalKmText = item.intervalKm > 0 ? "\(Int(item.intervalKm.rounded()))" : "0"
            intervalMonthsText = "\(max(0, item.intervalMonths))"
            lastDoneKmText = item.hasRecordedService ? "\(Int(item.lastDoneKm.rounded()))" : ""
            reminderLeadKmText = "\(Int(max(0, item.reminderLeadKm).rounded()))"
            reminderLeadDaysText = "\(max(1, item.reminderLeadDays))"
            notes = item.notes
            if let d = item.dueDate {
                hasDueDate = true
                dueDate = d
            } else {
                hasDueDate = false
            }
            if item.intervalKm > 0 && (item.dueDate != nil || item.intervalMonths > 0) {
                controlMode = .both
            } else if item.intervalKm > 0 {
                controlMode = .byKm
            } else {
                controlMode = .byDate
            }
        } else {
            lastDoneKmText = ""
            intervalKmText = "1000"
            intervalMonthsText = "0"
            reminderLeadKmText = "200"
            reminderLeadDaysText = "15"
            hasDueDate = false
            controlMode = .byKm
        }
    }

    private func saveItem() {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return }

        let resolvedIntervalKm: Double = (controlMode == .byKm || controlMode == .both)
            ? max(0, parseDouble(intervalKmText) ?? 0)
            : 0
        let resolvedIntervalMonths: Int = (controlMode == .byDate || controlMode == .both)
            ? max(0, Int(intervalMonthsText.trimmingCharacters(in: .whitespaces)) ?? 0)
            : 0
        let resolvedDueDate: Date? = (controlMode == .byDate || controlMode == .both) && hasDueDate
            ? dueDate
            : nil
        let trimmedLastDone = lastDoneKmText.trimmingCharacters(in: .whitespacesAndNewlines)
        let enteredLastDone = trimmedLastDone.isEmpty ? nil : parseDouble(trimmedLastDone).map { max(0, $0) }
        let resolvedLastDoneKm = enteredLastDone ?? (existingItem?.hasRecordedService == true ? (existingItem?.lastDoneKm ?? 0) : 0)
        let resolvedHasRecorded = (enteredLastDone != nil) || (resolvedDueDate != nil) || (existingItem?.hasRecordedService ?? false)
        let resolvedLeadKm = max(0, parseDouble(reminderLeadKmText) ?? 200)
        let resolvedLeadDays = max(1, Int(reminderLeadDaysText.trimmingCharacters(in: .whitespaces)) ?? 15)
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)

        if let item = existingItem {
            item.title = trimmedTitle
            item.category = category
            item.intervalKm = resolvedIntervalKm
            item.intervalMonths = resolvedIntervalMonths
            item.reminderLeadKm = resolvedLeadKm
            item.reminderLeadDays = resolvedLeadDays
            item.lastDoneKm = resolvedLastDoneKm
            item.hasRecordedService = resolvedHasRecorded
            item.dueDate = resolvedDueDate
            item.notes = trimmedNotes
            try? modelContext.save()
            appState.syncMaintenanceNotifications()
            appState.showToast("'\(trimmedTitle)' actualizado")
        } else {
            let newItem = MaintenanceItem(
                title: trimmedTitle,
                category: category,
                intervalKm: resolvedIntervalKm,
                intervalMonths: resolvedIntervalMonths,
                reminderLeadKm: resolvedLeadKm,
                reminderLeadDays: resolvedLeadDays,
                lastDoneKm: resolvedLastDoneKm,
                dueDate: resolvedDueDate,
                notes: trimmedNotes,
                hasRecordedService: resolvedHasRecorded
            )
            modelContext.insert(newItem)
            try? modelContext.save()
            appState.syncMaintenanceNotifications()
            appState.showToast("'\(trimmedTitle)' agregado")
        }
        dismiss()
    }

    private func parseDouble(_ raw: String) -> Double? {
        let val = Double(raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
        guard let val, val.isFinite else { return nil }
        return val
    }
}

enum MaintenanceRecordSync {
    @MainActor
    static func syncParentItem(for itemID: UUID, in modelContext: ModelContext) {
        let items = (try? modelContext.fetch(FetchDescriptor<MaintenanceItem>())) ?? []
        guard let item = items.first(where: { $0.id == itemID }) else { return }
        let allRecords = (try? modelContext.fetch(FetchDescriptor<MaintenanceRecord>())) ?? []
        let related = allRecords
            .filter { $0.maintenanceItemID == itemID }
            .sorted {
                if $0.performedAt == $1.performedAt {
                    return $0.odometerKm < $1.odometerKm
                }
                return $0.performedAt < $1.performedAt
            }

        if let latest = related.last {
            item.hasRecordedService = true
            item.lastDoneKm = latest.odometerKm
            item.lastDoneDate = latest.performedAt
            if item.intervalMonths > 0 {
                item.dueDate = Calendar.current.date(byAdding: .month, value: item.intervalMonths, to: latest.performedAt)
            }
        } else {
            item.hasRecordedService = false
            item.lastDoneKm = 0
            if item.intervalMonths > 0 && item.intervalKm == 0 {
                item.dueDate = nil
            }
        }
    }
}

struct LogMaintenanceSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    let item: MaintenanceItem

    @State private var performedAt: Date = Date()
    @State private var odoText: String = ""
    @State private var costText: String = ""
    @State private var workshopName: String = ""
    @State private var notes: String = ""

    private let workshopPresets = ["Taller propio", "Service RE", "Lubricentro", "Gomería"]

    private var canSave: Bool {
        guard let odo = parseDouble(odoText), odo >= 0 else { return false }
        return true
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Trabajo realizado") {
                    HStack(spacing: 10) {
                        Image(systemName: item.category.systemImage)
                            .foregroundStyle(HimaTheme.amber)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.headline.bold())
                                .foregroundStyle(.white)
                            if item.intervalKm > 0 {
                                Text("Período: cada \(Int(item.intervalKm.rounded())) km")
                                    .font(.caption)
                                    .foregroundStyle(HimaTheme.textSecondary)
                            }
                        }
                    }
                    DatePicker("Fecha", selection: $performedAt, displayedComponents: .date)
                    HStack {
                        Text("Odómetro (km)")
                        Spacer()
                        TextField("0", text: $odoText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(HimaTheme.amber)
                    }
                }
                .listRowBackground(HimaTheme.bgCard)

                Section("Costo y Taller (opcional)") {
                    HStack {
                        Text("Costo ($ UY)")
                        Spacer()
                        TextField("0", text: $costText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(HimaTheme.safeGreen)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(workshopPresets, id: \.self) { preset in
                                let active = workshopName == preset
                                Button(preset) {
                                    workshopName = preset
                                }
                                .font(.caption.bold())
                                .foregroundStyle(active ? .black : .white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(active ? HimaTheme.amber : HimaTheme.bgElevated)
                                .clipShape(Capsule())
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    TextField("Taller / Lugar", text: $workshopName)
                }
                .listRowBackground(HimaTheme.bgCard)

                Section("Notas del trabajo") {
                    TextField("Ej: Motul 5100 10W-40, filtro original, tensión ok…", text: $notes, axis: .vertical)
                        .lineLimit(2...5)
                }
                .listRowBackground(HimaTheme.bgCard)
            }
            .scrollContentBackground(.hidden)
            .background(HimaTheme.bgPrimary)
            .navigationTitle("Registrar Trabajo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        saveRecord()
                    }
                    .fontWeight(.bold)
                    .foregroundStyle(HimaTheme.safeGreen)
                    .disabled(!canSave)
                }
            }
            .onAppear {
                odoText = "\(Int(appState.motorcycleOdometerKm.rounded()))"
            }
        }
    }

    private func saveRecord() {
        guard let odo = parseDouble(odoText), odo >= 0 else { return }
        let cost = max(0, parseDouble(costText) ?? 0)
        let record = MaintenanceRecord(
            maintenanceItemID: item.id,
            itemTitle: item.title,
            category: item.category,
            performedAt: performedAt,
            odometerKm: odo,
            cost: cost,
            workshopName: workshopName.trimmingCharacters(in: .whitespacesAndNewlines),
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        let wasRecorded = item.hasRecordedService
        modelContext.insert(record)
        item.hasRecordedService = true

        // Do not regress lastDoneKm/lastDoneDate if user logs an older historical record
        if !wasRecorded || odo >= item.lastDoneKm || performedAt >= item.lastDoneDate {
            item.lastDoneKm = odo
            item.lastDoneDate = performedAt
            if item.intervalMonths > 0 {
                let baseDate = max(performedAt, item.dueDate ?? performedAt)
                item.dueDate = Calendar.current.date(byAdding: .month, value: item.intervalMonths, to: baseDate)
            } else if item.intervalKm == 0, let due = item.dueDate {
                item.dueDate = Calendar.current.date(byAdding: .year, value: 1, to: max(performedAt, due))
            }
        }

        if odo > appState.motorcycleOdometerKm {
            appState.motorcycleOdometerKm = odo
        }
        try? modelContext.save()
        MaintenanceRecordSync.syncParentItem(for: item.id, in: modelContext)
        try? modelContext.save()
        appState.syncMaintenanceNotifications()
        appState.showToast("\(item.title) registrado en historial")
        dismiss()
    }

    private func parseDouble(_ raw: String) -> Double? {
        let val = Double(raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
        guard let val, val.isFinite else { return nil }
        return val
    }
}

struct EditMaintenanceRecordSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    let record: MaintenanceRecord

    @State private var itemTitle: String = ""
    @State private var category: MaintenanceCategory = .service
    @State private var performedAt: Date = Date()
    @State private var odoText: String = ""
    @State private var costText: String = ""
    @State private var workshopName: String = ""
    @State private var notes: String = ""
    @State private var showDeleteConfirm = false

    private let workshopPresets = ["Taller propio", "Service RE", "Lubricentro", "Gomería"]

    private var canSave: Bool {
        guard !itemTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard let odo = parseDouble(odoText), odo >= 0 else { return false }
        return true
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Datos del registro") {
                    TextField("Trabajo", text: $itemTitle)
                    Picker("Categoría", selection: $category) {
                        ForEach(MaintenanceCategory.allCases) { cat in
                            Label(cat.displayName, systemImage: cat.systemImage).tag(cat)
                        }
                    }
                    DatePicker("Fecha", selection: $performedAt, displayedComponents: .date)
                    HStack {
                        Text("Odómetro (km)")
                        Spacer()
                        TextField("0", text: $odoText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(HimaTheme.amber)
                    }
                }
                .listRowBackground(HimaTheme.bgCard)

                Section("Costo y Taller (opcional)") {
                    HStack {
                        Text("Costo ($ UY)")
                        Spacer()
                        TextField("0", text: $costText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(HimaTheme.safeGreen)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(workshopPresets, id: \.self) { preset in
                                let active = workshopName == preset
                                Button(preset) {
                                    workshopName = preset
                                }
                                .font(.caption.bold())
                                .foregroundStyle(active ? .black : .white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(active ? HimaTheme.amber : HimaTheme.bgElevated)
                                .clipShape(Capsule())
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    TextField("Taller / Lugar", text: $workshopName)
                }
                .listRowBackground(HimaTheme.bgCard)

                Section("Notas") {
                    TextField("Detalle del trabajo…", text: $notes, axis: .vertical)
                        .lineLimit(2...5)
                }
                .listRowBackground(HimaTheme.bgCard)

                Section {
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label("Eliminar registro", systemImage: "trash.fill")
                            .foregroundStyle(HimaTheme.alertRed)
                    }
                }
                .listRowBackground(HimaTheme.bgCard)
            }
            .scrollContentBackground(.hidden)
            .background(HimaTheme.bgPrimary)
            .navigationTitle("Editar Registro")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        saveChanges()
                    }
                    .fontWeight(.bold)
                    .foregroundStyle(HimaTheme.amber)
                    .disabled(!canSave)
                }
            }
            .confirmationDialog("¿Eliminar este registro?", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("Eliminar", role: .destructive) {
                    let parentID = record.maintenanceItemID
                    modelContext.delete(record)
                    try? modelContext.save()
                    MaintenanceRecordSync.syncParentItem(for: parentID, in: modelContext)
                    try? modelContext.save()
                    appState.syncMaintenanceNotifications()
                    appState.showToast("Registro eliminado")
                    dismiss()
                }
                Button("Cancelar", role: .cancel) {}
            }
            .onAppear {
                itemTitle = record.itemTitle
                category = record.category
                performedAt = record.performedAt
                odoText = "\(Int(record.odometerKm.rounded()))"
                costText = record.cost > 0 ? String(format: "%.0f", record.cost) : ""
                workshopName = record.workshopName
                notes = record.notes
            }
        }
    }

    private func saveChanges() {
        let cleanTitle = itemTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, let odo = parseDouble(odoText), odo >= 0 else { return }
        record.itemTitle = cleanTitle
        record.category = category
        record.performedAt = performedAt
        record.odometerKm = odo
        record.cost = max(0, parseDouble(costText) ?? 0)
        record.workshopName = workshopName.trimmingCharacters(in: .whitespacesAndNewlines)
        record.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)

        try? modelContext.save()
        MaintenanceRecordSync.syncParentItem(for: record.maintenanceItemID, in: modelContext)
        if odo > appState.motorcycleOdometerKm {
            appState.motorcycleOdometerKm = odo
        }
        try? modelContext.save()
        appState.syncMaintenanceNotifications()
        appState.showToast("Registro actualizado")
        dismiss()
    }

    private func parseDouble(_ raw: String) -> Double? {
        let val = Double(raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
        guard let val, val.isFinite else { return nil }
        return val
    }
}

struct MaintenanceHistorySheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \MaintenanceRecord.performedAt, order: .reverse) private var records: [MaintenanceRecord]

    var initialItemID: UUID? = nil

    @State private var selectedCategory: MaintenanceCategory? = nil
    @State private var filterItemID: UUID? = nil
    @State private var editingRecord: MaintenanceRecord? = nil

    private var filteredRecords: [MaintenanceRecord] {
        records.filter { rec in
            if let filterItemID, rec.maintenanceItemID != filterItemID { return false }
            if let selectedCategory, rec.category != selectedCategory { return false }
            return true
        }
    }

    private var totalSpent: Double {
        filteredRecords.reduce(0) { $0 + max(0, $1.cost) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                HimaTheme.bgPrimary.ignoresSafeArea()

                VStack(spacing: 12) {
                    // Summary + filter chips
                    VStack(spacing: 10) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(filteredRecords.count) trabajos")
                                    .font(.headline.bold())
                                    .foregroundStyle(.white)
                                Text(selectedCategory?.displayName ?? (filterItemID != nil ? "Filtrado por ítem" : "Todas las categorías"))
                                    .font(.caption)
                                    .foregroundStyle(HimaTheme.textSecondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(String(format: "$%.0f", totalSpent))
                                    .font(.title3.bold())
                                    .foregroundStyle(HimaTheme.amber)
                                Text("Total invertido")
                                    .font(.caption2)
                                    .foregroundStyle(HimaTheme.textSecondary)
                            }
                        }
                        .padding(14)
                        .himaCard(cornerRadius: 16)
                        .padding(.horizontal)

                        if filterItemID != nil {
                            HStack {
                                Button {
                                    filterItemID = nil
                                } label: {
                                    Label("Mostrando un mantenimiento • Ver todos", systemImage: "xmark.circle.fill")
                                        .font(.caption.bold())
                                        .foregroundStyle(HimaTheme.routeCyan)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(HimaTheme.bgElevated)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                Spacer()
                            }
                            .padding(.horizontal)
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                filterChip(title: "Todos", active: selectedCategory == nil) {
                                    selectedCategory = nil
                                }
                                ForEach(MaintenanceCategory.allCases) { cat in
                                    filterChip(title: cat.displayName, active: selectedCategory == cat) {
                                        selectedCategory = cat
                                    }
                                }
                            }
                            .padding(.horizontal)
                        }
                    }

                    if filteredRecords.isEmpty {
                        Spacer()
                        VStack(spacing: 10) {
                            Image(systemName: "wrench.and.screwdriver")
                                .font(.system(size: 40))
                                .foregroundStyle(HimaTheme.textSecondary)
                            Text("Sin registros todavía")
                                .font(.headline.bold())
                                .foregroundStyle(.white)
                            Text("Tocá 'Registrar' en cualquier mantenimiento para guardar fecha, km, costo y notas.")
                                .font(.caption)
                                .foregroundStyle(HimaTheme.textSecondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 36)
                        }
                        Spacer()
                    } else {
                        List {
                            ForEach(filteredRecords) { record in
                                Button {
                                    editingRecord = record
                                } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack(alignment: .top) {
                                            Image(systemName: record.category.systemImage)
                                                .foregroundStyle(HimaTheme.amber)
                                                .frame(width: 22)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(record.itemTitle)
                                                    .font(.subheadline.bold())
                                                    .foregroundStyle(.white)
                                                HStack(spacing: 6) {
                                                    Text(record.performedAt, style: .date)
                                                    Text("•")
                                                    Text("\(Int(record.odometerKm.rounded())) km")
                                                }
                                                .font(.caption2)
                                                .foregroundStyle(HimaTheme.textSecondary)
                                            }
                                            Spacer()
                                            HStack(spacing: 8) {
                                                if record.cost > 0 {
                                                    Text(String(format: "$%.0f", record.cost))
                                                        .font(.subheadline.bold())
                                                        .foregroundStyle(HimaTheme.safeGreen)
                                                }
                                                Image(systemName: "pencil.circle.fill")
                                                    .font(.title3)
                                                    .foregroundStyle(HimaTheme.amber)
                                            }
                                        }
                                        if !record.workshopName.isEmpty {
                                            Label(record.workshopName, systemImage: "building.2.fill")
                                                .font(.caption2.bold())
                                                .foregroundStyle(HimaTheme.routeCyan)
                                        }
                                        if !record.notes.isEmpty {
                                            Text(record.notes)
                                                .font(.caption)
                                                .foregroundStyle(HimaTheme.textSecondary)
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                                .buttonStyle(.plain)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        deleteRecord(record)
                                    } label: {
                                        Label("Eliminar", systemImage: "trash")
                                    }
                                    Button {
                                        editingRecord = record
                                    } label: {
                                        Label("Editar", systemImage: "pencil")
                                    }
                                    .tint(HimaTheme.amber)
                                }
                                .listRowBackground(HimaTheme.bgCard)
                            }
                            .onDelete { offsets in
                                let toDelete = offsets.map { filteredRecords[$0] }
                                let parentIDs = Set(toDelete.map(\.maintenanceItemID))
                                for rec in toDelete {
                                    modelContext.delete(rec)
                                }
                                try? modelContext.save()
                                for id in parentIDs {
                                    MaintenanceRecordSync.syncParentItem(for: id, in: modelContext)
                                }
                                try? modelContext.save()
                                appState.syncMaintenanceNotifications()
                            }
                        }
                        .scrollContentBackground(.hidden)
                    }
                }
                .padding(.top, 10)
            }
            .navigationTitle("Historial de Mantenimiento")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Cerrar") { dismiss() }
                        .foregroundStyle(HimaTheme.amber)
                }
            }
            .sheet(item: $editingRecord) { rec in
                EditMaintenanceRecordSheet(record: rec)
            }
            .onAppear {
                filterItemID = initialItemID
            }
        }
    }

    private func deleteRecord(_ rec: MaintenanceRecord) {
        let parentID = rec.maintenanceItemID
        modelContext.delete(rec)
        try? modelContext.save()
        MaintenanceRecordSync.syncParentItem(for: parentID, in: modelContext)
        try? modelContext.save()
        appState.syncMaintenanceNotifications()
        appState.showToast("Registro eliminado")
    }

    private func filterChip(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.caption.bold())
            .foregroundStyle(active ? .black : .white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(active ? HimaTheme.amber : HimaTheme.bgElevated)
            .clipShape(Capsule())
    }
}

struct ParkedBikeDetailSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var note = ""
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showClearConfirm = false

    private var parked: ParkedBikeLocation? {
        appState.parkedBikeLocation
    }

    var body: some View {
        NavigationStack {
            Form {
                if let parked {
                    Section("Ubicación guardada") {
                        Map(initialPosition: .region(MKCoordinateRegion(
                            center: parked.coordinate,
                            latitudinalMeters: 450,
                            longitudinalMeters: 450
                        ))) {
                            Marker("Moto estacionada", coordinate: parked.coordinate)
                                .tint(HimaTheme.safeGreen)
                        }
                        .frame(height: 190)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .listRowInsets(EdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6))

                        HStack {
                            Text("Guardado")
                                .foregroundStyle(HimaTheme.textSecondary)
                            Spacer()
                            Text(parked.savedAt, style: .date)
                            Text(parked.savedAt, style: .time)
                        }
                        .font(.caption)

                        Text(String(format: "%.5f, %.5f", parked.latitude, parked.longitude))
                            .font(.caption.monospaced())
                            .foregroundStyle(HimaTheme.textSecondary)

                        Button {
                            let origin = appState.locationEngine.currentLocation?.coordinate
                            let cams = appState.allCamerasSnapshot()
                            appState.selectedTab = 0
                            dismiss()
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
                            Label("Cómo llegar a la moto", systemImage: "location.north.fill")
                                .fontWeight(.bold)
                                .foregroundStyle(HimaTheme.safeGreen)
                        }
                    }
                    .listRowBackground(HimaTheme.bgCard)

                    Section("Nota / Referencia") {
                        TextField("Ej: Subsuelo -1 columna B4, frente a café…", text: $note, axis: .vertical)
                            .lineLimit(2...4)
                        Button("Guardar nota") {
                            appState.saveParkedBike(
                                coordinate: parked.coordinate,
                                note: note,
                                photoData: nil,
                                automatic: parked.isAutomatic
                            )
                            appState.showToast("Nota actualizada")
                        }
                        .foregroundStyle(HimaTheme.amber)
                    }
                    .listRowBackground(HimaTheme.bgCard)

                    Section("Foto de referencia (opcional)") {
                        if let fileName = parked.photoFileName,
                           let data = try? Data(contentsOf: ParkedBikeLocation.photoURL(for: fileName)),
                           let img = UIImage(data: data) {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFit()
                                .frame(maxHeight: 220)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                            Label(parked.photoFileName == nil ? "Agregar foto del lugar" : "Cambiar foto", systemImage: "photo.badge.plus")
                                .foregroundStyle(HimaTheme.routeCyan)
                        }
                    }
                    .listRowBackground(HimaTheme.bgCard)

                    Section {
                        Button {
                            appState.saveParkedBike(note: note, automatic: false)
                            appState.showToast("Actualizado a tu ubicación actual")
                        } label: {
                            Label("Actualizar a mi ubicación actual", systemImage: "scope")
                                .foregroundStyle(HimaTheme.amber)
                        }
                        Button(role: .destructive) {
                            showClearConfirm = true
                        } label: {
                            Label("Borrar pin de estacionamiento", systemImage: "trash")
                        }
                    }
                    .listRowBackground(HimaTheme.bgCard)
                } else {
                    Text("No hay ubicación guardada todavía.")
                        .foregroundStyle(HimaTheme.textSecondary)
                        .listRowBackground(HimaTheme.bgCard)
                }
            }
            .scrollContentBackground(.hidden)
            .background(HimaTheme.bgPrimary)
            .navigationTitle("Moto Estacionada")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Listo") { dismiss() }
                        .foregroundStyle(HimaTheme.amber)
                }
            }
            .onAppear {
                note = parked?.note ?? ""
            }
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem, let current = parked else { return }
                Task {
                    if let raw = try? await newItem.loadTransferable(type: Data.self) {
                        let compressed: Data
                        if let uiImg = UIImage(data: raw), let jpg = uiImg.jpegData(compressionQuality: 0.72) {
                            compressed = jpg
                        } else {
                            compressed = raw
                        }
                        appState.saveParkedBike(
                            coordinate: current.coordinate,
                            note: note,
                            photoData: compressed,
                            automatic: current.isAutomatic
                        )
                        appState.showToast("Foto guardada offline")
                    }
                }
            }
            .confirmationDialog("¿Borrar el pin de estacionamiento?", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("Borrar", role: .destructive) {
                    appState.clearParkedBike()
                    dismiss()
                }
                Button("Cancelar", role: .cancel) {}
            }
        }
    }
}

struct AddBikeDocumentSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var kind: BikeDocumentKind = .soa
    @State private var notes = ""
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var pickedData: Data?
    @State private var pickedIsPDF = false
    @State private var showFileImporter = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Datos del documento") {
                    Picker("Tipo", selection: $kind) {
                        ForEach(BikeDocumentKind.allCases) { k in
                            Label(k.displayName, systemImage: k.systemImage).tag(k)
                        }
                    }
                    TextField("Título (opcional, ej: SOA BSE 2027)", text: $title)
                    TextField("Notas / Vencimiento (opcional)", text: $notes)
                }
                .listRowBackground(HimaTheme.bgCard)

                Section("Archivo offline") {
                    PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                        Label("Elegir foto de galería", systemImage: "photo.on.rectangle")
                            .foregroundStyle(HimaTheme.amber)
                    }
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("Importar PDF o imagen (Archivos)", systemImage: "doc.badge.plus")
                            .foregroundStyle(HimaTheme.routeCyan)
                    }

                    if let data = pickedData {
                        HStack(spacing: 8) {
                            Image(systemName: pickedIsPDF ? "doc.richtext.fill" : "photo.fill")
                                .foregroundStyle(HimaTheme.safeGreen)
                            Text(pickedIsPDF ? "PDF cargado (\(data.count / 1024) KB)" : "Imagen cargada (\(data.count / 1024) KB)")
                                .font(.caption.bold())
                                .foregroundStyle(HimaTheme.safeGreen)
                        }
                    }
                }
                .listRowBackground(HimaTheme.bgCard)
            }
            .scrollContentBackground(.hidden)
            .background(HimaTheme.bgPrimary)
            .navigationTitle("Agregar Documento")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        guard let data = pickedData else { return }
                        if appState.documentVault.addDocument(title: title, kind: kind, data: data, isPDF: pickedIsPDF, notes: notes) {
                            appState.showToast("Documento guardado offline")
                            dismiss()
                        } else {
                            appState.showToast("No se pudo guardar el documento")
                        }
                    }
                    .fontWeight(.bold)
                    .foregroundStyle(HimaTheme.amber)
                    .disabled(pickedData == nil)
                }
            }
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    if let raw = try? await newItem.loadTransferable(type: Data.self) {
                        if let uiImg = UIImage(data: raw), let jpg = uiImg.jpegData(compressionQuality: 0.78) {
                            pickedData = jpg
                        } else {
                            pickedData = raw
                        }
                        pickedIsPDF = false
                    }
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.pdf, .image],
                allowsMultipleSelection: false
            ) { result in
                guard case .success(let urls) = result, let url = urls.first else { return }
                let secured = url.startAccessingSecurityScopedResource()
                defer { if secured { url.stopAccessingSecurityScopedResource() } }
                guard let raw = try? Data(contentsOf: url), !raw.isEmpty else {
                    appState.showToast("No se pudo leer el archivo")
                    return
                }
                let isPDF = url.pathExtension.lowercased() == "pdf"
                if !isPDF, let uiImg = UIImage(data: raw), let jpg = uiImg.jpegData(compressionQuality: 0.78) {
                    pickedData = jpg
                } else {
                    pickedData = raw
                }
                pickedIsPDF = isPDF
                if title.trimmingCharacters(in: .whitespaces).isEmpty {
                    title = url.deletingPathExtension().lastPathComponent
                }
            }
        }
    }
}

struct BikeDocumentViewerSheet: View {
    let document: BikeDocumentEntry
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var showDeleteConfirm = false

    private var fileURL: URL {
        appState.documentVault.fileURL(for: document)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                HimaTheme.bgPrimary.ignoresSafeArea()
                if document.isPDF {
                    PDFKitView(url: fileURL)
                } else if let data = try? Data(contentsOf: fileURL), let img = UIImage(data: data) {
                    ScrollView([.horizontal, .vertical]) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                            .padding()
                    }
                } else {
                    Text("No se pudo abrir el archivo guardado.")
                        .foregroundStyle(HimaTheme.textSecondary)
                }
            }
            .navigationTitle(document.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    ShareLink(item: fileURL) {
                        Image(systemName: "square.and.arrow.up")
                            .foregroundStyle(HimaTheme.routeCyan)
                    }
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Image(systemName: "trash")
                            .foregroundStyle(HimaTheme.alertRed)
                    }
                }
            }
            .confirmationDialog("¿Eliminar este documento offline?", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("Eliminar", role: .destructive) {
                    appState.documentVault.deleteDocument(document)
                    appState.showToast("Documento eliminado")
                    dismiss()
                }
                Button("Cancelar", role: .cancel) {}
            }
        }
    }
}

private struct PDFKitView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> PDFView {
        let pdfView = PDFView()
        pdfView.autoScales = true
        pdfView.backgroundColor = HimaTheme.uiBgPrimary
        pdfView.document = PDFDocument(url: url)
        return pdfView
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        if uiView.document?.documentURL != url {
            uiView.document = PDFDocument(url: url)
        }
    }
}
