import Foundation
import SwiftData
import SwiftUI
import CoreLocation

enum MaintenanceCategory: String, CaseIterable, Codable, Identifiable {
    case chain
    case oil
    case brakes
    case tires
    case service
    case documents

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .chain: return "Cadena"
        case .oil: return "Aceite"
        case .brakes: return "Frenos"
        case .tires: return "Cubiertas"
        case .service: return "Service"
        case .documents: return "Documentos"
        }
    }

    var systemImage: String {
        switch self {
        case .chain: return "link"
        case .oil: return "drop.fill"
        case .brakes: return "circle.circle.fill"
        case .tires: return "circle.dashed"
        case .service: return "wrench.and.screwdriver.fill"
        case .documents: return "doc.text.fill"
        }
    }
}

@Model
final class MaintenanceItem {
    var id: UUID
    var title: String
    var categoryRaw: String
    var intervalKm: Double
    var intervalMonths: Int = 0
    var reminderLeadKm: Double = 200
    var reminderLeadDays: Int = 15
    var lastDoneKm: Double
    var lastDoneDate: Date
    var dueDate: Date?
    var notes: String
    var hasRecordedService: Bool = true

    init(
        id: UUID = UUID(),
        title: String,
        category: MaintenanceCategory,
        intervalKm: Double,
        intervalMonths: Int = 0,
        reminderLeadKm: Double = 200,
        reminderLeadDays: Int = 15,
        lastDoneKm: Double,
        lastDoneDate: Date = Date(),
        dueDate: Date? = nil,
        notes: String = "",
        hasRecordedService: Bool = true
    ) {
        self.id = id
        self.title = title
        self.categoryRaw = category.rawValue
        self.intervalKm = intervalKm
        self.intervalMonths = intervalMonths
        self.reminderLeadKm = reminderLeadKm
        self.reminderLeadDays = reminderLeadDays
        self.lastDoneKm = lastDoneKm
        self.lastDoneDate = lastDoneDate
        self.dueDate = dueDate
        self.notes = notes
        self.hasRecordedService = hasRecordedService
    }

    var category: MaintenanceCategory {
        get { MaintenanceCategory(rawValue: categoryRaw) ?? .service }
        set { categoryRaw = newValue.rawValue }
    }

    func nextDueKm() -> Double? {
        guard hasRecordedService, intervalKm > 0 else { return nil }
        return lastDoneKm + intervalKm
    }

    func remainingKm(currentOdo: Double) -> Double {
        guard hasRecordedService else { return intervalKm }
        return (lastDoneKm + intervalKm) - currentOdo
    }

    func remainingDays(from now: Date = Date()) -> Int? {
        guard let dueDate else { return nil }
        let start = Calendar.current.startOfDay(for: now)
        let target = Calendar.current.startOfDay(for: dueDate)
        return Calendar.current.dateComponents([.day], from: start, to: target).day
    }

    func isOverdue(currentOdo: Double, now: Date = Date()) -> Bool {
        if hasRecordedService && intervalKm > 0 && remainingKm(currentOdo: currentOdo) <= 0 {
            return true
        }
        if let days = remainingDays(from: now), days < 0 {
            return true
        }
        return false
    }

    func isDueSoon(currentOdo: Double, now: Date = Date()) -> Bool {
        if isOverdue(currentOdo: currentOdo, now: now) { return false }
        if hasRecordedService && intervalKm > 0 && remainingKm(currentOdo: currentOdo) <= max(50, reminderLeadKm) {
            return true
        }
        if let days = remainingDays(from: now), days <= max(1, reminderLeadDays) {
            return true
        }
        return false
    }

    func progressFraction(currentOdo: Double) -> Double {
        guard hasRecordedService, intervalKm > 0 else { return 0 }
        let used = max(0, currentOdo - lastDoneKm)
        return min(1.0, used / intervalKm)
    }

