import SwiftUI
import MapKit
import CoreLocation

final class RadarAnnotation: NSObject, MKAnnotation {
    let cameraID: UUID
    let coordinate: CLLocationCoordinate2D
    let title: String?
    let subtitle: String?
    let kind: CameraKind
    let speedLimitKmh: Int?

    init(camera: SpeedCamera) {
        self.cameraID = camera.id
        self.coordinate = camera.coordinate
        self.title = camera.name
        self.subtitle = camera.speedLimitKmh.map { "Máxima \($0) km/h" } ?? camera.kind.displayName
        self.kind = camera.kind
        self.speedLimitKmh = camera.speedLimitKmh
    }
}

final class RiderAnnotation: NSObject, MKAnnotation {
    @objc dynamic var coordinate: CLLocationCoordinate2D
    var headingDegrees: Double

    init(coordinate: CLLocationCoordinate2D, headingDegrees: Double) {
        self.coordinate = coordinate
        self.headingDegrees = headingDegrees
    }
}

private final class RiderArrowAnnotationView: MKAnnotationView {
    private static let viewSize: CGFloat = 46

    private static let arrowImage: UIImage = {
        let size = CGSize(width: viewSize, height: viewSize)
        return UIGraphicsImageRenderer(size: size).image { rctx in
            let ctx = rctx.cgContext
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)

            // Grounded soft shadow halo
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 5, color: UIColor.black.withAlphaComponent(0.65).cgColor)
            ctx.setFillColor(UIColor(red: 11/255, green: 18/255, blue: 30/255, alpha: 0.88).cgColor)
            ctx.fillEllipse(in: CGRect(x: 3, y: 3, width: 40, height: 40))
            ctx.restoreGState()

            // Crisp amber outer ring
            ctx.setStrokeColor(HimaTheme.uiAmber.cgColor)
            ctx.setLineWidth(2.6)
            ctx.strokeEllipse(in: CGRect(x: 4, y: 4, width: 38, height: 38))

            // Dual-faceted 3D beveled gold/amber dart pointing strictly UP (0° north)
            let tip = CGPoint(x: center.x, y: 8.5)
            let rightWing = CGPoint(x: 33.5, y: 33.5)
            let notch = CGPoint(x: center.x, y: 26.5)
            let leftWing = CGPoint(x: 12.5, y: 33.5)

            // Left lit facet (#FFE082)
            ctx.move(to: tip)
            ctx.addLine(to: notch)
            ctx.addLine(to: leftWing)
            ctx.closePath()
            ctx.setFillColor(UIColor(red: 255/255, green: 224/255, blue: 130/255, alpha: 1.0).cgColor)
            ctx.fillPath()

            // Right shaded facet (#D98A1A)
            ctx.move(to: tip)
            ctx.addLine(to: rightWing)
            ctx.addLine(to: notch)
            ctx.closePath()
            ctx.setFillColor(UIColor(red: 217/255, green: 138/255, blue: 26/255, alpha: 1.0).cgColor)
            ctx.fillPath()

            // Crisp white specular outline
            ctx.move(to: tip)
            ctx.addLine(to: rightWing)
            ctx.addLine(to: notch)
            ctx.addLine(to: leftWing)
            ctx.closePath()
            ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.95).cgColor)
            ctx.setLineWidth(1.5)
            ctx.setLineJoin(.round)
            ctx.strokePath()
        }
    }()

    private let arrowImageView = UIImageView(image: RiderArrowAnnotationView.arrowImage)

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        let s = Self.viewSize
        frame = CGRect(x: 0, y: 0, width: s, height: s)
        arrowImageView.bounds = CGRect(x: 0, y: 0, width: s, height: s)
        arrowImageView.center = CGPoint(x: bounds.midX, y: bounds.midY)
        arrowImageView.contentMode = .scaleAspectFit
        addSubview(arrowImageView)
        canShowCallout = false
        zPriority = .max
        displayPriority = .required
        backgroundColor = .clear
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let s = Self.viewSize
        arrowImageView.bounds = CGRect(x: 0, y: 0, width: s, height: s)
        arrowImageView.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        arrowImageView.transform = .identity
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateHeading(radians: CGFloat) {
        guard radians.isFinite else { return }
        arrowImageView.transform = CGAffineTransform(rotationAngle: radians)
    }
}

