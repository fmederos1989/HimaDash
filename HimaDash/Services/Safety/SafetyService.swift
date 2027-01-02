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

struct LeanAngleEstimator: Sendable {
    var zeroOffsetDegrees: Double
    private(set) var currentLeanDegrees: Double = 0
    private(set) var maxLeftLeanDegrees: Double = 0
    private(set) var maxRightLeanDegrees: Double = 0
    private(set) var currentGForce: Double = 1.0
    private(set) var maxGForce: Double = 1.0
    private var hasSample = false

    init(zeroOffsetDegrees: Double = 0) {
        self.zeroOffsetDegrees = zeroOffsetDegrees.isFinite ? zeroOffsetDegrees : 0
    }

    mutating func ingest(rollRadians: Double, totalGForce: Double, speedKmh: Double) {
        guard rollRadians.isFinite, totalGForce.isFinite else { return }
        let rawDeg = rollRadians * 180.0 / .pi
        let calibrated = rawDeg - zeroOffsetDegrees
        let clamped = max(-65.0, min(65.0, calibrated))
        if hasSample {
            let alpha = 0.28
            currentLeanDegrees += (clamped - currentLeanDegrees) * alpha
            currentGForce += (totalGForce - currentGForce) * alpha
        } else {
            currentLeanDegrees = clamped
            currentGForce = totalGForce
            hasSample = true
        }

        if speedKmh >= 8.0 {
            if currentLeanDegrees < 0 {
                maxLeftLeanDegrees = max(maxLeftLeanDegrees, abs(currentLeanDegrees))
            } else {
                maxRightLeanDegrees = max(maxRightLeanDegrees, currentLeanDegrees)
            }
            maxGForce = max(maxGForce, min(6.0, totalGForce))
        }
    }

    mutating func calibrateZero(rawRollRadians: Double) {
        guard rawRollRadians.isFinite else { return }
        zeroOffsetDegrees = rawRollRadians * 180.0 / .pi
        currentLeanDegrees = 0
    }

    mutating func resetSessionPeaks() {
        maxLeftLeanDegrees = 0
        maxRightLeanDegrees = 0
        maxGForce = 1.0
    }

    enum ScreenOrientationKind: Sendable {
        case portrait
        case portraitUpsideDown
        case landscapeLeft
        case landscapeRight
    }

    static func orientationAdjustedBankRadians(
        gravityX: Double,
        gravityY: Double,
        gravityZ: Double,
        orientation: ScreenOrientationKind
    ) -> Double {
        guard gravityX.isFinite, gravityY.isFinite, gravityZ.isFinite else { return 0 }
        switch orientation {
        case .portrait:
            return atan2(gravityX, hypot(gravityY, gravityZ))
        case .portraitUpsideDown:
            return atan2(-gravityX, hypot(gravityY, gravityZ))
        case .landscapeLeft:
            return atan2(gravityY, hypot(gravityX, gravityZ))
        case .landscapeRight:
            return atan2(-gravityY, hypot(gravityX, gravityZ))
        }
    }
}

