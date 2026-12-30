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
    dynamic var coordinate: CLLocationCoordinate2D
    var headingDegrees: Double

    init(coordinate: CLLocationCoordinate2D, headingDegrees: Double) {
        self.coordinate = coordinate
        self.headingDegrees = headingDegrees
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

struct NavigationMapRepresentable: UIViewRepresentable {
    let userLocation: CLLocation?
    let courseDegrees: Double
    let speedKmh: Double
    let isSimulating: Bool
    let isNavigating: Bool
    let activeRoute: MKRoute?
    let routeGeneration: Int
    var gpxCoordinates: [CLLocationCoordinate2D] = []
    let alternateOptions: [RouteOption]
    let selectedOptionID: UUID?
    let cameras: [SpeedCamera]
    let liveTrail: [TrackPoint]
    let mapZoomSpanLevel: Int
    let captureFPS: Int
    let captureSize: CGSize
    let recenterToken: Int
    let onFollowModeChanged: (Bool) -> Void
    let onSnapshotCaptured: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView(frame: .zero)
        map.delegate = context.coordinator
        map.overrideUserInterfaceStyle = .dark
        map.mapType = .mutedStandard
        map.showsUserLocation = false
        map.showsCompass = false
        map.showsTraffic = true
        map.isScrollEnabled = true
        map.isZoomEnabled = true
        map.isRotateEnabled = true
        map.isPitchEnabled = true
        map.pointOfInterestFilter = .includingAll

        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleUserMapGesture(_:)))
        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleUserMapGesture(_:)))
        let rotate = UIRotationGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleUserMapGesture(_:)))
        for gesture in [pan, pinch, rotate] {
            gesture.cancelsTouchesInView = false
            gesture.delaysTouchesBegan = false
            gesture.delegate = context.coordinator
            map.addGestureRecognizer(gesture)
        }

        let initialCoord = userLocation?.coordinate ?? CLLocationCoordinate2D(latitude: -34.9011, longitude: -56.1645)
        let region = MKCoordinateRegion(center: initialCoord, latitudinalMeters: 1600, longitudinalMeters: 1600)
        map.setRegion(region, animated: false)

        context.coordinator.startSnapshotLoop(for: map)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.parent = self
        map.showsUserLocation = false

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
            if let pin = context.coordinator.riderPin, let view = map.view(for: pin) {
                let angleDeg = courseDegrees - map.camera.heading
                view.transform = CGAffineTransform(rotationAngle: CGFloat(GeoMath.degreesToRadians(angleDeg)))
            }
        } else if let existing = context.coordinator.riderPin {
            map.removeAnnotation(existing)
            context.coordinator.riderPin = nil
        }

        // Update camera annotations only when count/IDs change
        let enabledCameras = cameras.filter { $0.isEnabled }
        let camSignature = enabledCameras.map { $0.id.uuidString }.joined(separator: ",")
        if context.coordinator.lastCameraSignature != camSignature {
            context.coordinator.lastCameraSignature = camSignature
            let old = map.annotations.compactMap { $0 as? RadarAnnotation }
            map.removeAnnotations(old)
            let newPins = enabledCameras.map { RadarAnnotation(camera: $0) }
            map.addAnnotations(newPins)
        }

        // Update route + recording trail overlays
        let routeKey = "\(routeGeneration)-\(activeRoute?.distance ?? 0)-\(selectedOptionID?.uuidString ?? "none")-\(alternateOptions.count)-\(liveTrail.count)-\(gpxCoordinates.count)"
        if context.coordinator.lastOverlayKey != routeKey {
            context.coordinator.lastOverlayKey = routeKey
            map.removeOverlays(map.overlays)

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

            // Primary route (or imported GPX track)
            if let route = activeRoute ?? alternateOptions.first(where: { $0.id == selectedOptionID })?.route ?? alternateOptions.first?.route {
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

            // Live recorded trail
            if liveTrail.count >= 2 {
                var coords = liveTrail.map { $0.clCoordinate }
                let poly = NavPolyline(coordinates: &coords, count: coords.count)
                poly.role = .recordingTrail
                map.addOverlay(poly, level: .aboveRoads)
            }
        }

        // Restart snapshot timer only when captureFPS changes
        context.coordinator.ensureSnapshotFPS(captureFPS, for: map)

        let useHeadingUp = isNavigating || isSimulating || speedKmh >= 8.0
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
                cam.centerCoordinateDistance = zoomDistance(for: mapZoomSpanLevel)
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
            let headingDiff = GeoMath.angularDifference(courseDegrees, coord.lastCameraHeading)
            let navChanged = (coord.lastIsNavigating != isNavigating)
            if movedMeters >= 2.0 || headingDiff >= 3.0 || navChanged {
                applyFollowCamera(on: map, center: loc.coordinate, heading: courseDegrees, pitched: isNavigating, useHeadingUp: useHeadingUp, coordinator: coord)
            }
        }
        coord.lastIsNavigating = isNavigating
    }

    private func setFollowMode(_ following: Bool, coordinator: Coordinator) {
        guard coordinator.isFollowingUser != following else { return }
        coordinator.isFollowingUser = following
        DispatchQueue.main.async {
            self.onFollowModeChanged(following)
        }
    }

    private func zoomDistance(for level: Int) -> CLLocationDistance {
        switch level {
        case 0: return 320
        case 2: return 1400
        case 3: return 2800
        default: return 700
        }
    }

    private func applyFollowCamera(
        on map: MKMapView,
        center: CLLocationCoordinate2D,
        heading: Double,
        pitched: Bool,
        useHeadingUp: Bool,
        coordinator: Coordinator
    ) {
        let distance = zoomDistance(for: mapZoomSpanLevel)
        let target: CLLocationCoordinate2D
        let pitch: CGFloat
        let camHeading: CLLocationDirection

        if useHeadingUp {
            target = GeoMath.offsetCoordinate(from: center, distanceMeters: distance * 0.14, bearingDegrees: heading)
            pitch = pitched ? 50 : 32
            camHeading = heading
        } else {
            target = center
            pitch = 0
            camHeading = 0
        }

        coordinator.lastCameraCenter = center
        coordinator.lastCameraHeading = heading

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
        var lastCameraSignature = ""
        var lastOverlayKey = ""
        var lastRecenterToken = 0
        var lastFittedOptionID: UUID?
        var didInitialCenter = false
        var isFollowingUser = true
        var isUserInteracting = false
        var lastZoomSpanLevel: Int
        var lastIsNavigating = false
        var lastCameraCenter: CLLocationCoordinate2D?
        var lastCameraHeading: Double = -999
        private var snapshotTimer: Timer?
        private var currentCaptureFPS: Int = 0

        init(_ parent: NavigationMapRepresentable) {
            self.parent = parent
            self.lastZoomSpanLevel = parent.mapZoomSpanLevel
            self.lastRecenterToken = parent.recenterToken
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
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

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
            if let pin = riderPin, let view = mapView.view(for: pin) {
                let angleDeg = pin.headingDegrees - mapView.camera.heading
                view.transform = CGAffineTransform(rotationAngle: CGFloat(GeoMath.degreesToRadians(angleDeg)))
            }
        }

        func ensureSnapshotFPS(_ fps: Int, for map: MKMapView) {
            let clamped = max(1, min(15, fps))
            if currentCaptureFPS != clamped {
                startSnapshotLoop(for: map, fps: clamped)
            }
        }

        func startSnapshotLoop(for map: MKMapView, fps: Int = 12) {
            snapshotTimer?.invalidate()
            let clamped = max(1, min(15, fps))
            currentCaptureFPS = clamped
            let interval = 1.0 / Double(clamped)
            snapshotTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self, weak map] _ in
                // Never invoke UIKit drawHierarchy while locked/backgrounded (avoids iOS GPU termination!)
                guard UIApplication.shared.applicationState == .active else { return }
                guard let self, let map, map.bounds.width > 40, map.bounds.height > 40 else { return }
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
                        let desiredY = riderPt.y - cropH * 0.58
                        cropOrigin = CGPoint(
                            x: max(0, min(map.bounds.width - cropW, desiredX)),
                            y: max(0, min(map.bounds.height - cropH, desiredY))
                        )
                    }
                }

                let format = UIGraphicsImageRendererFormat.default()
                format.scale = 1.0
                format.opaque = true
                let img = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                    let scale = size.width / max(1, cropW)
                    let drawRect = CGRect(
                        x: -cropOrigin.x * scale,
                        y: -cropOrigin.y * scale,
                        width: map.bounds.width * scale,
                        height: map.bounds.height * scale
                    )
                    map.drawHierarchy(in: drawRect, afterScreenUpdates: false)
                }
                self.parent.onSnapshotCaptured(img)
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
            let r = MKPolylineRenderer(polyline: poly)
            r.lineCap = .round
            r.lineJoin = .round
            switch poly.role {
            case .primaryRoute:
                r.strokeColor = HimaTheme.uiRouteCyan
                r.lineWidth = 7.5
            case .alternateRoute:
                r.strokeColor = UIColor(white: 0.6, alpha: 0.65)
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
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: id) ?? MKAnnotationView(annotation: annotation, reuseIdentifier: id)
                let size = CGSize(width: 38, height: 38)
                let img = UIGraphicsImageRenderer(size: size).image { rctx in
                    let ctx = rctx.cgContext
                    ctx.setFillColor(UIColor.black.withAlphaComponent(0.80).cgColor)
                    ctx.fillEllipse(in: CGRect(x: 2, y: 2, width: 34, height: 34))
                    ctx.setStrokeColor(HimaTheme.uiAmber.cgColor)
                    ctx.setLineWidth(2.6)
                    ctx.strokeEllipse(in: CGRect(x: 2, y: 2, width: 34, height: 34))
                    // Bold golden chevron pointing strictly UP (0° north)
                    ctx.setFillColor(HimaTheme.uiAmber.cgColor)
                    ctx.move(to: CGPoint(x: 19, y: 7))
                    ctx.addLine(to: CGPoint(x: 28, y: 29))
                    ctx.addLine(to: CGPoint(x: 19, y: 23))
                    ctx.addLine(to: CGPoint(x: 10, y: 29))
                    ctx.closePath()
                    ctx.fillPath()
                }
                view.annotation = rider
                view.image = img
                view.canShowCallout = false
                view.zPriority = .max
                view.displayPriority = .required
                let angleDeg = rider.headingDegrees - mapView.camera.heading
                view.transform = CGAffineTransform(rotationAngle: CGFloat(GeoMath.degreesToRadians(angleDeg)))
                return view
            }

            if let radar = annotation as? RadarAnnotation {
                let id = "RadarPin"
                let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView) ?? MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: id)
                view.annotation = radar
                view.markerTintColor = radar.kind.uiColor
                view.glyphImage = UIImage(systemName: radar.kind.systemImage)
                view.glyphText = nil
                if let limit = radar.speedLimitKmh {
                    view.glyphText = "\(limit)"
                }
                view.canShowCallout = true
                view.displayPriority = .defaultHigh
                return view
            }
            return nil
        }
    }
}
