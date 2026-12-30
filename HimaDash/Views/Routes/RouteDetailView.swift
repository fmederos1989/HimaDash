import SwiftUI
import MapKit
import Charts
import SwiftData

private struct RouteSample: Identifiable {
    let id: Int
    let distanceKm: Double
    let speedKmh: Double
    let altitudeM: Double
}

final class SpeedSegmentPolyline: MKPolyline {
    var segmentColor: UIColor = HimaTheme.uiRouteCyan
}

private struct SpeedColoredRouteMap: UIViewRepresentable {
    let points: [TrackPoint]
    let replayIndex: Int

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView(frame: .zero)
        map.delegate = context.coordinator
        map.overrideUserInterfaceStyle = .dark
        map.mapType = .mutedStandard
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        if !context.coordinator.loaded && points.count >= 2 {
            context.coordinator.loaded = true
            var unionRect = MKMapRect.null
            var overlays: [SpeedSegmentPolyline] = []

            var currentBucket = Self.bucket(forSpeedKmh: points[0].speedKmh)
            var bucketCoords: [CLLocationCoordinate2D] = [points[0].clCoordinate]

            func flushSegment(bucket: Int, coords: [CLLocationCoordinate2D]) {
                guard coords.count >= 2 else { return }
                var mutable = coords
                let poly = SpeedSegmentPolyline(coordinates: &mutable, count: mutable.count)
                poly.segmentColor = Self.color(forBucket: bucket)
                overlays.append(poly)
                unionRect = unionRect.isNull ? poly.boundingMapRect : unionRect.union(poly.boundingMapRect)
            }

            for i in 1..<points.count {
                let pt = points[i]
                let b = Self.bucket(forSpeedKmh: pt.speedKmh)
                bucketCoords.append(pt.clCoordinate)
                if b != currentBucket || bucketCoords.count >= 200 {
                    flushSegment(bucket: currentBucket, coords: bucketCoords)
                    currentBucket = b
                    bucketCoords = [pt.clCoordinate]
                }
            }
            flushSegment(bucket: currentBucket, coords: bucketCoords)

            if !overlays.isEmpty {
                map.addOverlays(overlays, level: .aboveRoads)
            }
            if !unionRect.isNull {
                map.setVisibleMapRect(unionRect, edgePadding: UIEdgeInsets(top: 32, left: 28, bottom: 32, right: 28), animated: false)
            }
        }

        // Update replay marker
        let clamped = max(0, min(points.count - 1, replayIndex))
        if !points.isEmpty {
            let coord = points[clamped].clCoordinate
            if let marker = context.coordinator.replayPin {
                marker.coordinate = coord
            } else {
                let marker = MKPointAnnotation()
                marker.coordinate = coord
                marker.title = "Posición"
                context.coordinator.replayPin = marker
                map.addAnnotation(marker)
            }
        }
    }

    static func bucket(forSpeedKmh speed: Double) -> Int {
        if speed < 40 { return 0 }  // Green city
        if speed < 85 { return 1 }  // Amber cruise
        if speed < 115 { return 2 } // Orange fast
        return 3                    // Red top speed
    }

    static func color(forBucket bucket: Int) -> UIColor {
        switch bucket {
        case 0: return UIColor(hex: "#30D158")
        case 1: return UIColor(hex: "#F5A623")
        case 2: return UIColor(hex: "#FF9500")
        default: return UIColor(hex: "#FF3B30")
        }
    }

    static func color(forSpeedKmh speed: Double) -> UIColor {
        color(forBucket: bucket(forSpeedKmh: speed))
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var loaded = false
        var replayPin: MKPointAnnotation?

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let poly = overlay as? SpeedSegmentPolyline else {
                return MKOverlayRenderer(overlay: overlay)
            }
            let r = MKPolylineRenderer(polyline: poly)
            r.strokeColor = poly.segmentColor
            r.lineWidth = 5.5
            r.lineCap = .round
            r.lineJoin = .round
            return r
        }
    }
}

struct RouteDetailView: View {
    @Bindable var route: RideRoute
    @Environment(\.modelContext) private var modelContext

    @State private var points: [TrackPoint] = []
    @State private var samples: [RouteSample] = []
    @State private var replaySlider: Double = 0
    @State private var exportedGPXURL: URL?
    @State private var showEditSheet = false

    private var replayIndex: Int {
        guard points.count > 1 else { return 0 }
        return Int((replaySlider * Double(points.count - 1)).rounded())
    }

