import Foundation
import SwiftData

struct HimaDashBackup: Codable, Sendable {
    static let currentSchemaVersion = 1

    struct MaintenanceItemDTO: Codable, Sendable {
        var id: UUID
        var title: String
        var categoryRaw: String
        var intervalKm: Double
        var intervalMonths: Int
        var reminderLeadKm: Double
        var reminderLeadDays: Int
        var lastDoneKm: Double
        var lastDoneDate: Date
        var dueDate: Date?
        var notes: String
        var hasRecordedService: Bool? = nil
    }

    struct MaintenanceRecordDTO: Codable, Sendable {
        var id: UUID
        var maintenanceItemID: UUID
        var itemTitle: String
        var categoryRaw: String
        var performedAt: Date
        var odometerKm: Double
        var cost: Double
        var workshopName: String
        var notes: String
    }

    struct FuelLogDTO: Codable, Sendable {
        var id: UUID
        var date: Date
        var odometerKm: Double
        var liters: Double
        var priceTotal: Double
        var pricePerLiter: Double
        var stationName: String
        var isFullTank: Bool
    }

    struct FavoritePlaceDTO: Codable, Sendable {
        var id: UUID
        var name: String
        var iconName: String
        var latitude: Double
        var longitude: Double
        var createdAt: Date
    }

    struct SpeedCameraDTO: Codable, Sendable {
        var id: UUID
        var externalID: String?
        var name: String
        var kindRaw: String
        var sourceRaw: String
        var latitude: Double
        var longitude: Double
        var speedLimitKmh: Int?
        var directionDegrees: Double?
        var notes: String
        var createdAt: Date
        var isEnabled: Bool
    }

    struct RideRouteDTO: Codable, Sendable {
        var id: UUID
        var name: String
        var notes: String
        var terrainTagRaw: String
        var startedAt: Date
        var endedAt: Date
        var distanceMeters: Double
        var movingDurationSeconds: Double
        var maxSpeedKmh: Double
        var avgSpeedKmh: Double
        var elevationGainMeters: Double
        var minLat: Double
        var maxLat: Double
        var minLon: Double
        var maxLon: Double
        var pointCount: Int
        var trackData: Data
        var previewData: Data
        var colorHex: String
        var maxLeftLeanDegrees: Double
        var maxRightLeanDegrees: Double
        var maxGForce: Double
    }

    var schemaVersion: Int = HimaDashBackup.currentSchemaVersion
    var exportedAt: Date = Date()
    var odometerKm: Double
    var fuelPricePerLiter: Double
    var maintenanceItems: [MaintenanceItemDTO]
    var maintenanceRecords: [MaintenanceRecordDTO]
    var fuelLogs: [FuelLogDTO]
    var favorites: [FavoritePlaceDTO]
    var cameras: [SpeedCameraDTO]
    var routes: [RideRouteDTO]
}

struct BackupImportSummary: Sendable {
    var maintenanceItemsAdded: Int = 0
    var maintenanceRecordsAdded: Int = 0
    var fuelLogsAdded: Int = 0
    var favoritesAdded: Int = 0
    var camerasAdded: Int = 0
    var routesAdded: Int = 0

    var totalAdded: Int {
        maintenanceItemsAdded + maintenanceRecordsAdded + fuelLogsAdded + favoritesAdded + camerasAdded + routesAdded
    }

    var summaryText: String {
        if totalAdded == 0 {
            return "Backup verificado: todo ya estaba cargado."
        }
        return "Restaurado: +\(routesAdded) rutas, +\(camerasAdded) radares, +\(fuelLogsAdded) cargas, +\(maintenanceRecordsAdded) mantenimientos."
    }
}

