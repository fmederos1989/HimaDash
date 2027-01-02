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
    @EnvironmentObject private var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var points: [TrackPoint] = []
    @State private var samples: [RouteSample] = []
    @State private var sampleCumulativeKm: [Double] = []
    @State private var replaySlider: Double = 0
    @State private var isReplaying = false
    @State private var replaySpeed: Double = 1.0
    @State private var exportedGPXURL: URL?
    @State private var shareCardURL: URL?
    @State private var showEditSheet = false
    @State private var showTrimSheet = false

    private var replayIndex: Int {
        guard points.count > 1 else { return 0 }
        return Int((replaySlider * Double(points.count - 1)).rounded())
    }

    private var currentReplayDistanceKm: Double {
        guard !sampleCumulativeKm.isEmpty else { return 0 }
        let idx = max(0, min(sampleCumulativeKm.count - 1, replayIndex))
        return sampleCumulativeKm[idx]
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

                    // Repeat route forward or reversed in Navigator + Tripper Dash
                    if points.count >= 2 {
                        HStack(spacing: 10) {
                            Button {
                                startFollowing(reversed: false)
                            } label: {
                                Label("Seguir ruta", systemImage: "location.north.fill")
                                    .font(.subheadline.bold())
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(GloveButtonStyle(background: HimaTheme.safeGreen, foreground: .black))

                            Button {
                                startFollowing(reversed: true)
                            } label: {
                                Label("Hacer al revés", systemImage: "arrow.uturn.left")
                                    .font(.subheadline.bold())
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(GloveButtonStyle(background: HimaTheme.bgElevated, foreground: HimaTheme.routeCyan))
                        }
                    }

                    // Animated Replay Scrubber
                    if points.count >= 2 {
                        VStack(spacing: 8) {
                            HStack {
                                Button {
                                    if !isReplaying && replaySlider >= 0.995 {
                                        replaySlider = 0
                                    }
                                    isReplaying.toggle()
                                } label: {
                                    Image(systemName: isReplaying ? "pause.fill" : "play.fill")
                                        .font(.caption.bold())
                                        .foregroundStyle(.black)
                                        .frame(width: 30, height: 30)
                                        .background(HimaTheme.amber)
                                        .clipShape(Circle())
                                }
                                .buttonStyle(.plain)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text("REPLAY DEL RECORRIDO")
                                        .font(.caption2.bold())
                                        .foregroundStyle(HimaTheme.textSecondary)
                                    let pt = points[min(replayIndex, points.count - 1)]
                                    Text("\(Int(pt.speedKmh.rounded())) km/h • \(Int(pt.altitude.rounded())) m • \(String(format: "%.1f", currentReplayDistanceKm)) km")
                                        .font(.caption.bold())
                                        .foregroundStyle(HimaTheme.amber)
                                }
                                Spacer()
                                HStack(spacing: 4) {
                                    ForEach([1.0, 2.0, 5.0], id: \.self) { mult in
                                        let active = replaySpeed == mult
                                        Button("\(Int(mult))×") {
                                            replaySpeed = mult
                                        }
                                        .font(.caption2.bold())
                                        .foregroundStyle(active ? .black : HimaTheme.textPrimary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 4)
                                        .background(active ? HimaTheme.routeCyan : HimaTheme.bgElevated)
                                        .clipShape(Capsule())
                                        .buttonStyle(.plain)
                                    }
                                }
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
                            Chart {
                                ForEach(samples) { s in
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
                                RuleMark(x: .value("km", currentReplayDistanceKm))
                                    .foregroundStyle(HimaTheme.amber)
                                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                            }
                            .frame(height: 150)
                        }
                        .padding(14)
                        .himaCard(cornerRadius: 16)

                        VStack(alignment: .leading, spacing: 8) {
                            Text("PERFIL DE ALTITUD (M S.N.M.)")
                                .font(.caption.bold())
                                .foregroundStyle(HimaTheme.textSecondary)
                            Chart {
                                ForEach(samples) { s in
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
                                RuleMark(x: .value("km", currentReplayDistanceKm))
                                    .foregroundStyle(HimaTheme.routeCyan)
                                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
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

                    // Privacy Trim + Share Card + GPX Export
                    VStack(spacing: 10) {
                        if points.count >= 4 {
                            Button {
                                isReplaying = false
                                showTrimSheet = true
                            } label: {
                                Label("Recortar inicio / fin (privacidad)", systemImage: "scissors")
                                    .font(.subheadline.bold())
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(GloveButtonStyle(background: HimaTheme.bgElevated, foreground: HimaTheme.textPrimary))
                        }

                        if let cardURL = shareCardURL {
                            ShareLink(item: cardURL) {
                                Label("Compartir tarjeta (WhatsApp / IG)", systemImage: "photo.on.rectangle.angled")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(GloveButtonStyle(background: HimaTheme.routeCyan, foreground: .black))
                        }

                        if let url = exportedGPXURL {
                            ShareLink(item: url) {
                                Label("Exportar archivo GPX", systemImage: "square.and.arrow.up")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(GloveButtonStyle(background: HimaTheme.amber, foreground: .black))
                        }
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
                            generateShareCard()
                            showEditSheet = false
                        }
                        .foregroundStyle(HimaTheme.amber)
                    }
                }
            }
        }
        .sheet(isPresented: $showTrimSheet) {
            TrimRouteSheet(route: route, points: points) {
                replaySlider = 0
                loadPointsAndSamples()
                exportedGPXURL = try? GPXService.writeTemporaryGPXFile(for: route)
                generateShareCard()
                appState.showToast("Recorrido recortado")
            }
        }
        .onAppear {
            loadPointsAndSamples()
        }
        .onDisappear {
            isReplaying = false
        }
        .task(id: "\(route.id)-\(points.count)") {
            await Task.yield()
            let url = try? GPXService.writeTemporaryGPXFile(for: route)
            if !Task.isCancelled {
                exportedGPXURL = url
                if points.count >= 2 {
                    generateShareCard()
                }
            }
        }
        .task(id: isReplaying) {
            guard isReplaying else { return }
            while isReplaying && !Task.isCancelled {
                let step = 0.008 * replaySpeed
                if replaySlider + step >= 1.0 {
                    replaySlider = 1.0
                    isReplaying = false
                    break
                }
                replaySlider += step
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
    }

    private func startFollowing(reversed: Bool) {
        let coords = (reversed ? Array(points.reversed()) : points).map(\.clCoordinate)
        guard coords.count >= 2 else { return }
        let title = reversed ? "\(route.name) (vuelta)" : route.name
        appState.navigationEngine.startFollowingGPXTrack(ImportedTrackDTO(name: title, coordinates: coords))
        appState.locationEngine.setBackgroundTrackingEnabled(true)
        appState.prepareRouteOffline(coords: coords)
        appState.selectedTab = 0
        appState.showToast("Siguiendo \(title)")
        dismiss()
    }

    @MainActor
    private func generateShareCard() {
        let view = RideShareCardView(
            name: route.name,
            terrain: route.terrainTag,
            startedAt: route.startedAt,
            distanceText: GeoMath.formatDistance(route.distanceMeters),
            durationText: GeoMath.formatDuration(route.movingDurationSeconds),
            avgSpeedText: "\(Int(route.avgSpeedKmh.rounded())) km/h",
            elevationText: "\(Int(route.elevationGainMeters.rounded())) m",
            maxLeanLeft: route.maxLeftLeanDegrees,
            maxLeanRight: route.maxRightLeanDegrees,
            points: points
        )
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3.0
        guard let image = renderer.uiImage,
              let pngData = image.pngData() else {
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("himadash_rodada_\(route.id.uuidString).png")
        try? pngData.write(to: url, options: .atomic)
        shareCardURL = url
    }

    private func loadPointsAndSamples() {
        let decoded = route.decodeTrackPoints()
        points = decoded

        var cumDistMeters = 0.0
        var built: [RouteSample] = []
        var cumKmList: [Double] = []
        cumKmList.reserveCapacity(decoded.count)
        let strideStep = max(1, decoded.count / 90)
        for i in 0..<decoded.count {
            if i > 0 {
                let prev = decoded[i - 1]
                cumDistMeters += GeoMath.haversineDistance(lat1: prev.lat, lon1: prev.lon, lat2: decoded[i].lat, lon2: decoded[i].lon)
            }
            cumKmList.append(cumDistMeters / 1000.0)
            if i % strideStep == 0 || i == decoded.count - 1 {
                built.append(RouteSample(
                    id: i,
                    distanceKm: cumDistMeters / 1000.0,
                    speedKmh: decoded[i].speedKmh,
                    altitudeM: decoded[i].altitude
                ))
            }
        }
        sampleCumulativeKm = cumKmList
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

private struct TrimRouteSheet: View {
    @Bindable var route: RideRoute
    let points: [TrackPoint]
    let onApplied: () -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var dropStartMeters: Double = 0
    @State private var dropEndMeters: Double = 0

    private let presets: [Double] = [0, 250, 500, 1000, 2000]

    private var totalDistanceMeters: Double {
        guard points.count >= 2 else { return 0 }
        var total = 0.0
        for i in 1..<points.count {
            total += GeoMath.haversineDistance(
                lat1: points[i - 1].lat, lon1: points[i - 1].lon,
                lat2: points[i].lat, lon2: points[i].lon
            )
        }
        return total
    }

    private var maxTrimSingle: Double {
        max(0, totalDistanceMeters * 0.45)
    }

    private var preview: RideRoute.RideTrimPreview? {
        RideRoute.previewTrim(points: points, dropStartMeters: dropStartMeters, dropEndMeters: dropEndMeters)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Recortar inicio (ej. casa)") {
                    Text("\(Int(dropStartMeters.rounded())) m eliminados al inicio")
                        .font(.subheadline.bold())
                        .foregroundStyle(HimaTheme.amber)
                    if maxTrimSingle >= 50 {
                        Slider(value: $dropStartMeters, in: 0...maxTrimSingle, step: 50)
                            .tint(HimaTheme.amber)
                    }
                    presetStrip(current: $dropStartMeters)
                }
                .listRowBackground(HimaTheme.bgCard)

                Section("Recortar final") {
                    Text("\(Int(dropEndMeters.rounded())) m eliminados al final")
                        .font(.subheadline.bold())
                        .foregroundStyle(HimaTheme.routeCyan)
                    if maxTrimSingle >= 50 {
                        Slider(value: $dropEndMeters, in: 0...maxTrimSingle, step: 50)
                            .tint(HimaTheme.routeCyan)
                    }
                    presetStrip(current: $dropEndMeters)
                }
                .listRowBackground(HimaTheme.bgCard)

                Section("Vista previa") {
                    if let preview {
                        HStack {
                            Text("Distancia resultante")
                            Spacer()
                            Text(GeoMath.formatDistance(preview.distanceMeters))
                                .fontWeight(.bold)
                                .foregroundStyle(HimaTheme.safeGreen)
                        }
                        HStack {
                            Text("Puntos GPS")
                            Spacer()
                            Text("\(preview.keptPoints.count) / \(points.count)")
                                .foregroundStyle(HimaTheme.textSecondary)
                        }
                    } else {
                        Text("El recorte es demasiado grande para esta ruta.")
                            .font(.caption.bold())
                            .foregroundStyle(HimaTheme.alertRed)
                    }
                }
                .listRowBackground(HimaTheme.bgCard)
            }
            .scrollContentBackground(.hidden)
            .background(HimaTheme.bgPrimary)
            .navigationTitle("Privacidad / Recortar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Aplicar") {
                        guard route.applyTrim(dropStartMeters: dropStartMeters, dropEndMeters: dropEndMeters) else { return }
                        try? modelContext.save()
                        onApplied()
                        dismiss()
                    }
                    .fontWeight(.bold)
                    .foregroundStyle(HimaTheme.amber)
                    .disabled(preview == nil || (dropStartMeters == 0 && dropEndMeters == 0))
                }
            }
        }
    }

    private func presetStrip(current: Binding<Double>) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(presets.filter { $0 <= maxTrimSingle || $0 == 0 }, id: \.self) { val in
                    let active = abs(current.wrappedValue - val) < 1
                    Button(val >= 1000 ? "\(Int(val / 1000)) km" : "\(Int(val)) m") {
                        current.wrappedValue = val
                    }
                    .font(.caption2.bold())
                    .foregroundStyle(active ? .black : .white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(active ? HimaTheme.amber : HimaTheme.bgElevated)
                    .clipShape(Capsule())
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

private struct RideShareCardView: View {
    let name: String
    let terrain: TerrainTag
    let startedAt: Date
    let distanceText: String
    let durationText: String
    let avgSpeedText: String
    let elevationText: String
    let maxLeanLeft: Double
    let maxLeanRight: Double
    let points: [TrackPoint]

    private var dateLabel: String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "es_UY")
        df.dateStyle = .medium
        return df.string(from: startedAt)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("HIMADASH • HIMALAYAN 450")
                        .font(.system(size: 10, weight: .black))
                        .foregroundStyle(HimaTheme.amber)
                    Text(name)
                        .font(.system(size: 20, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    Text("\(terrain.displayName) • \(dateLabel)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(HimaTheme.textSecondary)
                }
                Spacer()
                Image(systemName: terrain.systemImage)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(terrain.color)
                    .padding(10)
                    .background(terrain.color.opacity(0.16))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            Canvas { context, size in
                guard points.count >= 2 else { return }
                let pad: CGFloat = 18
                var minLat = points[0].lat
                var maxLat = minLat
                var minLon = points[0].lon
                var maxLon = minLon
                for p in points {
                    minLat = min(minLat, p.lat)
                    maxLat = max(maxLat, p.lat)
                    minLon = min(minLon, p.lon)
                    maxLon = max(maxLon, p.lon)
                }
                let midLatRad = ((minLat + maxLat) * 0.5) * .pi / 180.0
                let lonSpan = max(0.0005, (maxLon - minLon) * cos(midLatRad))
                let latSpan = max(0.0005, maxLat - minLat)
                let availW = size.width - pad * 2
                let availH = size.height - pad * 2
                let scale = min(availW / lonSpan, availH / latSpan)
                let offsetX = (size.width - lonSpan * scale) * 0.5
                let offsetY = (size.height - latSpan * scale) * 0.5

                func map(_ pt: TrackPoint) -> CGPoint {
                    let x = offsetX + (pt.lon - minLon) * cos(midLatRad) * scale
                    let y = offsetY + (maxLat - pt.lat) * scale
                    return CGPoint(x: x, y: y)
                }

                // Subtle glow base
                var basePath = Path()
                basePath.move(to: map(points[0]))
                for pt in points.dropFirst() {
                    basePath.addLine(to: map(pt))
                }
                context.stroke(basePath, with: .color(Color(hex: "#00D4FF").opacity(0.22)), style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))

                // Speed-colored trace
                let step = max(1, points.count / 180)
                var prevPt = points[0]
                var i = step
                while i < points.count {
                    let currPt = points[i]
                    var seg = Path()
                    seg.move(to: map(prevPt))
                    seg.addLine(to: map(currPt))
                    let uiCol = SpeedColoredRouteMap.color(forSpeedKmh: currPt.speedKmh)
                    context.stroke(seg, with: .color(Color(uiColor: uiCol)), style: StrokeStyle(lineWidth: 4.0, lineCap: .round, lineJoin: .round))
                    prevPt = currPt
                    i += step
                }
                if let last = points.last {
                    var seg = Path()
                    seg.move(to: map(prevPt))
                    seg.addLine(to: map(last))
                    context.stroke(seg, with: .color(Color(uiColor: SpeedColoredRouteMap.color(forSpeedKmh: last.speedKmh))), style: StrokeStyle(lineWidth: 4.0, lineCap: .round, lineJoin: .round))

                    let startCG = map(points[0])
                    let endCG = map(last)
                    context.fill(Path(ellipseIn: CGRect(x: startCG.x - 5, y: startCG.y - 5, width: 10, height: 10)), with: .color(HimaTheme.safeGreen))
                    context.fill(Path(ellipseIn: CGRect(x: endCG.x - 5, y: endCG.y - 5, width: 10, height: 10)), with: .color(HimaTheme.amber))
                }
            }
            .frame(height: 200)
            .background(Color(hex: "#0F172A"))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(HimaTheme.amber.opacity(0.35), lineWidth: 1))

            HStack(spacing: 8) {
                cardStat(title: "DISTANCIA", value: distanceText)
                cardStat(title: "TIEMPO", value: durationText)
                cardStat(title: "PROMEDIO", value: avgSpeedText)
                cardStat(title: "DESNIVEL +", value: elevationText)
            }

            if maxLeanLeft > 1 || maxLeanRight > 1 {
                HStack {
                    Text("Inclinación máx.")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(HimaTheme.textSecondary)
                    Spacer()
                    Text("IZQ \(Int(maxLeanLeft.rounded()))°  •  DER \(Int(maxLeanRight.rounded()))°")
                        .font(.system(size: 12, weight: .black, design: .rounded))
                        .foregroundStyle(HimaTheme.amber)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(18)
        .frame(width: 380)
        .background(
            LinearGradient(
                colors: [Color(hex: "#0B111E"), Color(hex: "#111A2B")],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
    }

    private func cardStat(title: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 14, weight: .black, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(title)
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(HimaTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