    var body: some View {
        ZStack {
            HimaTheme.bgPrimary.ignoresSafeArea()

            ScrollView {
                VStack(spacing: 16) {
                    // Speed-colored interactive map
                    SpeedColoredRouteMap(points: points, replayIndex: replayIndex)
                        .frame(height: 290)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .stroke(HimaTheme.borderSubtle, lineWidth: 1)
                        )

                    // Replay Scrubber
                    if points.count >= 2 {
                        VStack(spacing: 6) {
                            HStack {
                                Text("REPLAY DEL RECORRIDO")
                                    .font(.caption.bold())
                                    .foregroundStyle(HimaTheme.textSecondary)
                                Spacer()
                                let pt = points[min(replayIndex, points.count - 1)]
                                Text("\(Int(pt.speedKmh.rounded())) km/h • \(Int(pt.altitude.rounded())) m")
                                    .font(.caption.bold())
                                    .foregroundStyle(HimaTheme.amber)
                            }
                            Slider(value: $replaySlider, in: 0...1)
                                .tint(HimaTheme.amber)
                        }
                        .padding(14)
                        .himaCard(cornerRadius: 16)
                    }

                    // Stats Grid
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        detailStat(title: "Distancia", value: GeoMath.formatDistance(route.distanceMeters))
                        detailStat(title: "Tiempo", value: GeoMath.formatDuration(route.movingDurationSeconds))
                        detailStat(title: "Terreno", value: route.terrainTag.displayName)
                        detailStat(title: "Vel. Máx.", value: "\(Int(route.maxSpeedKmh.rounded())) km/h")
                        detailStat(title: "Vel. Prom.", value: "\(Int(route.avgSpeedKmh.rounded())) km/h")
                        detailStat(title: "Desnivel +", value: "\(Int(route.elevationGainMeters.rounded())) m")
                    }

                    if route.maxLeftLeanDegrees > 1 || route.maxRightLeanDegrees > 1 || route.maxGForce > 1.05 {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                            detailStat(title: "Inclin. Izq.", value: "\(Int(route.maxLeftLeanDegrees.rounded()))°")
                            detailStat(title: "Inclin. Der.", value: "\(Int(route.maxRightLeanDegrees.rounded()))°")
                            detailStat(title: "Fuerza G Máx.", value: String(format: "%.2f G", route.maxGForce))
                        }
                    }

                    // Speed Profile Chart
                    if samples.count >= 2 {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("PERFIL DE VELOCIDAD (KM/H)")
                                .font(.caption.bold())
                                .foregroundStyle(HimaTheme.textSecondary)
                            Chart(samples) { s in
                                LineMark(
                                    x: .value("km", s.distanceKm),
                                    y: .value("km/h", s.speedKmh)
                                )
                                .foregroundStyle(HimaTheme.routeCyan)
                                AreaMark(
                                    x: .value("km", s.distanceKm),
                                    y: .value("km/h", s.speedKmh)
                                )
                                .foregroundStyle(HimaTheme.routeCyan.opacity(0.18))
                            }
                            .frame(height: 150)
                        }
                        .padding(14)
                        .himaCard(cornerRadius: 16)

                        VStack(alignment: .leading, spacing: 8) {
                            Text("PERFIL DE ALTITUD (M S.N.M.)")
                                .font(.caption.bold())
                                .foregroundStyle(HimaTheme.textSecondary)
                            Chart(samples) { s in
                                AreaMark(
                                    x: .value("km", s.distanceKm),
                                    y: .value("m", s.altitudeM)
                                )
                                .foregroundStyle(HimaTheme.amber.opacity(0.28))
                                LineMark(
                                    x: .value("km", s.distanceKm),
                                    y: .value("m", s.altitudeM)
                                )
                                .foregroundStyle(HimaTheme.amber)
                            }
                            .frame(height: 140)
                        }
                        .padding(14)
                        .himaCard(cornerRadius: 16)
                    }

                    if !route.notes.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("NOTAS")
                                .font(.caption.bold())
                                .foregroundStyle(HimaTheme.textSecondary)
                            Text(route.notes)
                                .font(.subheadline)
                                .foregroundStyle(HimaTheme.textPrimary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .himaCard(cornerRadius: 16)
                    }

                    if let url = exportedGPXURL {
                        ShareLink(item: url) {
                            Label("Exportar archivo GPX", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(GloveButtonStyle(background: HimaTheme.amber, foreground: .black))
                    }
                }
                .padding()
            }
        }
        .navigationTitle(route.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Editar") { showEditSheet = true }
                    .foregroundStyle(HimaTheme.amber)
            }
        }
        .sheet(isPresented: $showEditSheet) {
            NavigationStack {
                Form {
                    TextField("Nombre", text: $route.name)
                    Picker("Terreno", selection: Binding(
                        get: { route.terrainTag },
                        set: { route.terrainTag = $0 }
                    )) {
                        ForEach(TerrainTag.allCases) { tag in
                            Text(tag.displayName).tag(tag)
                        }
                    }
                    TextField("Notas de viaje", text: $route.notes, axis: .vertical)
                        .lineLimit(3...6)
                }
                .scrollContentBackground(.hidden)
                .background(HimaTheme.bgPrimary)
                .navigationTitle("Editar ruta")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Listo") {
                            try? modelContext.save()
                            exportedGPXURL = try? GPXService.writeTemporaryGPXFile(for: route)
                            showEditSheet = false
                        }
                        .foregroundStyle(HimaTheme.amber)
                    }
                }
            }
        }
        .onAppear {
            loadPointsAndSamples()
        }
        .task(id: route.id) {
            await Task.yield()
            let url = try? GPXService.writeTemporaryGPXFile(for: route)
            if !Task.isCancelled {
                exportedGPXURL = url
            }
        }
    }

    private func loadPointsAndSamples() {
        let decoded = route.decodeTrackPoints()
        points = decoded

        var cumDistMeters = 0.0
        var built: [RouteSample] = []
        let strideStep = max(1, decoded.count / 90)
        for i in 0..<decoded.count {
            if i > 0 {
                let prev = decoded[i - 1]
                cumDistMeters += GeoMath.haversineDistance(lat1: prev.lat, lon1: prev.lon, lat2: decoded[i].lat, lon2: decoded[i].lon)
            }
            if i % strideStep == 0 || i == decoded.count - 1 {
                built.append(RouteSample(
                    id: i,
                    distanceKm: cumDistMeters / 1000.0,
                    speedKmh: decoded[i].speedKmh,
                    altitudeM: decoded[i].altitude
                ))
            }
        }
        samples = built
    }

    private func detailStat(title: String, value: String) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.system(size: 16, weight: .black, design: .rounded))
                .foregroundStyle(HimaTheme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(title)
                .font(.caption2)
                .foregroundStyle(HimaTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .himaCard(cornerRadius: 14)
    }
}
