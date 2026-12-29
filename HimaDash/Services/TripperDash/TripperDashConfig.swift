import Foundation
import CoreGraphics

enum DashResolutionPreset: String, CaseIterable, Codable, Identifiable {
    case round480x480
    case k1g526x300

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .round480x480: return "TFT Redondo 480×480"
        case .k1g526x300: return "K1G Clásico 526×300"
        }
    }

    var pixelSize: CGSize {
        switch self {
        case .round480x480: return CGSize(width: 480, height: 480)
        case .k1g526x300: return CGSize(width: 526, height: 300)
        }
    }
}

struct TripperDashConfig: Codable, Equatable {
    var dashIP: String = "192.168.1.1"
    var controlPort: UInt16 = 2002
    var videoPort: UInt16 = 5000
    var targetFPS: Int = 12
    var bitrateKbps: Int = 420
    var resolutionPreset: DashResolutionPreset = .k1g526x300
    var skipRSAHandshake: Bool = true
    var rsaPublicKeyPEM: String = ""
    var autoConnect: Bool = false
    var keepScreenAwake: Bool = false
    var keepAliveWhenLocked: Bool = true

    private static let storageKey = "com.himadash.tripperDashConfig.v1"

    static func load() -> TripperDashConfig {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(TripperDashConfig.self, from: data) else {
            return TripperDashConfig()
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
