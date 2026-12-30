import Foundation
import CoreMotion
import CoreLocation
import UIKit

struct CrashDetectionEvaluator: Sendable {
    private(set) var lastSpikeAt: Date?

    mutating func ingest(gForce: Double, speedKmh: Double, at now: Date) -> Bool {
        if gForce >= 4.2 && speedKmh >= 20.0 {
            lastSpikeAt = now
            return false
        }
        guard let spike = lastSpikeAt else { return false }
        let elapsed = now.timeIntervalSince(spike)
        if elapsed > 25.0 {
            lastSpikeAt = nil
            return false
        }
        if elapsed >= 3.0 && speedKmh >= 12.0 {
            lastSpikeAt = nil
            return false
        }
        if elapsed >= 6.0 && speedKmh < 4.0 {
            lastSpikeAt = nil
            return true
        }
        return false
    }

    mutating func reset() {
        lastSpikeAt = nil
    }
}

@MainActor
final class SafetyService: ObservableObject {
    @Published var isCrashDetectionEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(isCrashDetectionEnabled, forKey: Self.enabledKey)
            if isCrashDetectionEnabled { startMonitoring() } else { stopMonitoring() }
        }
    }
    @Published var emergencyContactName: String = "" {
        didSet { UserDefaults.standard.set(emergencyContactName, forKey: Self.contactNameKey) }
    }
    @Published var emergencyContactPhone: String = "" {
        didSet { UserDefaults.standard.set(emergencyContactPhone, forKey: Self.contactPhoneKey) }
    }

    @Published var isCrashCountdownActive: Bool = false
    @Published var countdownSecondsRemaining: Int = 30
    @Published var lastSOSLocation: CLLocationCoordinate2D?

    var onSpeakAlert: ((String) -> Void)?
    var currentSpeedProvider: (() -> Double)?
    var currentLocationProvider: (() -> CLLocationCoordinate2D?)?

    private let motionManager = CMMotionManager()
    private var countdownTimer: Timer?
    private var crashEvaluator = CrashDetectionEvaluator()

    private static let enabledKey = "com.himadash.safety.crashEnabled"
    private static let contactNameKey = "com.himadash.safety.contactName"
    private static let contactPhoneKey = "com.himadash.safety.contactPhone"

    init() {
        isCrashDetectionEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        emergencyContactName = UserDefaults.standard.string(forKey: Self.contactNameKey) ?? ""
        emergencyContactPhone = UserDefaults.standard.string(forKey: Self.contactPhoneKey) ?? ""
        if isCrashDetectionEnabled {
            startMonitoring()
        }
    }

    deinit {
        countdownTimer?.invalidate()
        motionManager.stopAccelerometerUpdates()
    }

    func startMonitoring() {
        guard motionManager.isAccelerometerAvailable, !motionManager.isAccelerometerActive else { return }
        motionManager.accelerometerUpdateInterval = 0.2
        motionManager.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
            guard let self, let acc = data?.acceleration else { return }
            guard !self.isCrashCountdownActive else { return }
            let gForce = sqrt(acc.x * acc.x + acc.y * acc.y + acc.z * acc.z)
            let speed = self.currentSpeedProvider?() ?? 0
            if self.crashEvaluator.ingest(gForce: gForce, speedKmh: speed, at: Date()) {
                self.triggerCrashAlert()
            }
        }
    }

    func stopMonitoring() {
        motionManager.stopAccelerometerUpdates()
        crashEvaluator.reset()
    }

    func triggerCrashAlert() {
        lastSOSLocation = currentLocationProvider?()
        countdownSecondsRemaining = 30
        isCrashCountdownActive = true
        onSpeakAlert?("Posible caída detectada. Tocá cancelar si estás bien.")

        countdownTimer?.invalidate()
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.countdownSecondsRemaining > 1 {
                    self.countdownSecondsRemaining -= 1
                } else {
                    self.countdownTimer?.invalidate()
                    self.countdownTimer = nil
                    self.isCrashCountdownActive = false
                    self.countdownSecondsRemaining = 30
                    self.openEmergencyShare()
                }
            }
        }
    }

    func cancelCrashAlert() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        isCrashCountdownActive = false
        countdownSecondsRemaining = 30
        crashEvaluator.reset()
    }

    func buildShareLocationMessage(coord: CLLocationCoordinate2D?, emergency: Bool = false) -> String {
        let header = emergency ? "🚨 ALERTA SOS HimaDash (posible caída):" : "📍 Mi ubicación en ruta (HimaDash - Himalayan 450):"
        guard let c = coord else {
            return "\(header) esperando señal GPS."
        }
        let link = String(format: "https://maps.google.com/?q=%.6f,%.6f", c.latitude, c.longitude)
        return "\(header) \(link)"
    }

    func whatsAppShareURL(coord: CLLocationCoordinate2D?, emergency: Bool = false) -> URL? {
        let message = buildShareLocationMessage(coord: coord, emergency: emergency)
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=?+#"))
        let encoded = message.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        let digits = emergencyContactPhone.filter { $0.isNumber }
        if !digits.isEmpty {
            return URL(string: "https://wa.me/\(digits)?text=\(encoded)")
        }
        return URL(string: "https://wa.me/?text=\(encoded)")
    }

    func openEmergencyShare() {
        let coord = lastSOSLocation ?? currentLocationProvider?()
        if let url = whatsAppShareURL(coord: coord, emergency: true) {
            UIApplication.shared.open(url)
        }
    }
}
