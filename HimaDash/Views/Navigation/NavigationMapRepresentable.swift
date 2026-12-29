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

final class SimRiderAnnotation: NSObject, MKAnnotation {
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
    let isSimulating: Bool
    let isNavigating: Bool
    let activeRoute: MKRoute?
    var gpxCoordinates: [CLLocationCoordinate2D] = []
    let alternateOptions: [RouteOption]
    let selectedOptionID: UUID?
    let cameras: [SpeedCamera]
    let liveTrail: [TrackPoint]
    let mapZoomSpanLevel: Int
    let captureFPS: Int
    let captureSize: CGSize
    let recenterToken: Int
    let onSnapshotCaptured: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView(frame: .zero)
        map.delegate = context.coordinator
        map.overrideUserInterfaceStyle = .dark
        map.mapType = .mutedStandard
        map.showsUserLocation = !isSimulating
        map.showsCompass = false
        map.showsTraffic = true
        map.isRotateEnabled = true
        map.isPitchEnabled = true
        map.pointOfInterestFilter = .includingAll

        let initialCoord = userLocation?.coordinate ?? CLLocationCoordinate2D(latitude: -34.9011, longitude: -56.1645)
        let region = MKCoordinateRegion(center: initialCoord, latitudinalMeters: 1600, longitudinalMeters: 1600)
        map.setRegion(region, animated: false)

        context.coordinator.startSnapshotLoop(for: map)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.parent = self
        map.showsUserLocation = !isSimulating

        // Update simulated rider pin (always aligned to travel heading relative to map camera)
        if isSimulating, let loc = userLocation {
            if let existing = context.coordinator.simPin {
                existing.coordinate = loc.coordinate
                existing.headingDegrees = courseDegrees
            } else {
                let pin = SimRiderAnnotation(coordinate: loc.coordinate, headingDegrees: courseDegrees)
                context.coordinator.simPin = pin
                map.addAnnotation(pin)
            }
            if let pin = context.coordinator.simPin, let view = map.view(for: pin) {
                let angleDeg = courseDegrees - map.camera.heading
                view.transform = CGAffineTransform(rotationAngle: CGFloat(GeoMath.degreesToRadians(angleDeg)))
            }
        } else if let existing = context.coordinator.simPin {
            map.removeAnnotation(existing)
            context.coordinator.simPin = nil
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
        let routeKey = "\(activeRoute?.distance ?? 0)-\(selectedOptionID?.uuidString ?? "none")-\(alternateOptions.count)-\(liveTrail.count)"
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

        // Camera follow behavior
        if context.coordinator.lastRecenterToken != recenterToken {
            context.coordinator.lastRecenterToken = recenterToken
            if let loc = userLocation {
                applyFollowCamera(on: map, center: loc.coordinate, heading: courseDegrees, pitched: isNavigating)
            }
        } else if (isNavigating || isSimulating), let loc = userLocation {
            applyFollowCamera(on: map, center: loc.coordinate, heading: courseDegrees, pitched: true)
        } else if !isNavigating && !alternateOptions.isEmpty && context.coordinator.lastFittedOptionID != selectedOptionID {
            context.coordinator.lastFittedOptionID = selectedOptionID
            if let route = alternateOptions.first(where: { $0.id == selectedOptionID })?.route ?? alternateOptions.first?.route {
                map.setVisibleMapRect(
                    route.polyline.boundingMapRect,
                    edgePadding: UIEdgeInsets(top: 110, left: 48, bottom: 320, right: 48),
                    animated: true
                )
            }
        } else if !context.coordinator.didInitialCenter, let loc = userLocation {
            context.coordinator.didInitialCenter = true
            let region = MKCoordinateRegion(center: loc.coordinate, latitudinalMeters: 1600, longitudinalMeters: 1600)
            map.setRegion(region, animated: true)
        }
    }

    private func applyFollowCamera(on map: MKMapView, center: CLLocationCoordinate2D, heading: Double, pitched: Bool) {
        let distance: CLLocationDistance
        switch mapZoomSpanLevel {
        case 0: distance = 420
        case 2: distance = 1800
        default: distance = 850
        }
        let camera = MKMapCamera(
            lookingAtCenter: center,
            fromDistance: distance,
            pitch: pitched ? 52 : 0,
            heading: pitched ? heading : 0
        )
        map.setCamera(camera, animated: true)
    }

    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) {
        coordinator.stopSnapshotLoop()
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: NavigationMapRepresentable
        var simPin: SimRiderAnnotation?
        var lastCameraSignature = ""
        var lastOverlayKey = ""
        var lastRecenterToken = 0
        var lastFittedOptionID: UUID?
        var didInitialCenter = false
        private var snapshotTimer: Timer?
        private var currentCaptureFPS: Int = 0

        init(_ parent: NavigationMapRepresentable) {
            self.parent = parent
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
                let cropOrigin = CGPoint(
                    x: (map.bounds.width - cropW) * 0.5,
                    y: (map.bounds.height - cropH) * 0.5
                )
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

            if let sim = annotation as? SimRiderAnnotation {
                let id = "SimRider"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: id) ?? MKAnnotationView(annotation: annotation, reuseIdentifier: id)
                let size = CGSize(width: 34, height: 34)
                let img = UIGraphicsImageRenderer(size: size).image { rctx in
                    let ctx = rctx.cgContext
                    ctx.setFillColor(UIColor.black.withAlphaComponent(0.75).cgColor)
                    ctx.fillEllipse(in: CGRect(x: 2, y: 2, width: 30, height: 30))
                    ctx.setStrokeColor(HimaTheme.uiAmber.cgColor)
                    ctx.setLineWidth(2.2)
                    ctx.strokeEllipse(in: CGRect(x: 2, y: 2, width: 30, height: 30))
                    // Golden chevron pointing strictly UP (0° north)
                    ctx.setFillColor(HimaTheme.uiAmber.cgColor)
                    ctx.move(to: CGPoint(x: 17, y: 7))
                    ctx.addLine(to: CGPoint(x: 25, y: 26))
                    ctx.addLine(to: CGPoint(x: 17, y: 21))
                    ctx.addLine(to: CGPoint(x: 9, y: 26))
                    ctx.closePath()
                    ctx.fillPath()
                }
                view.image = img
                view.canShowCallout = false
                view.displayPriority = .required
                let angleDeg = sim.headingDegrees - mapView.camera.heading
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