enum BackupService {
    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    @MainActor
    static func buildBackup(
        modelContext: ModelContext,
        odometerKm: Double,
        fuelPricePerLiter: Double
    ) -> HimaDashBackup {
        let items = (try? modelContext.fetch(FetchDescriptor<MaintenanceItem>())) ?? []
        let records = (try? modelContext.fetch(FetchDescriptor<MaintenanceRecord>())) ?? []
        let fuelLogs = (try? modelContext.fetch(FetchDescriptor<FuelLogEntry>())) ?? []
        let favorites = (try? modelContext.fetch(FetchDescriptor<FavoritePlace>())) ?? []
        let cameras = (try? modelContext.fetch(FetchDescriptor<SpeedCamera>())) ?? []
        let routes = (try? modelContext.fetch(FetchDescriptor<RideRoute>())) ?? []

        return HimaDashBackup(
            schemaVersion: HimaDashBackup.currentSchemaVersion,
            exportedAt: Date(),
            odometerKm: odometerKm,
            fuelPricePerLiter: fuelPricePerLiter,
            maintenanceItems: items.map {
                HimaDashBackup.MaintenanceItemDTO(
                    id: $0.id,
                    title: $0.title,
                    categoryRaw: $0.categoryRaw,
                    intervalKm: $0.intervalKm,
                    intervalMonths: $0.intervalMonths,
                    reminderLeadKm: $0.reminderLeadKm,
                    reminderLeadDays: $0.reminderLeadDays,
                    lastDoneKm: $0.lastDoneKm,
                    lastDoneDate: $0.lastDoneDate,
                    dueDate: $0.dueDate,
                    notes: $0.notes,
                    hasRecordedService: $0.hasRecordedService
                )
            },
            maintenanceRecords: records.map {
                HimaDashBackup.MaintenanceRecordDTO(
                    id: $0.id,
                    maintenanceItemID: $0.maintenanceItemID,
                    itemTitle: $0.itemTitle,
                    categoryRaw: $0.categoryRaw,
                    performedAt: $0.performedAt,
                    odometerKm: $0.odometerKm,
                    cost: $0.cost,
                    workshopName: $0.workshopName,
                    notes: $0.notes
                )
            },
            fuelLogs: fuelLogs.map {
                HimaDashBackup.FuelLogDTO(
                    id: $0.id,
                    date: $0.date,
                    odometerKm: $0.odometerKm,
                    liters: $0.liters,
                    priceTotal: $0.priceTotal,
                    pricePerLiter: $0.pricePerLiter,
                    stationName: $0.stationName,
                    isFullTank: $0.isFullTank
                )
            },
            favorites: favorites.map {
                HimaDashBackup.FavoritePlaceDTO(
                    id: $0.id,
                    name: $0.name,
                    iconName: $0.iconName,
                    latitude: $0.latitude,
                    longitude: $0.longitude,
                    createdAt: $0.createdAt
                )
            },
            cameras: cameras.map {
                HimaDashBackup.SpeedCameraDTO(
                    id: $0.id,
                    externalID: $0.externalID,
                    name: $0.name,
                    kindRaw: $0.kindRaw,
                    sourceRaw: $0.sourceRaw,
                    latitude: $0.latitude,
                    longitude: $0.longitude,
                    speedLimitKmh: $0.speedLimitKmh,
                    directionDegrees: $0.directionDegrees,
                    notes: $0.notes,
                    createdAt: $0.createdAt,
                    isEnabled: $0.isEnabled
                )
            },
            routes: routes.map {
                HimaDashBackup.RideRouteDTO(
                    id: $0.id,
                    name: $0.name,
                    notes: $0.notes,
                    terrainTagRaw: $0.terrainTagRaw,
                    startedAt: $0.startedAt,
                    endedAt: $0.endedAt,
                    distanceMeters: $0.distanceMeters,
                    movingDurationSeconds: $0.movingDurationSeconds,
                    maxSpeedKmh: $0.maxSpeedKmh,
                    avgSpeedKmh: $0.avgSpeedKmh,
                    elevationGainMeters: $0.elevationGainMeters,
                    minLat: $0.minLat,
                    maxLat: $0.maxLat,
                    minLon: $0.minLon,
                    maxLon: $0.maxLon,
                    pointCount: $0.pointCount,
                    trackData: $0.trackData,
                    previewData: $0.previewData,
                    colorHex: $0.colorHex,
                    maxLeftLeanDegrees: $0.maxLeftLeanDegrees,
                    maxRightLeanDegrees: $0.maxRightLeanDegrees,
                    maxGForce: $0.maxGForce
                )
            }
        )
    }