    static func defaultHimalayan450Items(currentOdoKm: Double) -> [MaintenanceItem] {
        [
            MaintenanceItem(title: "Lubricar y tensar cadena", category: .chain, intervalKm: 600, reminderLeadKm: 100, lastDoneKm: 0, dueDate: nil, hasRecordedService: false),
            MaintenanceItem(title: "Cambio de aceite y filtro", category: .oil, intervalKm: 5000, reminderLeadKm: 300, lastDoneKm: 0, dueDate: nil, hasRecordedService: false),
            MaintenanceItem(title: "Presión y desgaste de cubiertas", category: .tires, intervalKm: 1000, reminderLeadKm: 150, lastDoneKm: 0, dueDate: nil, hasRecordedService: false),
            MaintenanceItem(title: "Revisión pastillas de freno", category: .brakes, intervalKm: 5000, reminderLeadKm: 300, lastDoneKm: 0, dueDate: nil, hasRecordedService: false),
            MaintenanceItem(title: "Service oficial Royal Enfield", category: .service, intervalKm: 10000, reminderLeadKm: 500, lastDoneKm: 0, dueDate: nil, hasRecordedService: false),
            MaintenanceItem(title: "Vencimiento SOA / Patente", category: .documents, intervalKm: 0, intervalMonths: 12, reminderLeadKm: 0, reminderLeadDays: 30, lastDoneKm: 0, dueDate: nil, notes: "Recordatorio anual", hasRecordedService: false)
        ]
    }
}

@Model
final class MaintenanceRecord {
    var id: UUID
    var maintenanceItemID: UUID
    var itemTitle: String
    var categoryRaw: String
    var performedAt: Date
    var odometerKm: Double
    var cost: Double = 0
    var workshopName: String = ""
    var notes: String = ""

    init(
        id: UUID = UUID(),
        maintenanceItemID: UUID,
        itemTitle: String,
        category: MaintenanceCategory,
        performedAt: Date = Date(),
        odometerKm: Double,
        cost: Double = 0,
        workshopName: String = "",
        notes: String = ""
    ) {
        self.id = id
        self.maintenanceItemID = maintenanceItemID
        self.itemTitle = itemTitle
        self.categoryRaw = category.rawValue
        self.performedAt = performedAt
        self.odometerKm = odometerKm
        self.cost = cost
        self.workshopName = workshopName
        self.notes = notes
    }

    var category: MaintenanceCategory {
        get { MaintenanceCategory(rawValue: categoryRaw) ?? .service }
        set { categoryRaw = newValue.rawValue }
    }
}

@Model
final class FuelLogEntry {
    var id: UUID
    var date: Date
    var odometerKm: Double
    var liters: Double
    var priceTotal: Double
    var pricePerLiter: Double = 0
    var stationName: String
    var isFullTank: Bool

    init(
        id: UUID = UUID(),
        date: Date = Date(),
        odometerKm: Double,
        liters: Double,
        priceTotal: Double = 0,
        pricePerLiter: Double = 0,
        stationName: String = "ANCAP",
        isFullTank: Bool = true
    ) {
        self.id = id
        self.date = date
        self.odometerKm = odometerKm
        self.liters = liters
        let resolvedTotal: Double
        if priceTotal > 0 {
            resolvedTotal = priceTotal
        } else if pricePerLiter > 0 && liters > 0 {
            resolvedTotal = liters * pricePerLiter
        } else {
            resolvedTotal = 0
        }

        let resolvedUnitPrice: Double
        if pricePerLiter > 0 {
            resolvedUnitPrice = pricePerLiter
        } else if resolvedTotal > 0 && liters > 0 {
            resolvedUnitPrice = resolvedTotal / liters
        } else {
            resolvedUnitPrice = 0
        }

        self.priceTotal = resolvedTotal
        self.pricePerLiter = resolvedUnitPrice
        self.stationName = stationName
        self.isFullTank = isFullTank
    }

    var effectivePricePerLiter: Double {
        if pricePerLiter > 0 { return pricePerLiter }
        if priceTotal > 0 && liters > 0 { return priceTotal / liters }
        return 0
    }
}

@Model
final class FavoritePlace {
    var id: UUID
    var name: String
    var iconName: String
    var latitude: Double
    var longitude: Double
    var createdAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        iconName: String = "star.fill",
        latitude: Double,
        longitude: Double,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.iconName = iconName
        self.latitude = latitude
        self.longitude = longitude
        self.createdAt = createdAt
    }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

enum GarageStats {
    static let himalayan450TankLiters: Double = 17.0

    struct FuelSummary: Sendable {
        let averageKmPerLiter: Double
        let estimatedRangeKm: Double
        let costPerKm: Double
    }