final class WaypointAnnotation: NSObject, MKAnnotation {
    let index: Int
    let name: String
    let coordinate: CLLocationCoordinate2D
    var title: String? { "Parada \(index): \(name)" }

    init(index: Int, waypoint: RouteWaypoint) {
        self.index = index
        self.name = waypoint.name
        self.coordinate = waypoint.coordinate
    }
}

final class DroppedPinAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    var title: String? { "Punto seleccionado" }

    init(coordinate: CLLocationCoordinate2D) {
        self.coordinate = coordinate
    }
}

final class NavPolyline: MKPolyline {
    var role: Role = .primaryRoute
    enum Role {
        case primaryRoute
        case alternateRoute
        case recordingTrail
    }
}

private final class HimaRoutePolylineRenderer: MKPolylineRenderer {
    var isDaySunMode: Bool = false

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        if path == nil {
            createPath()
        }
        guard let cgPath = path else { return }

        let baseWidth = max(1.0 / zoomScale, lineWidth / zoomScale)
        let outerGlow = isDaySunMode
            ? UIColor(red: 30/255, green: 136/255, blue: 255/255, alpha: 0.28)
            : HimaTheme.uiRouteCyan.withAlphaComponent(0.28)
        let casing = isDaySunMode
            ? UIColor(red: 10/255, green: 28/255, blue: 72/255, alpha: 0.90)
            : UIColor(red: 8/255, green: 24/255, blue: 42/255, alpha: 0.92)
        let core = isDaySunMode
            ? UIColor(red: 0/255, green: 85/255, blue: 220/255, alpha: 1.0)
            : HimaTheme.uiRouteCyan
        let highlight = UIColor.white.withAlphaComponent(isDaySunMode ? 0.55 : 0.65)

        context.saveGState()
        context.setLineCap(.round)
        context.setLineJoin(.round)

        let passes: [(UIColor, CGFloat)] = [
            (outerGlow, baseWidth * 2.25),
            (casing, baseWidth * 1.42),
            (core, baseWidth * 1.0),
            (highlight, baseWidth * 0.26)
        ]
        for (color, width) in passes {
            context.addPath(cgPath)
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(width)
            context.strokePath()
        }
        context.restoreGState()
    }
}

