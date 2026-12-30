import Foundation
import CoreLocation

@MainActor
final class LocationEngine: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var currentLocation: CLLocation?
    @Published var speedKmh: Double = 0
    @Published var courseDegrees: Double = 0
    @Published var altitudeMeters: Double = 0
    @Published var horizontalAccuracy: Double = 999
    @Published var authorizationStatus: CLAuthorizationStatus = .notDetermined
    @Published var isSimulating: Bool = false
    @Published var simulationProgress: Double = 0

    var onLocationUpdate: ((CLLocation) -> Void)?

    private let manager = CLLocationManager()
    private var isBackgroundEnabled = false
    private var lastRealLocation: CLLocation?

    // Simulation state
    private var simPoints: [CLLocationCoordinate2D] = []
    private var simIndex: Int = 0
    private var simTimer: Timer?
    private var simSpeedKmh: Double = 68.0
    private var simAltitude: Double = 32.0

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.activityType = .automotiveNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
        authorizationStatus = manager.authorizationStatus
    }

    func requestPermissionAndStart() {
        let status = manager.authorizationStatus
        authorizationStatus = status
        switch status {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            manager.startUpdatingLocation()
            manager.startUpdatingHeading()
        default:
            break
        }
    }

    func requestAlwaysPermissionIfNeeded() {
        if manager.authorizationStatus == .authorizedWhenInUse {
            manager.requestAlwaysAuthorization()
        }
    }

    func setBackgroundTrackingEnabled(_ enabled: Bool) {
        guard isBackgroundEnabled != enabled else { return }
        isBackgroundEnabled = enabled
        if manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorizedWhenInUse {
            manager.allowsBackgroundLocationUpdates = enabled
            manager.showsBackgroundLocationIndicator = enabled
        }
    }

    // MARK: - CLLocationManagerDelegate

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorizationStatus = status
            if status == .authorizedWhenInUse || status == .authorizedAlways {
                self.manager.startUpdatingLocation()
                self.manager.startUpdatingHeading()
                if self.isBackgroundEnabled {
                    self.manager.allowsBackgroundLocationUpdates = true
                    self.manager.showsBackgroundLocationIndicator = true
                }
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last(where: {
            $0.horizontalAccuracy >= 0 && abs($0.timestamp.timeIntervalSinceNow) <= 15.0
        }) else { return }
        Task { @MainActor in
            guard !self.isSimulating else { return }
            self.applyLocation(location)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        let heading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        let accuracy = newHeading.headingAccuracy
        Task { @MainActor in
            guard !self.isSimulating else { return }
            if self.speedKmh < 5.0 && heading >= 0 && accuracy >= 0 {
                self.courseDegrees = heading
            }
        }
    }

    private func applyLocation(_ location: CLLocation) {
        currentLocation = location
        horizontalAccuracy = location.horizontalAccuracy
        if location.verticalAccuracy >= 0 && location.altitude.isFinite {
            altitudeMeters = location.altitude
        }

        if location.speed >= 0 && location.speed.isFinite {
            speedKmh = max(0, location.speed * 3.6)
        } else if !isSimulating {
            if let prev = lastRealLocation,
               location.horizontalAccuracy <= 25.0,
               prev.horizontalAccuracy <= 25.0 {
                let dt = location.timestamp.timeIntervalSince(prev.timestamp)
                if dt >= 0.5 && dt <= 5.0 {
                    let derived = (location.distance(from: prev) / dt) * 3.6
                    speedKmh = derived.isFinite ? max(0, min(250.0, derived)) : 0
                } else {
                    speedKmh = 0
                }
            } else {
                speedKmh = 0
            }
        }
        if !isSimulating {
            lastRealLocation = location
        }
        if location.course >= 0 && location.course.isFinite && speedKmh >= 5.0 && (location.courseAccuracy < 0 || location.courseAccuracy <= 45.0) {
            courseDegrees = location.course
        }
        onLocationUpdate?(location)
    }

    // MARK: - Route Demo Simulation

    /// Densifies coordinates to ~18 m steps and rides along them smoothly for testing without a motorcycle.
    func startSimulation(along rawCoords: [CLLocationCoordinate2D], speedKmh: Double = 68.0) {
        stopSimulation()
        guard rawCoords.count >= 2 else { return }

        var dense: [CLLocationCoordinate2D] = []
        dense.reserveCapacity(rawCoords.count * 4)
        for i in 0..<(rawCoords.count - 1) {
            let a = rawCoords[i]
            let b = rawCoords[i + 1]
            let segMeters = GeoMath.haversineDistance(a, b)
            let stepMeters = max(12.0, speedKmh / 3.6 * 0.5)
            let steps = max(1, Int(segMeters / stepMeters))
            for s in 0..<steps {
                let t = Double(s) / Double(steps)
                let lat = a.latitude + (b.latitude - a.latitude) * t
                let lon = a.longitude + (b.longitude - a.longitude) * t
                dense.append(CLLocationCoordinate2D(latitude: lat, longitude: lon))
            }
        }
        if let last = rawCoords.last {
            dense.append(last)
        }

        simPoints = dense
        simIndex = 0
        simSpeedKmh = speedKmh
        simAltitude = 28.0
        isSimulating = true
        simulationProgress = 0

        emitSimulatedTick()
        simTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.emitSimulatedTick()
            }
        }
    }

    func setSimulationSpeed(_ kmh: Double) {
        simSpeedKmh = max(20, min(160, kmh))
    }

    func stopSimulation() {
        simTimer?.invalidate()
        simTimer = nil
        isSimulating = false
        speedKmh = 0
        simPoints.removeAll()
        simIndex = 0
        simulationProgress = 0
    }

    private func emitSimulatedTick() {
        guard isSimulating, !simPoints.isEmpty else { return }
        if simIndex >= simPoints.count {
            stopSimulation()
            return
        }

        let current = simPoints[simIndex]
        let bearing: Double
        if simIndex == simPoints.count - 1 && simIndex > 0 {
            bearing = GeoMath.bearingDegrees(from: simPoints[simIndex - 1], to: current)
        } else {
            let next = simPoints[min(simPoints.count - 1, simIndex + 1)]
            bearing = GeoMath.bearingDegrees(from: current, to: next)
        }

        // Subtle realistic speed variation around cruise speed
        let wave = sin(Double(simIndex) * 0.17) * 9.0
        let instantSpeedKmh = max(18.0, simSpeedKmh + wave)
        simAltitude = max(5.0, simAltitude + sin(Double(simIndex) * 0.11) * 1.4)

        let loc = CLLocation(
            coordinate: current,
            altitude: simAltitude,
            horizontalAccuracy: 4.5,
            verticalAccuracy: 5.0,
            course: bearing,
            speed: instantSpeedKmh / 3.6,
            timestamp: Date()
        )
        applyLocation(loc)
        simulationProgress = Double(simIndex) / Double(max(1, simPoints.count - 1))
        simIndex += 1
    }
}