    static func encodeBackup(_ backup: HimaDashBackup) throws -> Data {
        try makeEncoder().encode(backup)
    }

    static func decodeBackup(from data: Data) throws -> HimaDashBackup {
        try makeDecoder().decode(HimaDashBackup.self, from: data)
    }

    @MainActor
    static func exportToTemporaryFile(
        modelContext: ModelContext,
        odometerKm: Double,
        fuelPricePerLiter: Double
    ) throws -> URL {
        let backup = buildBackup(modelContext: modelContext, odometerKm: odometerKm, fuelPricePerLiter: fuelPricePerLiter)
        let data = try encodeBackup(backup)
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        let stamp = df.string(from: Date())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("HimaDash-Backup-\(stamp).json")
        try data.write(to: url, options: .atomic)
        return url
    }

    @MainActor
    static func importBackup(
        _ backup: HimaDashBackup,
        into modelContext: ModelContext,
        currentOdometerKm: Double,
        onOdometerUpdate: (Double) -> Void,
        onFuelPriceUpdate: (Double) -> Void
    ) throws -> BackupImportSummary {
        var summary = BackupImportSummary()

        let existingItems = (try? modelContext.fetch(FetchDescriptor<MaintenanceItem>())) ?? []
        let existingItemIDs = Set(existingItems.map(\.id))
        for dto in backup.maintenanceItems where !existingItemIDs.contains(dto.id) {
            let item = MaintenanceItem(
                id: dto.id,
                title: dto.title,
                category: MaintenanceCategory(rawValue: dto.categoryRaw) ?? .service,
                intervalKm: dto.intervalKm,
                intervalMonths: dto.intervalMonths,
                reminderLeadKm: dto.reminderLeadKm,
                reminderLeadDays: dto.reminderLeadDays,
                lastDoneKm: dto.lastDoneKm,
                lastDoneDate: dto.lastDoneDate,
                dueDate: dto.dueDate,
                notes: dto.notes,
                hasRecordedService: dto.hasRecordedService ?? (dto.lastDoneKm > 0 || dto.dueDate != nil)
            )
            modelContext.insert(item)
            summary.maintenanceItemsAdded += 1
        }

        let existingRecords = (try? modelContext.fetch(FetchDescriptor<MaintenanceRecord>())) ?? []
        let existingRecordIDs = Set(existingRecords.map(\.id))
        for dto in backup.maintenanceRecords where !existingRecordIDs.contains(dto.id) {
            let record = MaintenanceRecord(
                id: dto.id,
                maintenanceItemID: dto.maintenanceItemID,
                itemTitle: dto.itemTitle,
                category: MaintenanceCategory(rawValue: dto.categoryRaw) ?? .service,
                performedAt: dto.performedAt,
                odometerKm: dto.odometerKm,
                cost: dto.cost,
                workshopName: dto.workshopName,
                notes: dto.notes
            )
            modelContext.insert(record)
            summary.maintenanceRecordsAdded += 1
        }

        let existingFuel = (try? modelContext.fetch(FetchDescriptor<FuelLogEntry>())) ?? []
        let existingFuelIDs = Set(existingFuel.map(\.id))
        for dto in backup.fuelLogs where !existingFuelIDs.contains(dto.id) {
            let entry = FuelLogEntry(
                id: dto.id,
                date: dto.date,
                odometerKm: dto.odometerKm,
                liters: dto.liters,
                priceTotal: dto.priceTotal,
                pricePerLiter: dto.pricePerLiter,
                stationName: dto.stationName,
                isFullTank: dto.isFullTank
            )
            modelContext.insert(entry)
            summary.fuelLogsAdded += 1
        }

        let existingFavs = (try? modelContext.fetch(FetchDescriptor<FavoritePlace>())) ?? []
        let existingFavIDs = Set(existingFavs.map(\.id))
        for dto in backup.favorites where !existingFavIDs.contains(dto.id) {
            let fav = FavoritePlace(
                id: dto.id,
                name: dto.name,
                iconName: dto.iconName,
                latitude: dto.latitude,
                longitude: dto.longitude,
                createdAt: dto.createdAt
            )
            modelContext.insert(fav)
            summary.favoritesAdded += 1
        }

        var existingCameras = (try? modelContext.fetch(FetchDescriptor<SpeedCamera>())) ?? []
        let existingCamIDs = Set(existingCameras.map(\.id))
        for dto in backup.cameras {
            let kind = CameraKind(rawValue: dto.kindRaw) ?? .fixedRadar
            if existingCamIDs.contains(dto.id) || GPXService.isDuplicate(
                lat: dto.latitude,
                lon: dto.longitude,
                externalID: dto.externalID,
                existing: existingCameras,
                kind: kind,
                directionDegrees: dto.directionDegrees
            ) {
                continue
            }
            let cam = SpeedCamera(
                id: dto.id,
                externalID: dto.externalID,
                name: dto.name,
                kind: kind,
                source: CameraSource(rawValue: dto.sourceRaw) ?? .importedGPX,
                latitude: dto.latitude,
                longitude: dto.longitude,
                speedLimitKmh: dto.speedLimitKmh,
                directionDegrees: dto.directionDegrees,
                notes: dto.notes,
                createdAt: dto.createdAt,
                isEnabled: dto.isEnabled
            )
            modelContext.insert(cam)
            existingCameras.append(cam)
            summary.camerasAdded += 1
        }

        let existingRoutes = (try? modelContext.fetch(FetchDescriptor<RideRoute>())) ?? []
        let existingRouteIDs = Set(existingRoutes.map(\.id))
        for dto in backup.routes where !existingRouteIDs.contains(dto.id) {
            let route = RideRoute(
                id: dto.id,
                name: dto.name,
                notes: dto.notes,
                terrainTag: TerrainTag(rawValue: dto.terrainTagRaw) ?? .ruta,
                startedAt: dto.startedAt,
                endedAt: dto.endedAt,
                distanceMeters: dto.distanceMeters,
                movingDurationSeconds: dto.movingDurationSeconds,
                maxSpeedKmh: dto.maxSpeedKmh,
                avgSpeedKmh: dto.avgSpeedKmh,
                elevationGainMeters: dto.elevationGainMeters,
                minLat: dto.minLat,
                maxLat: dto.maxLat,
                minLon: dto.minLon,
                maxLon: dto.maxLon,
                pointCount: dto.pointCount,
                trackData: dto.trackData,
                previewData: dto.previewData,
                colorHex: dto.colorHex,
                maxLeftLeanDegrees: dto.maxLeftLeanDegrees,
                maxRightLeanDegrees: dto.maxRightLeanDegrees,
                maxGForce: dto.maxGForce
            )
            modelContext.insert(route)
            summary.routesAdded += 1
        }

        try modelContext.save()

        if backup.odometerKm.isFinite && backup.odometerKm > 0 {
            if backup.odometerKm > currentOdometerKm || currentOdometerKm == 0 || abs(currentOdometerKm - 4218.0) < 0.01 {
                onOdometerUpdate(backup.odometerKm)
            }
        }
        if backup.fuelPricePerLiter.isFinite && backup.fuelPricePerLiter > 0 {
            onFuelPriceUpdate(backup.fuelPricePerLiter)
        }

        return summary
    }
}
