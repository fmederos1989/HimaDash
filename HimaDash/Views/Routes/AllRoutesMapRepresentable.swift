import SwiftUI
import MapKit
import CoreLocation

final class TaggedRoutePolyline: MKPolyline {
    var routeID: UUID = UUID()
    var strokeColorHex: String = "#00D4FF"
    var isSelected: Bool = false
    var previewCoords: [CoordinatePoint] = []
}

struct AllRoutesMapRepresentable: UIViewRepresentable {
    let routes: [RideRoute]
    @Binding var selectedRouteID: UUID?
    let fitAllToken: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView(frame: .zero)
        map.delegate = context.coordinator
        map.overrideUserInterfaceStyle = .dark
        map.mapType = .mutedStandard
        map.showsUserLocation = true

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.numberOfTapsRequired = 1
        tap.cancelsTouchesInView = false
        for recognizer in map.gestureRecognizers ?? [] {
            if let existingTap = recognizer as? UITapGestureRecognizer, existingTap.numberOfTapsRequired >= 2 {
                tap.require(toFail: existingTap)
            }
        }
        map.addGestureRecognizer(tap)

        // Default Uruguay region if no routes yet
        let region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: -34.9011, longitude: -56.1645),
            latitudinalMeters: 95_000,
            longitudinalMeters: 95_000
        )
        map.setRegion(region, animated: false)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.parent = self
        let routesSignature = routes.map { "\($0.id.uuidString):\($0.colorHex)" }.joined(separator: "|")

        if context.coordinator.lastRoutesSignature != routesSignature {
            context.coordinator.lastRoutesSignature = routesSignature
            context.coordinator.lastSelectedRouteID = selectedRouteID
            map.removeOverlays(map.overlays)

            var unionRect = MKMapRect.null
            var builtPolylines: [TaggedRoutePolyline] = []

            for route in routes {
                let preview = route.decodePreviewCoordinates()
                guard preview.count >= 2 else { continue }
                var coords = preview.map { $0.clCoordinate }
                let poly = TaggedRoutePolyline(coordinates: &coords, count: coords.count)
                poly.routeID = route.id
                poly.strokeColorHex = route.colorHex
                poly.isSelected = (route.id == selectedRouteID)
                poly.previewCoords = preview
                builtPolylines.append(poly)
                unionRect = unionRect.isNull ? poly.boundingMapRect : unionRect.union(poly.boundingMapRect)
            }

            context.coordinator.polylines = builtPolylines
            let ordered = builtPolylines.filter { !$0.isSelected } + builtPolylines.filter { $0.isSelected }
            if !ordered.isEmpty {
                map.addOverlays(ordered, level: .aboveRoads)
            }

            if !context.coordinator.didAutoFit && !unionRect.isNull {
                context.coordinator.didAutoFit = true
                map.setVisibleMapRect(unionRect, edgePadding: UIEdgeInsets(top: 60, left: 40, bottom: 160, right: 40), animated: false)
            }
        } else if context.coordinator.lastSelectedRouteID != selectedRouteID {
            context.coordinator.lastSelectedRouteID = selectedRouteID
            var selectedPoly: TaggedRoutePolyline?
            for poly in context.coordinator.polylines {
                poly.isSelected = (poly.routeID == selectedRouteID)
                if poly.isSelected {
                    selectedPoly = poly
                }
                if let renderer = map.renderer(for: poly) as? MKPolylineRenderer {
                    let baseColor = UIColor(hex: poly.strokeColorHex)
                    if poly.isSelected {
                        renderer.strokeColor = baseColor
                        renderer.lineWidth = 7.0
                    } else {
                        renderer.strokeColor = baseColor.withAlphaComponent(selectedRouteID == nil ? 0.85 : 0.45)
                        renderer.lineWidth = 4.2
                    }
                    renderer.setNeedsDisplay()
                }
            }
            if let selectedPoly {
                map.removeOverlay(selectedPoly)
                map.addOverlay(selectedPoly, level: .aboveRoads)
            }
        }

        if context.coordinator.lastFitToken != fitAllToken {
            context.coordinator.lastFitToken = fitAllToken
            var unionRect = MKMapRect.null
            for p in context.coordinator.polylines {
                unionRect = unionRect.isNull ? p.boundingMapRect : unionRect.union(p.boundingMapRect)
            }
            if !unionRect.isNull {
                map.setVisibleMapRect(unionRect, edgePadding: UIEdgeInsets(top: 60, left: 40, bottom: 160, right: 40), animated: true)
            }
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: AllRoutesMapRepresentable
        var polylines: [TaggedRoutePolyline] = []
        var lastRoutesSignature = ""
        var lastSelectedRouteID: UUID? = nil
        var lastFitToken = 0
        var didAutoFit = false

        init(_ parent: AllRoutesMapRepresentable) {
            self.parent = parent
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let poly = overlay as? TaggedRoutePolyline else {
                return MKOverlayRenderer(overlay: overlay)
            }
            let r = MKPolylineRenderer(polyline: poly)
            r.lineCap = .round
            r.lineJoin = .round
            let baseColor = UIColor(hex: poly.strokeColorHex)
            if poly.isSelected {
                r.strokeColor = baseColor
                r.lineWidth = 7.0
            } else {
                r.strokeColor = baseColor.withAlphaComponent(parent.selectedRouteID == nil ? 0.85 : 0.45)
                r.lineWidth = 4.2
            }
            return r
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let map = gesture.view as? MKMapView else { return }
            let pt = gesture.location(in: map)
            let coord = map.convert(pt, toCoordinateFrom: map)
            let tapPoint = CoordinatePoint(coord)

            // Scale hit threshold to current map zoom level
            let spanMeters = map.region.span.latitudeDelta * 111_000.0
            let threshold = max(60.0, spanMeters * 0.032)

            var bestID: UUID?
            var bestDist = threshold
            for poly in polylines {
                let d = GeoMath.distanceToPolylineMeters(point: tapPoint, polyline: poly.previewCoords)
                if d < bestDist {
                    bestDist = d
                    bestID = poly.routeID
                }
            }

            parent.selectedRouteID = bestID
        }
    }
}
