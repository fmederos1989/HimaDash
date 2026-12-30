import Foundation
import CoreLocation
import UIKit

struct CourseHeadingResolver {
    private(set) var resolvedHeadingDegrees: Double = 0
    private(set) var hasTravelHeading: Bool = false
    private(set) var lastTravelHeadingAt: Date?
    private var hasAnyHeading: Bool = false
    private var anchorCoordinate: CLLocationCoordinate2D?
    private var anchorTimestamp: Date?
    var travelHeadingRetentionSeconds: TimeInterval = 180.0

    static func normalizeDegrees(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0 }
        let normalized = degrees.truncatingRemainder(dividingBy: 360.0)
        return normalized >= 0 ? normalized : normalized + 360.0
    }

    static func shortestSignedDelta(from: Double, to: Double) -> Double {
        guard from.isFinite, to.isFinite else { return 0 }
        let raw = (to - from).truncatingRemainder(dividingBy: 360.0)
        if raw > 180.0 { return raw - 360.0 }
        if raw < -180.0 { return raw + 360.0 }
        return raw
    }

    private static func blendHeading(current: Double, target: Double, alpha: Double) -> Double {
        normalizeDegrees(current + shortestSignedDelta(from: current, to: target) * alpha)
    }

    static func initialRouteBearing(along coordinates: [CLLocationCoordinate2D]) -> Double? {
        guard coordinates.count >= 2 else { return nil }
        let start = coordinates[0]
        guard start.latitude.isFinite, start.longitude.isFinite else { return nil }
        var candidate: CLLocationCoordinate2D?
        for coord in coordinates.dropFirst() {
            guard coord.latitude.isFinite, coord.longitude.isFinite else { continue }
            if GeoMath.haversineDistance(start, coord) >= 5.0 {
                candidate = coord
                break
            }
            if candidate == nil {
                candidate = coord
            }
        }
        guard let target = candidate else { return nil }
        let bearing = GeoMath.bearingDegrees(from: start, to: target)
        guard bearing.isFinite else { return nil }
        return normalizeDegrees(bearing)
    }

    mutating func alignToRouteIfStationary(
        coordinates: [CLLocationCoordinate2D],
        speedKmh: Double,
        at now: Date = Date()
    ) -> Double? {
        guard speedKmh < 5.0, let bearing = Self.initialRouteBearing(along: coordinates) else {
            return nil
        }
        resolvedHeadingDegrees = bearing
        hasTravelHeading = true
        hasAnyHeading = true
        lastTravelHeadingAt = now
        return resolvedHeadingDegrees
    }

    mutating func resetForSimulation(initialBearing: Double? = nil, at now: Date = Date()) {
        anchorCoordinate = nil
        anchorTimestamp = nil
        if let initialBearing, initialBearing.isFinite {
            resolvedHeadingDegrees = Self.normalizeDegrees(initialBearing)
            hasTravelHeading = true
            hasAnyHeading = true
            lastTravelHeadingAt = now
        }
    }

    mutating func resetAfterSimulation() {
        anchorCoordinate = nil
        anchorTimestamp = nil
        hasTravelHeading = false
        lastTravelHeadingAt = nil
    }

    mutating func ingestLocation(
        coordinate: CLLocationCoordinate2D,
        horizontalAccuracy: Double,
        speedKmh: Double,
        course: Double,
        courseAccuracy: Double,
        isSimulating: Bool,
        at timestamp: Date
    ) -> Double {
        if isSimulating {
            if course >= 0 && course.isFinite {
                resolvedHeadingDegrees = Self.normalizeDegrees(course)
                hasTravelHeading = true
                hasAnyHeading = true
                lastTravelHeadingAt = timestamp
            }
            return resolvedHeadingDegrees
        }

        let goodPosition = horizontalAccuracy >= 0 && horizontalAccuracy <= 30.0
        let courseValid = course >= 0 && course.isFinite && (courseAccuracy < 0 || courseAccuracy <= 45.0)
        if courseValid && speedKmh >= 4.0 {
            let target = Self.normalizeDegrees(course)
            if hasTravelHeading && hasAnyHeading {
                let diff = abs(Self.shortestSignedDelta(from: resolvedHeadingDegrees, to: target))
                let alpha: Double = (diff >= 25.0 || speedKmh >= 25.0) ? 0.72 : 0.45
                resolvedHeadingDegrees = Self.blendHeading(current: resolvedHeadingDegrees, target: target, alpha: alpha)
            } else {
                resolvedHeadingDegrees = target
            }
            hasTravelHeading = true
            hasAnyHeading = true
            lastTravelHeadingAt = timestamp
            if goodPosition {
                anchorCoordinate = coordinate
                anchorTimestamp = timestamp
            }
            return resolvedHeadingDegrees
        }

        if goodPosition {
            if let anchor = anchorCoordinate, let anchorTime = anchorTimestamp {
                let dt = timestamp.timeIntervalSince(anchorTime)
                let dist = GeoMath.haversineDistance(anchor, coordinate)
                let minDisplacement = max(5.0, min(14.0, horizontalAccuracy * 0.5))
                if dt > 0 && dt <= 20.0 && dist >= minDisplacement {
                    let impliedSpeedKmh = (dist / dt) * 3.6
                    if (speedKmh >= 3.0 || impliedSpeedKmh >= 2.5) && impliedSpeedKmh <= 260.0 {
                        let derived = Self.normalizeDegrees(GeoMath.bearingDegrees(from: anchor, to: coordinate))
                        if hasTravelHeading && hasAnyHeading {
                            let diff = abs(Self.shortestSignedDelta(from: resolvedHeadingDegrees, to: derived))
                            let alpha: Double = diff >= 25.0 ? 0.75 : 0.55
                            resolvedHeadingDegrees = Self.blendHeading(current: resolvedHeadingDegrees, target: derived, alpha: alpha)
                        } else {
                            resolvedHeadingDegrees = derived
                        }
                        hasTravelHeading = true
                        hasAnyHeading = true
                        lastTravelHeadingAt = timestamp
                        anchorCoordinate = coordinate
                        anchorTimestamp = timestamp
                        return resolvedHeadingDegrees
                    }
                } else if dt < 0 || dt > 20.0 || (speedKmh < 1.5 && dist < 3.0 && dt >= 3.0) {
                    anchorCoordinate = coordinate
                    anchorTimestamp = timestamp
                }
            } else {
                anchorCoordinate = coordinate
                anchorTimestamp = timestamp
            }
        }

        return resolvedHeadingDegrees
    }

    mutating func ingestCompassHeading(
        headingDegrees: Double,
        headingAccuracy: Double,
        speedKmh: Double,
        isNavigating: Bool,
        isSimulating: Bool,
        at now: Date
    ) -> Double? {
        guard !isSimulating,
              headingDegrees >= 0 && headingDegrees.isFinite,
              headingAccuracy >= 0 && headingAccuracy <= 30.0,
              speedKmh < 2.5 else {
            return nil
        }
        if isNavigating && hasTravelHeading {
            return nil
        }
        if hasTravelHeading, let lastTravel = lastTravelHeadingAt {
            let elapsed = now.timeIntervalSince(lastTravel)
            if elapsed >= 0 && elapsed < travelHeadingRetentionSeconds {
                return nil
            }
            hasTravelHeading = false
        }
        let target = Self.normalizeDegrees(headingDegrees)
        if hasAnyHeading {
            resolvedHeadingDegrees = Self.blendHeading(current: resolvedHeadingDegrees, target: target, alpha: 0.35)
        } else {
            resolvedHeadingDegrees = target
            hasAnyHeading = true
        }
        return resolvedHeadingDegrees
    }
}

