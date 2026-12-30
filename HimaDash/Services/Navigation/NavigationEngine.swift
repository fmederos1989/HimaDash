import Foundation
import MapKit
import CoreLocation

@MainActor
final class NavigationEngine: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var searchResults: [MKLocalSearchCompletion] = []
    @Published var routeOptions: [RouteOption] = []
    @Published var selectedOptionID: UUID?
    @Published var destinationName: String = ""
    @Published var destinationCoordinate: CLLocationCoordinate2D?

    @Published var isSearchingRoutes: Bool = false
    @Published var isNavigating: Bool = false
    @Published var isFollowingGPXTrack: Bool = false
    @Published var avoidTolls: Bool = false
    @Published var avoidHighways: Bool = false
    @Published var hasArrived: Bool = false
    @Published var searchErrorMessage: String?

    @Published var activeRoute: MKRoute?
    @Published private(set) var activeRouteCoordinates: [CLLocationCoordinate2D] = []
    @Published private(set) var routeGeneration: Int = 0
    @Published var activeGPXCoordinates: [CLLocationCoordinate2D] = []
    @Published var activeStepIndex: Int = 0
    @Published var currentInstruction: String = ""
    @Published var currentManeuver: ManeuverType = .straight
    @Published var distanceToNextTurnMeters: Double = 0
    @Published var remainingDistanceMeters: Double = 0
    @Published var remainingTimeSeconds: TimeInterval = 0

    private let completer = MKLocalSearchCompleter()
    private var voiceService: VoiceAlertService?
    private var currentSegmentIndex: Int = 0
    private var stepCoordinates: [[CLLocationCoordinate2D]] = []
    private var offRouteCount: Int = 0
    private var isRecalculating: Bool = false
    private var announcedStepThresholds: [Int: Set<Int>] = [:]
    private var lastSearchRegion: MKCoordinateRegion?

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    func attach(voiceService: VoiceAlertService) {
        self.voiceService = voiceService
    }

    func updateSearchQuery(_ query: String, near coordinate: CLLocationCoordinate2D?) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            searchResults = []
            return
        }
        if let coord = coordinate {
            let region = MKCoordinateRegion(center: coord, latitudinalMeters: 60_000, longitudinalMeters: 60_000)
            completer.region = region
            lastSearchRegion = region
        }
        completer.queryFragment = trimmed
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let results = completer.results
        Task { @MainActor in
            self.searchResults = results
        }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        Task { @MainActor in
            self.searchResults = []
        }
    }

    func resolveCompletion(_ completion: MKLocalSearchCompletion, from origin: CLLocationCoordinate2D?, cameras: [SpeedCamera], radarEngine: RadarAlertEngine) async {
        let request = MKLocalSearch.Request(completion: completion)
        if let region = lastSearchRegion {
            request.region = region
        }
        isSearchingRoutes = true
        searchErrorMessage = nil
        do {
            let response = try await MKLocalSearch(request: request).start()
            guard let item = response.mapItems.first else {
                searchErrorMessage = "No se encontró el destino."
                isSearchingRoutes = false
                return
            }
            let title = completion.title.isEmpty ? (item.name ?? "Destino") : completion.title
            await calculateRoutes(to: item.placemark.coordinate, name: title, from: origin, cameras: cameras, radarEngine: radarEngine)
        } catch {
            searchErrorMessage = "Error buscando destino: \(error.localizedDescription)"
            isSearchingRoutes = false
        }
    }

    func searchNearestPOI(query: String, from origin: CLLocationCoordinate2D, cameras: [SpeedCamera], radarEngine: RadarAlertEngine) async {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.region = MKCoordinateRegion(center: origin, latitudinalMeters: 25_000, longitudinalMeters: 25_000)
        isSearchingRoutes = true
        searchErrorMessage = nil
        do {
            let response = try await MKLocalSearch(request: request).start()
            let sorted = response.mapItems.sorted { a, b in
                GeoMath.haversineDistance(origin, a.placemark.coordinate) < GeoMath.haversineDistance(origin, b.placemark.coordinate)
            }
            guard let nearest = sorted.first else {
                searchErrorMessage = "No se encontró '\(query)' cerca."
                isSearchingRoutes = false
                return
            }
            await calculateRoutes(to: nearest.placemark.coordinate, name: nearest.name ?? query, from: origin, cameras: cameras, radarEngine: radarEngine)
        } catch {
            searchErrorMessage = "Error buscando '\(query)': \(error.localizedDescription)"
            isSearchingRoutes = false
        }
    }

    func calculateRoutes(
        to destination: CLLocationCoordinate2D,
        name: String,
        from origin: CLLocationCoordinate2D?,
        cameras: [SpeedCamera],
        radarEngine: RadarAlertEngine
    ) async {
        guard let origin else {
            searchErrorMessage = "Esperando señal GPS para trazar la ruta."
            isSearchingRoutes = false
            return
        }

        destinationName = name
        destinationCoordinate = destination
        isSearchingRoutes = true
        searchErrorMessage = nil
        routeOptions = []

        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: origin))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: destination))
        request.transportType = .automobile
        request.requestsAlternateRoutes = true
        if avoidTolls {
            request.tollPreference = .avoid
        }
        if avoidHighways {
            request.highwayPreference = .avoid
        }

        do {
            let response = try await MKDirections(request: request).calculate()
            var built: [RouteOption] = []
            for (idx, route) in response.routes.prefix(3).enumerated() {
                let coords = extractCoords(from: route.polyline)
                let count = radarEngine.countRadars(along: coords, cameras: cameras)
                let label: String
                let subtitle: String
                if idx == 0 {
                    label = "Más rápida"
                    subtitle = route.name.isEmpty ? "Ruta recomendada" : route.name
                } else {
                    label = "Alternativa \(idx)"
                    subtitle = route.name.isEmpty ? "Opción alternativa" : route.name
                }
                built.append(RouteOption(
                    label: label,
                    subtitle: subtitle,
                    route: route,
                    radarsOnRouteCount: count,
                    avoidsTolls: avoidTolls,
                    avoidsHighways: avoidHighways
                ))
            }

            if built.isEmpty {
                searchErrorMessage = "No se encontraron rutas disponibles."
            } else {
                routeOptions = built
                selectedOptionID = built[0].id
            }
        } catch {
            searchErrorMessage = "No se pudo calcular la ruta: \(error.localizedDescription)"
        }
        isSearchingRoutes = false
    }

    var selectedOption: RouteOption? {
        routeOptions.first(where: { $0.id == selectedOptionID }) ?? routeOptions.first
    }

    func startNavigation(option: RouteOption? = nil) {
        guard let chosen = option ?? selectedOption else { return }
        selectedOptionID = chosen.id
        activeRoute = chosen.route
        activeGPXCoordinates = []
        isFollowingGPXTrack = false
        isNavigating = true
        hasArrived = false
        loadRouteGeometry(chosen.route)
        routeGeneration += 1
        offRouteCount = 0
        announcedStepThresholds.removeAll()

        remainingDistanceMeters = chosen.route.distance
        remainingTimeSeconds = chosen.route.expectedTravelTime
        refreshCurrentStepUI()

        let etaText = GeoMath.formatDuration(chosen.route.expectedTravelTime)
        voiceService?.speak("Iniciando ruta hacia \(destinationName). Tiempo estimado \(etaText).", force: true)
    }

    func startFollowingGPXTrack(_ track: ImportedTrackDTO) {
        guard track.coordinates.count >= 2 else { return }
        activeRoute = nil
        routeOptions = []
        selectedOptionID = nil
        activeGPXCoordinates = track.coordinates
        activeRouteCoordinates = track.coordinates
        stepCoordinates = []
        currentSegmentIndex = 0
        activeStepIndex = 0
        destinationName = track.name
        destinationCoordinate = track.coordinates.last
        isFollowingGPXTrack = true
        isNavigating = true
        hasArrived = false
        routeGeneration += 1
        currentManeuver = .straight
        currentInstruction = "Siguiendo GPX: \(track.name)"
        var totalDist = 0.0
        for i in 0..<(track.coordinates.count - 1) {
            totalDist += GeoMath.haversineDistance(track.coordinates[i], track.coordinates[i + 1])
        }
        remainingDistanceMeters = totalDist
        remainingTimeSeconds = totalDist / 13.8
        voiceService?.speak("Siguiendo traza GPX \(track.name).", force: true)
    }

    func stopNavigation() {
        isNavigating = false
        isFollowingGPXTrack = false
        hasArrived = false
        activeRoute = nil
        activeRouteCoordinates = []
        activeGPXCoordinates = []
        stepCoordinates = []
        currentSegmentIndex = 0
        activeStepIndex = 0
        routeOptions = []
        selectedOptionID = nil
        destinationCoordinate = nil
        currentInstruction = ""
        distanceToNextTurnMeters = 0
        remainingDistanceMeters = 0
        remainingTimeSeconds = 0
        offRouteCount = 0
        announcedStepThresholds.removeAll()
        routeGeneration += 1
    }

    func updateProgress(location: CLLocation, cameras: [SpeedCamera], radarEngine: RadarAlertEngine) {
        if isFollowingGPXTrack && activeGPXCoordinates.count >= 2 {
            let coord = location.coordinate
            let offDist = GeoMath.distanceToPolylineMeters(point: coord, polyline: activeGPXCoordinates)
            if offDist > 60.0 {
                offRouteCount += 1
                if offRouteCount == 4 {
                    voiceService?.speak("Te saliste de la traza GPX. Volvé al camino marcado.")
                }
            } else {
                offRouteCount = 0
            }
            if let dest = destinationCoordinate {
                let d = GeoMath.haversineDistance(coord, dest)
                remainingDistanceMeters = d
                remainingTimeSeconds = d / max(8.0, location.speed > 2 ? location.speed : 12.0)
                if d < 45.0 {
                    hasArrived = true
                    isNavigating = false
                    isFollowingGPXTrack = false
                    voiceService?.speak("Completaste la traza GPX \(destinationName).", force: true)
                }
            }
            return
        }
        guard isNavigating, let route = activeRoute else { return }

        let coord = location.coordinate
        let allSteps = route.steps
        guard !allSteps.isEmpty else { return }

        if stepCoordinates.count != allSteps.count {
            loadRouteGeometry(route)
        }

        // Check arrival
        if let dest = destinationCoordinate, GeoMath.haversineDistance(coord, dest) < 40.0 {
            hasArrived = true
            currentManeuver = .arrive
            currentInstruction = "Llegaste a \(destinationName)"
            distanceToNextTurnMeters = 0
            remainingDistanceMeters = 0
            remainingTimeSeconds = 0
            voiceService?.speak("Llegaste a tu destino: \(destinationName)", force: true)
            isNavigating = false
            return
        }

        // Track rider along current step segment (maneuver of activeStepIndex occurs at END of currentSegmentIndex)
        let clampedSeg = min(currentSegmentIndex, allSteps.count - 1)
        var currentSegInfo = GeoMath.remainingDistanceAlongPolyline(from: coord, polyline: stepCoordinates[clampedSeg])

        if currentSegInfo.remainingMeters < 25.0 && currentSegmentIndex < allSteps.count - 1 {
            currentSegmentIndex += 1
            let nextSeg = min(currentSegmentIndex, allSteps.count - 1)
            currentSegInfo = GeoMath.remainingDistanceAlongPolyline(from: coord, polyline: stepCoordinates[nextSeg])
        } else if currentSegmentIndex < allSteps.count - 1 {
            let maxLookahead = min(allSteps.count - 1, currentSegmentIndex + 3)
            var bestIdx: Int?
            var bestInfo = currentSegInfo
            for j in (currentSegmentIndex + 1)...maxLookahead {
                let jInfo = GeoMath.remainingDistanceAlongPolyline(from: coord, polyline: stepCoordinates[j])
                if jInfo.closestDistanceMeters < 35.0 &&
                    jInfo.closestDistanceMeters + 8.0 < currentSegInfo.closestDistanceMeters &&
                    jInfo.closestDistanceMeters < bestInfo.closestDistanceMeters {
                    bestIdx = j
                    bestInfo = jInfo
                }
            }
            if let bestIdx {
                currentSegmentIndex = bestIdx
                currentSegInfo = bestInfo
            }
        }

        activeStepIndex = allSteps.count > 1 ? min(currentSegmentIndex + 1, allSteps.count - 1) : 0
        refreshCurrentStepUI()

        if currentSegmentIndex < allSteps.count - 1 {
            distanceToNextTurnMeters = currentSegInfo.remainingMeters
            var remDist = distanceToNextTurnMeters
            for i in activeStepIndex..<allSteps.count {
                remDist += allSteps[i].distance
            }
            remainingDistanceMeters = remDist
        } else {
            let lastEnd = destinationCoordinate ?? endCoordinate(of: allSteps[allSteps.count - 1].polyline)
            let distToDest = lastEnd.map { GeoMath.haversineDistance(coord, $0) } ?? currentSegInfo.remainingMeters
            distanceToNextTurnMeters = distToDest
            remainingDistanceMeters = distToDest
        }

        let avgSpeedMps = max(8.0, route.distance / max(1.0, route.expectedTravelTime))
        remainingTimeSeconds = remainingDistanceMeters / avgSpeedMps

        // Voice turn prompts at 500m, 150m, and 50m ("Ahora")
        var spoken = announcedStepThresholds[activeStepIndex] ?? []
        if distanceToNextTurnMeters <= 520 && distanceToNextTurnMeters > 220 && !spoken.contains(500) {
            spoken.insert(500)
            announcedStepThresholds[activeStepIndex] = spoken
            voiceService?.speak("En 500 metros, \(currentInstruction)")
        } else if distanceToNextTurnMeters <= 160 && distanceToNextTurnMeters > 55 && !spoken.contains(150) {
            spoken.insert(150)
            announcedStepThresholds[activeStepIndex] = spoken
            voiceService?.speak("En 150 metros, \(currentInstruction)")
        } else if distanceToNextTurnMeters <= 55 && currentManeuver != .straight && !spoken.contains(50) {
            spoken.insert(50)
            announcedStepThresholds[activeStepIndex] = spoken
            voiceService?.speak("Ahora, \(currentInstruction)")
        }

        // Off-route detection using cached polyline
        let offDist = GeoMath.distanceToPolylineMeters(point: coord, polyline: activeRouteCoordinates)
        if offDist > 65.0 {
            offRouteCount += 1
            if offRouteCount >= 4 && !isRecalculating, let dest = destinationCoordinate {
                offRouteCount = 0
                isRecalculating = true
                voiceService?.speak("Recalculando ruta", force: true)
                Task {
                    await calculateRoutes(to: dest, name: destinationName, from: coord, cameras: cameras, radarEngine: radarEngine)
                    if let first = routeOptions.first {
                        activeRoute = first.route
                        selectedOptionID = first.id
                        loadRouteGeometry(first.route)
                        announcedStepThresholds.removeAll()
                        refreshCurrentStepUI()
                    }
                    isRecalculating = false
                }
            }
        } else {
            offRouteCount = 0
        }
    }

    private func loadRouteGeometry(_ route: MKRoute) {
        activeRouteCoordinates = extractCoords(from: route.polyline)
        stepCoordinates = route.steps.map { extractCoords(from: $0.polyline) }
        currentSegmentIndex = 0
        activeStepIndex = route.steps.count > 1 ? 1 : 0
    }

    private func refreshCurrentStepUI() {
        guard let route = activeRoute, !route.steps.isEmpty else { return }
        let step = route.steps[min(activeStepIndex, route.steps.count - 1)]
        let raw = step.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        currentInstruction = raw.isEmpty ? "Continuá por la ruta" : raw
        currentManeuver = ManeuverType.parse(from: currentInstruction)
    }

    private func endCoordinate(of polyline: MKPolyline) -> CLLocationCoordinate2D? {
        guard polyline.pointCount > 0 else { return nil }
        var coord = kCLLocationCoordinate2DInvalid
        polyline.getCoordinates(&coord, range: NSRange(location: polyline.pointCount - 1, length: 1))
        return CLLocationCoordinate2DIsValid(coord) ? coord : nil
    }

    private func extractCoords(from polyline: MKPolyline) -> [CLLocationCoordinate2D] {
        let count = polyline.pointCount
        guard count > 0 else { return [] }
        var coords = Array(repeating: kCLLocationCoordinate2DInvalid, count: count)
        polyline.getCoordinates(&coords, range: NSRange(location: 0, length: count))
        return coords
    }
}