@MainActor
final class SafetyService: ObservableObject {
    @Published var isCrashDetectionEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(isCrashDetectionEnabled, forKey: Self.enabledKey)
            syncMotionUpdates()
        }
    }
    @Published var isTelemetryEnabled: Bool = true {
        didSet {
            UserDefaults.standard.set(isTelemetryEnabled, forKey: Self.telemetryEnabledKey)
            syncMotionUpdates()
        }
    }
    @Published var leanZeroOffsetDegrees: Double = 0 {
        didSet {
            UserDefaults.standard.set(leanZeroOffsetDegrees, forKey: Self.leanOffsetKey)
            leanEstimator.zeroOffsetDegrees = leanZeroOffsetDegrees
        }
    }
    @Published var leanAngleDegrees: Double = 0
    @Published var maxLeftLeanDegrees: Double = 0
    @Published var maxRightLeanDegrees: Double = 0
    @Published var currentGForce: Double = 1.0
    @Published var maxGForce: Double = 1.0

    @Published var emergencyContactName: String = "" {
        didSet { UserDefaults.standard.set(emergencyContactName, forKey: Self.contactNameKey) }
    }
    @Published var emergencyContactPhone: String = "" {
        didSet { UserDefaults.standard.set(emergencyContactPhone, forKey: Self.contactPhoneKey) }
    }

    @Published var isCrashCountdownActive: Bool = false
    @Published var countdownSecondsRemaining: Int = 30
    @Published var lastSOSLocation: CLLocationCoordinate2D?

    var isRideTelemetryNeeded: Bool = false {
        didSet {
            if oldValue != isRideTelemetryNeeded {
                syncMotionUpdates()
            }
        }
    }

    var onSpeakAlert: ((String) -> Void)?
    var currentSpeedProvider: (() -> Double)?
    var currentLocationProvider: (() -> CLLocationCoordinate2D?)?

    private let motionManager = CMMotionManager()
    private var countdownTimer: Timer?
    private var crashEvaluator = CrashDetectionEvaluator()
    private var leanEstimator = LeanAngleEstimator()
    private var lastRawRollRadians: Double = 0

    private static let enabledKey = "com.himadash.safety.crashEnabled"
    private static let telemetryEnabledKey = "com.himadash.safety.telemetryEnabled"
    private static let leanOffsetKey = "com.himadash.safety.leanZeroOffset"
    private static let contactNameKey = "com.himadash.safety.contactName"
    private static let contactPhoneKey = "com.himadash.safety.contactPhone"

    init() {
        isCrashDetectionEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        if UserDefaults.standard.object(forKey: Self.telemetryEnabledKey) != nil {
            isTelemetryEnabled = UserDefaults.standard.bool(forKey: Self.telemetryEnabledKey)
        } else {
            isTelemetryEnabled = true
        }
        let savedOffset = UserDefaults.standard.double(forKey: Self.leanOffsetKey)
        leanZeroOffsetDegrees = savedOffset.isFinite ? savedOffset : 0
        leanEstimator = LeanAngleEstimator(zeroOffsetDegrees: leanZeroOffsetDegrees)
        emergencyContactName = UserDefaults.standard.string(forKey: Self.contactNameKey) ?? ""
        emergencyContactPhone = UserDefaults.standard.string(forKey: Self.contactPhoneKey) ?? ""
        syncMotionUpdates()
    }

    deinit {
        countdownTimer?.invalidate()
        motionManager.stopDeviceMotionUpdates()
        motionManager.stopAccelerometerUpdates()
    }

    func syncMotionUpdates() {
        let shouldRunTelemetry = isTelemetryEnabled && isRideTelemetryNeeded
        let shouldRun = isCrashDetectionEnabled || shouldRunTelemetry
        guard shouldRun else {
            stopMonitoring()
            return
        }

        if motionManager.isDeviceMotionAvailable {
            if motionManager.isAccelerometerActive {
                motionManager.stopAccelerometerUpdates()
            }
            guard !motionManager.isDeviceMotionActive else { return }
            motionManager.deviceMotionUpdateInterval = 0.1
            motionManager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
                guard let self, let motion else { return }
                let g = motion.gravity
                let u = motion.userAcceleration
                let totalG = sqrt((g.x + u.x) * (g.x + u.x) + (g.y + u.y) * (g.y + u.y) + (g.z + u.z) * (g.z + u.z))
                let speed = self.currentSpeedProvider?() ?? 0
                let orientation = Self.currentScreenOrientation()
                let bankRadians = LeanAngleEstimator.orientationAdjustedBankRadians(
                    gravityX: g.x,
                    gravityY: g.y,
                    gravityZ: g.z,
                    orientation: orientation
                )
                self.lastRawRollRadians = bankRadians

                if self.isCrashDetectionEnabled && !self.isCrashCountdownActive {
                    if self.crashEvaluator.ingest(gForce: totalG, speedKmh: speed, at: Date()) {
                        self.triggerCrashAlert()
                    }
                }
                if self.isTelemetryEnabled {
                    self.leanEstimator.ingest(rollRadians: bankRadians, totalGForce: totalG, speedKmh: speed)
                    self.leanAngleDegrees = self.leanEstimator.currentLeanDegrees
                    self.maxLeftLeanDegrees = self.leanEstimator.maxLeftLeanDegrees
                    self.maxRightLeanDegrees = self.leanEstimator.maxRightLeanDegrees
                    self.currentGForce = self.leanEstimator.currentGForce
                    self.maxGForce = self.leanEstimator.maxGForce
                }
            }
        } else if isCrashDetectionEnabled && motionManager.isAccelerometerAvailable && !motionManager.isAccelerometerActive {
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
    }

    func startMonitoring() {
        syncMotionUpdates()
    }

    func stopMonitoring() {
        motionManager.stopDeviceMotionUpdates()
        motionManager.stopAccelerometerUpdates()
        crashEvaluator.reset()
    }

    private static func currentScreenOrientation() -> LeanAngleEstimator.ScreenOrientationKind {
        let sceneOrientation = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })?
            .interfaceOrientation

        if let sceneOrientation {
            switch sceneOrientation {
            case .portraitUpsideDown: return .portraitUpsideDown
            case .landscapeLeft: return .landscapeLeft
            case .landscapeRight: return .landscapeRight
            case .portrait, .unknown: return .portrait
            @unknown default: return .portrait
            }
        }

        switch UIDevice.current.orientation {
        case .portraitUpsideDown: return .portraitUpsideDown
        case .landscapeLeft: return .landscapeRight
        case .landscapeRight: return .landscapeLeft
        default: return .portrait
        }
    }

    func calibrateLeanZero() {
        leanEstimator.calibrateZero(rawRollRadians: lastRawRollRadians)
        leanZeroOffsetDegrees = leanEstimator.zeroOffsetDegrees
        leanAngleDegrees = 0
    }

    func resetRideTelemetryPeaks() {
        leanEstimator.resetSessionPeaks()
        maxLeftLeanDegrees = 0
        maxRightLeanDegrees = 0
        maxGForce = 1.0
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

    func buildETAShareMessage(
        destinationName: String,
        remainingTimeSeconds: TimeInterval,
        remainingDistanceMeters: Double,
        coord: CLLocationCoordinate2D?,
        now: Date = Date()
    ) -> String {
        let dest = destinationName.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetText = dest.isEmpty ? "mi destino" : dest
        let eta = GeoMath.formatETA(remainingSeconds: remainingTimeSeconds, from: now)
        let distText = GeoMath.formatDistance(remainingDistanceMeters)
        let base = "🏍️ Voy en camino a \(targetText) (HimaDash). Llego aprox. \(eta) (\(distText))."
        guard let c = coord, c.latitude.isFinite, c.longitude.isFinite else {
            return base
        }
        let link = String(format: "https://maps.google.com/?q=%.6f,%.6f", c.latitude, c.longitude)
        return "\(base) Ubicación: \(link)"
    }

    func whatsAppETAURL(
        destinationName: String,
        remainingTimeSeconds: TimeInterval,
        remainingDistanceMeters: Double,
        coord: CLLocationCoordinate2D?
    ) -> URL? {
        let message = buildETAShareMessage(
            destinationName: destinationName,
            remainingTimeSeconds: remainingTimeSeconds,
            remainingDistanceMeters: remainingDistanceMeters,
            coord: coord
        )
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
