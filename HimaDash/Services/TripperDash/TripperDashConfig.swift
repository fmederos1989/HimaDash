import Foundation
import CoreGraphics

enum DashControlTransportMode: String, CaseIterable, Codable, Identifiable {
    case auto
    case broadcast
    case unicast

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return "Automático (Broadcast + Unicast)"
        case .broadcast: return "Broadcast (192.168.1.255)"
        case .unicast: return "Unicast directo (192.168.1.1)"
        }
    }
}

enum DashResolutionPreset: String, CaseIterable, Codable, Identifiable {
    case k1g526x300
    case k1g528x304
    case round480x480

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .k1g526x300: return "K1G Oficial 526×300"
        case .k1g528x304: return "K1G 16-align 528×304"
        case .round480x480: return "Simulador 480×480"
        }
    }

    var pixelSize: CGSize {
        switch self {
        case .k1g526x300: return CGSize(width: 526, height: 300)
        case .k1g528x304: return CGSize(width: 528, height: 304)
        case .round480x480: return CGSize(width: 480, height: 480)
        }
    }
}

enum DashMapStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case waze3D
    case appleMaps3D
    case classic2D

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .waze3D: return "3D Moto (Waze)"
        case .appleMaps3D: return "Apple Maps 3D"
        case .classic2D: return "2D Clásico"
        }
    }

    var shortName: String {
        switch self {
        case .waze3D: return "Waze 3D"
        case .appleMaps3D: return "Apple 3D"
        case .classic2D: return "2D"
        }
    }
}

struct TripperDashConfig: Codable, Equatable {
    var dashSSID: String = ""
    var dashIP: String = "192.168.1.1"
    var broadcastIP: String = "192.168.1.255"
    var controlTxPort: UInt16 = 2000
    var controlRxPort: UInt16 = 2002
    var videoPort: UInt16 = 5000
    var transportMode: DashControlTransportMode = .auto
    var targetFPS: Int = 4
    var bitrateKbps: Int = 250
    var resolutionPreset: DashResolutionPreset = .k1g526x300
    var dashMapStyle: DashMapStyle = .waze3D
    var skipRSAHandshake: Bool = false
    var deviceHostname: String = "HimaDash"
    var autoConnect: Bool = false
    var autoSaveParkingOnDisconnect: Bool = true
    var keepScreenAwake: Bool = true
    var keepAliveWhenLocked: Bool = true
    var hideNativeManeuverBubble: Bool = false

    private static let storageKey = "com.himadash.tripperDashConfig.v2"
    private static let keepAwakeDefaultMigrationKey = "com.himadash.migratedKeepScreenAwakeDefault.v1"

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dashSSID = try c.decodeIfPresent(String.self, forKey: .dashSSID) ?? ""
        dashIP = try c.decodeIfPresent(String.self, forKey: .dashIP) ?? "192.168.1.1"
        broadcastIP = try c.decodeIfPresent(String.self, forKey: .broadcastIP) ?? "192.168.1.255"
        controlTxPort = try c.decodeIfPresent(UInt16.self, forKey: .controlTxPort) ?? 2000
        controlRxPort = try c.decodeIfPresent(UInt16.self, forKey: .controlRxPort) ?? 2002
        videoPort = try c.decodeIfPresent(UInt16.self, forKey: .videoPort) ?? 5000
        transportMode = try c.decodeIfPresent(DashControlTransportMode.self, forKey: .transportMode) ?? .auto
        targetFPS = try c.decodeIfPresent(Int.self, forKey: .targetFPS) ?? 4
        bitrateKbps = try c.decodeIfPresent(Int.self, forKey: .bitrateKbps) ?? 250
        resolutionPreset = try c.decodeIfPresent(DashResolutionPreset.self, forKey: .resolutionPreset) ?? .k1g526x300
        dashMapStyle = try c.decodeIfPresent(DashMapStyle.self, forKey: .dashMapStyle) ?? .waze3D
        skipRSAHandshake = try c.decodeIfPresent(Bool.self, forKey: .skipRSAHandshake) ?? false
        deviceHostname = try c.decodeIfPresent(String.self, forKey: .deviceHostname) ?? "HimaDash"
        autoConnect = try c.decodeIfPresent(Bool.self, forKey: .autoConnect) ?? false
        autoSaveParkingOnDisconnect = try c.decodeIfPresent(Bool.self, forKey: .autoSaveParkingOnDisconnect) ?? true
        keepScreenAwake = try c.decodeIfPresent(Bool.self, forKey: .keepScreenAwake) ?? true
        keepAliveWhenLocked = try c.decodeIfPresent(Bool.self, forKey: .keepAliveWhenLocked) ?? true
        hideNativeManeuverBubble = try c.decodeIfPresent(Bool.self, forKey: .hideNativeManeuverBubble) ?? false
    }

    static func load() -> TripperDashConfig {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              var decoded = try? JSONDecoder().decode(TripperDashConfig.self, from: data) else {
            UserDefaults.standard.set(true, forKey: keepAwakeDefaultMigrationKey)
            return TripperDashConfig()
        }
        if !UserDefaults.standard.bool(forKey: keepAwakeDefaultMigrationKey) {
            decoded.keepScreenAwake = true
            decoded.save()
            UserDefaults.standard.set(true, forKey: keepAwakeDefaultMigrationKey)
        }
        return decoded
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}

struct DashLogEntry: Identifiable, Sendable {
    let id = UUID()
    let timestamp: Date
    let tag: String
    let message: String
    let isError: Bool
}