    static func computeFuelSummary(entries: [FuelLogEntry]) -> FuelSummary {
        let sorted = entries.sorted {
            $0.odometerKm == $1.odometerKm ? $0.date < $1.date : $0.odometerKm < $1.odometerKm
        }
        var lastFullOdo: Double?
        var pendingLiters = 0.0
        var pendingCost = 0.0

        var totalKm = 0.0
        var totalLiters = 0.0
        var totalCost = 0.0

        for entry in sorted {
            if entry.isFullTank {
                if let prevFull = lastFullOdo {
                    let delta = entry.odometerKm - prevFull
                    let segLiters = pendingLiters + entry.liters
                    let segCost = pendingCost + entry.priceTotal
                    if delta > 5 && segLiters > 0 {
                        totalKm += delta
                        totalLiters += segLiters
                        totalCost += segCost
                    }
                }
                lastFullOdo = entry.odometerKm
                pendingLiters = 0
                pendingCost = 0
            } else if lastFullOdo != nil {
                pendingLiters += max(0, entry.liters)
                pendingCost += max(0, entry.priceTotal)
            }
        }

        guard totalLiters > 0 && totalKm > 0 else {
            return FuelSummary(averageKmPerLiter: 25.0, estimatedRangeKm: 25.0 * himalayan450TankLiters, costPerKm: 0)
        }

        let avg = totalKm / totalLiters
        return FuelSummary(
            averageKmPerLiter: avg,
            estimatedRangeKm: avg * himalayan450TankLiters,
            costPerKm: totalCost / totalKm
        )
    }

    static func kmPerLiter(for entry: FuelLogEntry, in entries: [FuelLogEntry]) -> Double? {
        guard entry.isFullTank, entry.liters > 0 else { return nil }
        let sorted = entries.sorted {
            $0.odometerKm == $1.odometerKm ? $0.date < $1.date : $0.odometerKm < $1.odometerKm
        }
        guard let idx = sorted.firstIndex(where: { $0.id == entry.id }), idx > 0 else { return nil }

        var accumulatedLiters = entry.liters
        var cursor = idx - 1
        while cursor >= 0 {
            let prev = sorted[cursor]
            if prev.isFullTank {
                let delta = entry.odometerKm - prev.odometerKm
                guard delta > 5 && accumulatedLiters > 0 else { return nil }
                return delta / accumulatedLiters
            } else {
                accumulatedLiters += max(0, prev.liters)
            }
            cursor -= 1
        }
        return nil
    }

    struct TankRangeStatus: Sendable {
        let estimatedRemainingKm: Double
        let estimatedRemainingLiters: Double
        let averageKmPerLiter: Double
        let hasFuelBaseline: Bool
    }

    static func remainingTankStatus(currentOdometerKm: Double, entries: [FuelLogEntry]) -> TankRangeStatus {
        let summary = computeFuelSummary(entries: entries)
        let sorted = entries.sorted {
            $0.odometerKm == $1.odometerKm ? $0.date < $1.date : $0.odometerKm < $1.odometerKm
        }
        guard let lastFullIdx = sorted.lastIndex(where: { $0.isFullTank }) else {
            return TankRangeStatus(
                estimatedRemainingKm: summary.estimatedRangeKm,
                estimatedRemainingLiters: himalayan450TankLiters,
                averageKmPerLiter: summary.averageKmPerLiter,
                hasFuelBaseline: false
            )
        }
        let lastFull = sorted[lastFullIdx]
        let partialLitersAfter = sorted[(lastFullIdx + 1)...]
            .filter { !$0.isFullTank }
            .reduce(0.0) { $0 + max(0.0, $1.liters) }
        let kmSinceFull = max(0.0, currentOdometerKm - lastFull.odometerKm)
        let litersConsumed = kmSinceFull / max(1.0, summary.averageKmPerLiter)
        let remainingLiters = max(0.0, min(himalayan450TankLiters, himalayan450TankLiters - litersConsumed + partialLitersAfter))
        return TankRangeStatus(
            estimatedRemainingKm: remainingLiters * summary.averageKmPerLiter,
            estimatedRemainingLiters: remainingLiters,
            averageKmPerLiter: summary.averageKmPerLiter,
            hasFuelBaseline: true
        )
    }
}