@MainActor
final class LocationEngine: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var currentLocation: CLLocation?
    @Published var speedKmh: Double = 0
    @Published var courseDegrees: Double = 0
    @Published private(set) var hasReliableTravelHeading: Bool = false
    @Published var altitudeMeters: Double = 0
    @Published var horizontalAccuracy: Double = 999
    @Published var authorizationStatus: CLAuthorizationStatus = .notDetermined
    @Published var isSimulating: Bool = false
    @Published var simulationProgress: Double = 0

    var isNavigationActive: Bool = false
    var onLocationUpdate: ((CLLocation) -> Void)?

    private let manager = CLLocationManager()
    private var isBackgroundEnabled = false
    private var lastRealLocation: CLLocation?
    private var headingResolver = CourseHeadingResolver()
    private var orientationObserver: NSObjectProtocol?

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
        syncHeadingOrientation()
        orientationObserver = NotificationCenter.default.addObserver(
            forName: UIDevice.orientationDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.syncHeadingOrientation()
            }
        }
    }

    deinit {
        if let orientationObserver {
            NotificationCenter.default.removeObserver(orientationObserver)
        }
    }

    private func syncHeadingOrientation() {
        let orientation = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })?
            .interfaceOrientation
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first?
                .interfaceOrientation
            ?? .portrait
        switch orientation {
        case .landscapeLeft:
            manager.headingOrientation = .landscapeRight
        case .landscapeRight:
            manager.headingOrientation = .landscapeLeft
        case .portraitUpsideDown:
            manager.headingOrientation = .portraitUpsideDown
        default:
            manager.headingOrientation = .portrait
        }
    }

    func alignHeadingToRouteIfStationary(_ coordinates: [CLLocationCoordinate2D]) {
        if let aligned = headingResolver.alignToRouteIfStationary(coordinates: coordinates, speedKmh: speedKmh) {
            courseDegrees = aligned
            hasReliableTravelHeading = headingResolver.hasTravelHeading
        }
    }

    func requestPermissionAndStart() {
        let status = manager.authorizationStatus
        authorizationStatus = status
        switch status {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            syncHeadingOrientation()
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
                self.syncHeadingOrientation()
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
        let timestamp = newHeading.timestamp
        Task { @MainActor in
            guard !self.isSimulating else { return }
            let updated = self.headingResolver.ingestCompassHeading(
                headingDegrees: heading,
                headingAccuracy: accuracy,
                speedKmh: self.speedKmh,
                isNavigating: self.isNavigationActive,
                isSimulating: self.isSimulating,
                at: timestamp
            )
            self.hasReliableTravelHeading = self.headingResolver.hasTravelHeading
            if let updated {
                self.courseDegrees = updated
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
        courseDegrees = headingResolver.ingestLocation(
            coordinate: location.coordinate,
            horizontalAccuracy: location.horizontalAccuracy,
            speedKmh: speedKmh,
            course: location.course,
            courseAccuracy: location.courseAccuracy,
            isSimulating: isSimulating,
            at: location.timestamp
        )
        hasReliableTravelHeading = headingResolver.hasTravelHeading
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

        let initialBearing = CourseHeadingResolver.initialRouteBearing(along: dense)
        headingResolver.resetForSimulation(initialBearing: initialBearing)
        hasReliableTravelHeading = headingResolver.hasTravelHeading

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
        let wasSimulating = isSimulating
        simTimer?.invalidate()
        simTimer = nil
        isSimulating = false
        speedKmh = 0
        simPoints.removeAll()
        simIndex = 0
        simulationProgress = 0
        if wasSimulating {
            headingResolver.resetAfterSimulation()
            hasReliableTravelHeading = false
        }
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