struct NavigationMapRepresentable: UIViewRepresentable {
    let userLocation: CLLocation?
    let courseDegrees: Double
    let hasTravelHeading: Bool
    let speedKmh: Double
    let isSimulating: Bool
    let isNavigating: Bool
    let activeRoute: MKRoute?
    let routeGeneration: Int
    var gpxCoordinates: [CLLocationCoordinate2D] = []
    var stitchedRouteCoordinates: [CLLocationCoordinate2D] = []
    var waypoints: [RouteWaypoint] = []
    var droppedPinCoordinate: CLLocationCoordinate2D? = nil
    var isDaySunMode: Bool = false
    let alternateOptions: [RouteOption]
    let selectedOptionID: UUID?
    let cameras: [SpeedCamera]
    let liveTrail: [TrackPoint]
    let mapZoomSpanLevel: Int
    let shouldCaptureSnapshots: Bool
    let captureFPS: Int
    let captureSize: CGSize
    let recenterToken: Int
    let onFollowModeChanged: (Bool) -> Void
    let onSnapshotCaptured: (UIImage?) -> Void
    var onMapLongPress: ((CLLocationCoordinate2D) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    private func makeMapConfiguration(isDaySunMode: Bool, isNavigating: Bool) -> MKStandardMapConfiguration {
        let config = MKStandardMapConfiguration(elevationStyle: .realistic)
        config.emphasisStyle = .default
        config.showsTraffic = true
        if isNavigating {
            config.pointOfInterestFilter = MKPointOfInterestFilter(including: [
                .gasStation,
                .parking,
                .hospital,
                .police,
                .cafe,
                .restroom,
                .hotel
            ])
        } else {
            config.pointOfInterestFilter = .includingAll
        }
        return config
    }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView(frame: .zero)
        map.delegate = context.coordinator
        map.overrideUserInterfaceStyle = isDaySunMode ? .light : .dark
        map.preferredConfiguration = makeMapConfiguration(isDaySunMode: isDaySunMode, isNavigating: isNavigating)
        context.coordinator.lastMapConfigKey = "\(isDaySunMode)-\(isNavigating)"
        map.showsUserLocation = false
        map.showsCompass = false
        map.isScrollEnabled = true
        map.isZoomEnabled = true
        map.isRotateEnabled = true
        map.isPitchEnabled = true

        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleUserMapGesture(_:)))
        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleUserMapGesture(_:)))
        let rotate = UIRotationGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleUserMapGesture(_:)))
        for gesture in [pan, pinch, rotate] {
            gesture.cancelsTouchesInView = false
            gesture.delaysTouchesBegan = false
            gesture.delegate = context.coordinator
            map.addGestureRecognizer(gesture)
        }

        let longPress = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleMapLongPress(_:)))
        longPress.minimumPressDuration = 0.55
        map.addGestureRecognizer(longPress)

        let initialCoord = userLocation?.coordinate ?? CLLocationCoordinate2D(latitude: -34.9011, longitude: -56.1645)
        let region = MKCoordinateRegion(center: initialCoord, latitudinalMeters: 1600, longitudinalMeters: 1600)
        map.setRegion(region, animated: false)

        context.coordinator.ensureSnapshotState(enabled: shouldCaptureSnapshots, fps: captureFPS, for: map)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.parent = self
        map.showsUserLocation = false

        let targetStyle: UIUserInterfaceStyle = isDaySunMode ? .light : .dark
        if map.overrideUserInterfaceStyle != targetStyle {
            map.overrideUserInterfaceStyle = targetStyle
        }
        let configKey = "\(isDaySunMode)-\(isNavigating)"
        if context.coordinator.lastMapConfigKey != configKey {
            context.coordinator.lastMapConfigKey = configKey
            map.preferredConfiguration = makeMapConfiguration(isDaySunMode: isDaySunMode, isNavigating: isNavigating)
        }

        // Always display the golden rider arrow aligned to travel heading relative to map camera
        if let loc = userLocation {
            if let existing = context.coordinator.riderPin {
                existing.coordinate = loc.coordinate
                existing.headingDegrees = courseDegrees
            } else {
                let pin = RiderAnnotation(coordinate: loc.coordinate, headingDegrees: courseDegrees)
                context.coordinator.riderPin = pin
                map.addAnnotation(pin)
            }
        } else if let existing = context.coordinator.riderPin {
            map.removeAnnotation(existing)
            context.coordinator.riderPin = nil
        }

        // Diff camera annotations by ID so unchanged pins don't flicker
        let enabledCameras = cameras.filter { $0.isEnabled }
        let enabledIDs = Set(enabledCameras.map { $0.id })
        let existingPins = map.annotations.compactMap { $0 as? RadarAnnotation }
        let existingIDs = Set(existingPins.map { $0.cameraID })
        if existingIDs != enabledIDs {
            let toRemove = existingPins.filter { !enabledIDs.contains($0.cameraID) }
            if !toRemove.isEmpty {
                map.removeAnnotations(toRemove)
            }
            let toAdd = enabledCameras.filter { !existingIDs.contains($0.id) }.map { RadarAnnotation(camera: $0) }
            if !toAdd.isEmpty {
                map.addAnnotations(toAdd)
            }
        }

        // Sync waypoint annotations
        let wpSignature = waypoints.enumerated().map { "\($0.offset)-\($0.element.id.uuidString)" }.joined(separator: ",")
        if context.coordinator.lastWaypointSignature != wpSignature {
            context.coordinator.lastWaypointSignature = wpSignature
            let oldWPs = map.annotations.compactMap { $0 as? WaypointAnnotation }
            if !oldWPs.isEmpty { map.removeAnnotations(oldWPs) }
            let newWPs = waypoints.enumerated().map { WaypointAnnotation(index: $0.offset + 1, waypoint: $0.element) }
            if !newWPs.isEmpty { map.addAnnotations(newWPs) }
        }

        // Sync long-press dropped pin annotation
        let pinSig = droppedPinCoordinate.map { String(format: "%.5f,%.5f", $0.latitude, $0.longitude) } ?? "none"
        if context.coordinator.lastDroppedPinSignature != pinSig {
            context.coordinator.lastDroppedPinSignature = pinSig
            let oldDropped = map.annotations.compactMap { $0 as? DroppedPinAnnotation }
            if !oldDropped.isEmpty { map.removeAnnotations(oldDropped) }
            if let dropped = droppedPinCoordinate {
                map.addAnnotation(DroppedPinAnnotation(coordinate: dropped))
            }
        }

        // Separate route overlays from recording trail overlays
        let routeKey = "\(routeGeneration)-\(isNavigating)-\(isDaySunMode)-\(activeRoute?.distance ?? 0)-\(selectedOptionID?.uuidString ?? "none")-\(alternateOptions.count)-\(gpxCoordinates.count)-\(stitchedRouteCoordinates.count)-\(waypoints.count)"
        if context.coordinator.lastRouteOverlayKey != routeKey {
            context.coordinator.lastRouteOverlayKey = routeKey
            let routeOverlays = map.overlays.compactMap { $0 as? NavPolyline }.filter { $0.role != .recordingTrail }
            if !routeOverlays.isEmpty {
                map.removeOverlays(routeOverlays)
            }

            // Alternate preview routes
            if !isNavigating {
                for opt in alternateOptions where opt.id != selectedOptionID {
                    var coords = opt.coordinates
                    if coords.count >= 2 {
                        let poly = NavPolyline(coordinates: &coords, count: coords.count)
                        poly.role = .alternateRoute
                        map.addOverlay(poly, level: .aboveRoads)
                    }
                }
            }

            // Primary route (stitched multi-stop, single route, or imported GPX track)
            if stitchedRouteCoordinates.count >= 2 {
                var coords = stitchedRouteCoordinates
                let poly = NavPolyline(coordinates: &coords, count: coords.count)
                poly.role = .primaryRoute
                map.addOverlay(poly, level: .aboveRoads)
            } else if let route = activeRoute ?? alternateOptions.first(where: { $0.id == selectedOptionID })?.route ?? alternateOptions.first?.route {
                let count = route.polyline.pointCount
                var coords = Array(repeating: kCLLocationCoordinate2DInvalid, count: count)
                route.polyline.getCoordinates(&coords, range: NSRange(location: 0, length: count))
                if coords.count >= 2 {
                    let poly = NavPolyline(coordinates: &coords, count: coords.count)
                    poly.role = .primaryRoute
                    map.addOverlay(poly, level: .aboveRoads)
                }
            } else if gpxCoordinates.count >= 2 {
                var coords = gpxCoordinates
                let poly = NavPolyline(coordinates: &coords, count: coords.count)
                poly.role = .primaryRoute
                map.addOverlay(poly, level: .aboveRoads)
            }
        }

        if context.coordinator.lastTrailCount != liveTrail.count {
            context.coordinator.lastTrailCount = liveTrail.count
            let trailOverlays = map.overlays.compactMap { $0 as? NavPolyline }.filter { $0.role == .recordingTrail }
            if !trailOverlays.isEmpty {
                map.removeOverlays(trailOverlays)
            }
            if liveTrail.count >= 2 {
                var coords = liveTrail.map { $0.clCoordinate }
                let poly = NavPolyline(coordinates: &coords, count: coords.count)
                poly.role = .recordingTrail
                map.addOverlay(poly, level: .aboveRoads)
            }
        }

        // Start/pause/retune snapshot loop cleanly based on projection or simulator visibility
        context.coordinator.ensureSnapshotState(enabled: shouldCaptureSnapshots, fps: captureFPS, for: map)

        let useHeadingUp = isNavigating || isSimulating || hasTravelHeading || speedKmh >= 4.0
        let coord = context.coordinator
        if alternateOptions.isEmpty {
            coord.lastFittedOptionID = nil
        }

        // Smart camera follow behavior (never fights user drag/pinch/rotate)
        if coord.lastRecenterToken != recenterToken {
            coord.lastRecenterToken = recenterToken
            coord.lastZoomSpanLevel = mapZoomSpanLevel
            setFollowMode(true, coordinator: coord)
            if let loc = userLocation {
                applyFollowCamera(on: map, center: loc.coordinate, heading: courseDegrees, pitched: isNavigating, useHeadingUp: useHeadingUp, coordinator: coord)
            }
        } else if !coord.lastIsNavigating && isNavigating {
            coord.lastIsNavigating = true
            coord.lastZoomSpanLevel = mapZoomSpanLevel
            setFollowMode(true, coordinator: coord)
            if let loc = userLocation {
                applyFollowCamera(on: map, center: loc.coordinate, heading: courseDegrees, pitched: true, useHeadingUp: true, coordinator: coord)
            }
        } else if coord.lastZoomSpanLevel != mapZoomSpanLevel {
            coord.lastZoomSpanLevel = mapZoomSpanLevel
            if coord.isFollowingUser, let loc = userLocation {
                applyFollowCamera(on: map, center: loc.coordinate, heading: courseDegrees, pitched: isNavigating, useHeadingUp: useHeadingUp, coordinator: coord)
            } else if let cam = map.camera.copy() as? MKMapCamera {
                cam.centerCoordinateDistance = zoomDistance(for: mapZoomSpanLevel, speedKmh: speedKmh)
                map.setCamera(cam, animated: true)
            }
        } else if !isNavigating && !alternateOptions.isEmpty && coord.lastFittedOptionID != selectedOptionID {
            coord.lastFittedOptionID = selectedOptionID
            setFollowMode(false, coordinator: coord)
            if let route = alternateOptions.first(where: { $0.id == selectedOptionID })?.route ?? alternateOptions.first?.route {
                map.setVisibleMapRect(
                    route.polyline.boundingMapRect,
                    edgePadding: UIEdgeInsets(top: 110, left: 48, bottom: 320, right: 48),
                    animated: true
                )
            }
        } else if !coord.didInitialCenter, let loc = userLocation {
            coord.didInitialCenter = true
            setFollowMode(true, coordinator: coord)
            applyFollowCamera(on: map, center: loc.coordinate, heading: courseDegrees, pitched: isNavigating, useHeadingUp: useHeadingUp, coordinator: coord)
        } else if coord.isFollowingUser && !coord.isUserInteracting, let loc = userLocation {
            let movedMeters = coord.lastCameraCenter.map { GeoMath.haversineDistance($0, loc.coordinate) } ?? .infinity
            let desiredCamHeading = useHeadingUp ? courseDegrees : 0
            let headingDiff = coord.lastCameraHeading.map { GeoMath.angularDifference(desiredCamHeading, $0) } ?? .infinity
            let desiredDistance = zoomDistance(for: mapZoomSpanLevel, speedKmh: speedKmh)
            let distanceDiff = coord.lastCameraDistance.map { abs($0 - desiredDistance) } ?? .infinity
            let navChanged = (coord.lastIsNavigating != isNavigating)
            let headingUpChanged = (coord.lastUseHeadingUp != useHeadingUp)
            if movedMeters >= 2.0 || headingDiff >= 1.5 || distanceDiff >= 35.0 || navChanged || headingUpChanged {
                applyFollowCamera(on: map, center: loc.coordinate, heading: courseDegrees, pitched: isNavigating, useHeadingUp: useHeadingUp, coordinator: coord)
            }
        }
        coord.lastIsNavigating = isNavigating
        coord.syncRiderArrowHeading(on: map)
    }

    private func setFollowMode(_ following: Bool, coordinator: Coordinator) {
        guard coordinator.isFollowingUser != following else { return }
        coordinator.isFollowingUser = following
        DispatchQueue.main.async {
            self.onFollowModeChanged(following)
        }
    }

    private func zoomDistance(for level: Int, speedKmh: Double) -> CLLocationDistance {
        let clampedSpeed = max(35.0, min(110.0, speedKmh))
        let t = (clampedSpeed - 35.0) / 75.0
        let baseDistance = 300.0 + t * 380.0
        let factor: Double
        switch level {
        case 0: factor = 0.62
        case 2: factor = 1.75
        case 3: factor = 3.1
        default: factor = 1.0
        }
        return baseDistance * factor
    }

    private func applyFollowCamera(
        on map: MKMapView,
        center: CLLocationCoordinate2D,
        heading: Double,
        pitched: Bool,
        useHeadingUp: Bool,
        coordinator: Coordinator
    ) {
        let distance = zoomDistance(for: mapZoomSpanLevel, speedKmh: speedKmh)
        let target: CLLocationCoordinate2D
        let pitch: CGFloat
        let camHeading: CLLocationDirection

        if useHeadingUp {
            let lookAheadFactor = pitched ? 0.32 : 0.24
            target = GeoMath.offsetCoordinate(from: center, distanceMeters: distance * lookAheadFactor, bearingDegrees: heading)
            pitch = pitched ? 64 : 52
            camHeading = heading
        } else {
            target = center
            pitch = 0
            camHeading = 0
        }

        coordinator.lastCameraCenter = center
        coordinator.lastCameraHeading = camHeading
        coordinator.lastCameraDistance = distance
        coordinator.lastUseHeadingUp = useHeadingUp

        let camera = MKMapCamera(
            lookingAtCenter: target,
            fromDistance: distance,
            pitch: pitch,
            heading: camHeading
        )
        map.setCamera(camera, animated: true)
    }

    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) {
        coordinator.stopSnapshotLoop()
    }

    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        var parent: NavigationMapRepresentable
        var riderPin: RiderAnnotation?
        var lastMapConfigKey = ""
        var lastRouteOverlayKey = ""
        var lastWaypointSignature = ""
        var lastDroppedPinSignature = ""
        var lastTrailCount = -1
        var lastRecenterToken = 0
        var lastFittedOptionID: UUID?
        var didInitialCenter = false
        var isFollowingUser = true
        var isUserInteracting = false
        var lastZoomSpanLevel: Int
        var lastIsNavigating = false
        var lastCameraCenter: CLLocationCoordinate2D?
        var lastCameraHeading: Double? = nil
        var lastCameraDistance: CLLocationDistance? = nil
        var lastUseHeadingUp: Bool? = nil
        private var snapshotTimer: Timer?
        private var currentCaptureFPS: Int = 0

        init(_ parent: NavigationMapRepresentable) {
            self.parent = parent
            self.lastZoomSpanLevel = parent.mapZoomSpanLevel
            self.lastRecenterToken = parent.recenterToken
        }

        deinit {
            stopSnapshotLoop()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        @objc func handleMapLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began, let map = gesture.view as? MKMapView else { return }
            let point = gesture.location(in: map)
            let coord = map.convert(point, toCoordinateFrom: map)
            let feedback = UIImpactFeedbackGenerator(style: .medium)
            feedback.impactOccurred()
            DispatchQueue.main.async {
                self.parent.onMapLongPress?(coord)
            }
        }

        @objc func handleUserMapGesture(_ gesture: UIGestureRecognizer) {
            switch gesture.state {
            case .began, .changed:
                isUserInteracting = true
                if isFollowingUser {
                    isFollowingUser = false
                    DispatchQueue.main.async {
                        self.parent.onFollowModeChanged(false)
                    }
                }
            case .ended, .cancelled, .failed:
                isUserInteracting = false
            default:
                break
            }
        }

        func syncRiderArrowHeading(on mapView: MKMapView) {
            guard let pin = riderPin,
                  let view = mapView.view(for: pin) as? RiderArrowAnnotationView else { return }
            let angleDeg = CourseHeadingResolver.shortestSignedDelta(
                from: mapView.camera.heading,
                to: pin.headingDegrees
            )
            view.updateHeading(radians: CGFloat(GeoMath.degreesToRadians(angleDeg)))
        }

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
            syncRiderArrowHeading(on: mapView)
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            syncRiderArrowHeading(on: mapView)
        }

        func ensureSnapshotState(enabled: Bool, fps: Int, for map: MKMapView) {
            if !enabled {
                if snapshotTimer != nil || currentCaptureFPS != 0 {
                    stopSnapshotLoop()
                    currentCaptureFPS = 0
                    parent.onSnapshotCaptured(nil)
                }
                return
            }
            let clamped = max(1, min(15, fps))
            if currentCaptureFPS != clamped || snapshotTimer == nil {
                startSnapshotLoop(for: map, fps: clamped)
            }
        }

        func startSnapshotLoop(for map: MKMapView, fps: Int = 12) {
            snapshotTimer?.invalidate()
            let clamped = max(1, min(15, fps))
            currentCaptureFPS = clamped
            let interval = 1.0 / Double(clamped)
            snapshotTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self, weak map] _ in
                guard let self else { return }
                // Never invoke UIKit drawHierarchy while locked, backgrounded, or off-window
                guard UIApplication.shared.applicationState == .active,
                      let map,
                      map.window != nil,
                      !map.isHidden,
                      map.alpha > 0.01,
                      map.bounds.width > 40,
                      map.bounds.height > 40 else {
                    self.parent.onSnapshotCaptured(nil)
                    return
                }
                let size = self.parent.captureSize
                let aspect = size.width / max(1, size.height)
                var cropW = map.bounds.width
                var cropH = cropW / aspect
                if cropH > map.bounds.height {
                    cropH = map.bounds.height
                    cropW = cropH * aspect
                }

                var cropOrigin = CGPoint(
                    x: (map.bounds.width - cropW) * 0.5,
                    y: (map.bounds.height - cropH) * 0.5
                )
                if self.isFollowingUser, let loc = self.parent.userLocation {
                    let riderPt = map.convert(loc.coordinate, toPointTo: map)
                    if map.bounds.contains(riderPt) {
                        let desiredX = riderPt.x - cropW * 0.5
                        let desiredY = riderPt.y - cropH * 0.72
                        cropOrigin = CGPoint(
                            x: max(0, min(map.bounds.width - cropW, desiredX)),
                            y: max(0, min(map.bounds.height - cropH, desiredY))
                        )
                    }
                }

                let format = UIGraphicsImageRendererFormat.default()
                format.scale = 1.0
                format.opaque = true
                var drew = false
                let img = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                    let scale = size.width / max(1, cropW)
                    let drawRect = CGRect(
                        x: -cropOrigin.x * scale,
                        y: -cropOrigin.y * scale,
                        width: map.bounds.width * scale,
                        height: map.bounds.height * scale
                    )
                    drew = map.drawHierarchy(in: drawRect, afterScreenUpdates: false)
                }
                self.parent.onSnapshotCaptured(drew ? img : nil)
            }
        }

        func stopSnapshotLoop() {
            snapshotTimer?.invalidate()
            snapshotTimer = nil
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let poly = overlay as? NavPolyline else {
                return MKOverlayRenderer(overlay: overlay)
            }
            if poly.role == .primaryRoute {
                let r = HimaRoutePolylineRenderer(polyline: poly)
                r.isDaySunMode = parent.isDaySunMode
                r.lineWidth = parent.isDaySunMode ? 9.5 : 8.5
                r.lineCap = .round
                r.lineJoin = .round
                return r
            }
            let r = MKPolylineRenderer(polyline: poly)
            r.lineCap = .round
            r.lineJoin = .round
            switch poly.role {
            case .primaryRoute:
                break
            case .alternateRoute:
                r.strokeColor = parent.isDaySunMode ? UIColor(white: 0.35, alpha: 0.72) : UIColor(white: 0.6, alpha: 0.65)
                r.lineWidth = 5.0
                r.lineDashPattern = [8, 6]
            case .recordingTrail:
                r.strokeColor = HimaTheme.uiAmber
                r.lineWidth = 4.5
            }
            return r
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if annotation is MKUserLocation { return nil }

            if let rider = annotation as? RiderAnnotation {
                let id = "RiderArrow"
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? RiderArrowAnnotationView) ?? RiderArrowAnnotationView(annotation: annotation, reuseIdentifier: id)
                view.annotation = rider
                let angleDeg = CourseHeadingResolver.shortestSignedDelta(
                    from: mapView.camera.heading,
                    to: rider.headingDegrees
                )
                view.updateHeading(radians: CGFloat(GeoMath.degreesToRadians(angleDeg)))
                return view
            }

            if let wp = annotation as? WaypointAnnotation {
                let id = "WaypointPin"
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView) ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: id)
                view.annotation = wp
                view.markerTintColor = HimaTheme.uiRouteCyan
                view.glyphText = "\(wp.index)"
                view.glyphImage = nil
                view.canShowCallout = true
                view.displayPriority = .required
                return view
            }

            if let dropped = annotation as? DroppedPinAnnotation {
                let id = "DroppedPin"
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView) ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: id)
                view.annotation = dropped
                view.markerTintColor = HimaTheme.uiAmber
                view.glyphImage = UIImage(systemName: "mappin.and.ellipse")
                view.glyphText = nil
                view.canShowCallout = false
                view.displayPriority = .required
                return view
            }

            if let cluster = annotation as? MKClusterAnnotation {
                let id = "RadarCluster"
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView) ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: id)
                view.annotation = cluster
                view.markerTintColor = HimaTheme.uiAlertRed
                view.glyphText = "\(cluster.memberAnnotations.count)"
                view.glyphImage = nil
                view.displayPriority = .defaultHigh
                view.canShowCallout = true
                return view
            }

            if let radar = annotation as? RadarAnnotation {
                let id = "RadarPin"
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView) ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: id)
                view.annotation = radar
                view.clusteringIdentifier = "HimaCluster-\(radar.kind.category.rawValue)"
                view.markerTintColor = radar.kind.uiColor
                view.glyphImage = UIImage(systemName: radar.kind.systemImage)
                view.glyphText = nil
                if let limit = radar.speedLimitKmh {
                    view.glyphText = "\(limit)"
                }
                view.canShowCallout = true
                view.displayPriority = radar.kind.category == .radar ? .defaultHigh : .defaultLow
                return view
            }
            return nil
        }
    }
}
