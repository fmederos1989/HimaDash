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
    @Published var waypoints: [RouteWaypoint] = []
    @Published private(set) var activeLegIndex: Int = 0
    @Published private(set) var activeLegDestinationName: String = ""

    @Published var isSearchingRoutes: Bool = false
    @Published var isNavigating: Bool = false
    @Published var isFollowingGPXTrack: Bool = false
    @Published var avoidTolls: Bool = false
    @Published var avoidHighways: Bool = false
    @Published var preferScenicCurvyRoutes: Bool = false
    @Published var fuelStopsOnRoute: [RouteFuelStop] = []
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
    private var legRoutes: [MKRoute] = []
    private var legDestinationNames: [String] = []
    private var legDestinationCoordinates: [CLLocationCoordinate2D] = []
    private var offRouteCount: Int = 0
    private var isRecalculating: Bool = false
    private var recalculationTask: Task<Void, Never>?
    private var recalculationToken: Int = 0
    private var lastRecalculationAt: Date = .distantPast
    private var searchRequestToken: Int = 0
    private var fuelSearchToken: Int = 0
    private var gpxTotalDistanceMeters: Double = 0
    private var gpxMaxProgressFraction: Double = 0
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
            completer.cancel()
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
        searchRequestToken += 1
        let token = searchRequestToken
        let request = MKLocalSearch.Request(completion: completion)
        if let region = lastSearchRegion {
            request.region = region
        }
        isSearchingRoutes = true
        searchErrorMessage = nil
        do {
            let response = try await MKLocalSearch(request: request).start()
            guard token == searchRequestToken else { return }
            guard let item = response.mapItems.first else {
                searchErrorMessage = "No se encontró el destino."
                isSearchingRoutes = false
                return
            }
            let title = completion.title.isEmpty ? (item.name ?? "Destino") : completion.title
            waypoints = []
            await calculateRoutes(to: item.placemark.coordinate, name: title, from: origin, cameras: cameras, radarEngine: radarEngine, requestToken: token)
        } catch {
            guard token == searchRequestToken else { return }
            searchErrorMessage = "Error buscando destino: \(error.localizedDescription)"
            isSearchingRoutes = false
        }
    }

    func resolveCompletionForWaypoint(_ completion: MKLocalSearchCompletion, from origin: CLLocationCoordinate2D?, cameras: [SpeedCamera], radarEngine: RadarAlertEngine) async {
        let request = MKLocalSearch.Request(completion: completion)
        if let region = lastSearchRegion {
            request.region = region
        }
        do {
            let response = try await MKLocalSearch(request: request).start()
            guard let item = response.mapItems.first else {
                searchErrorMessage = "No se encontró la parada."
                return
            }
            let title = completion.title.isEmpty ? (item.name ?? "Parada") : completion.title
            await addWaypoint(RouteWaypoint(name: title, coordinate: item.placemark.coordinate), from: origin, cameras: cameras, radarEngine: radarEngine)
        } catch {
            searchErrorMessage = "Error buscando parada: \(error.localizedDescription)"
        }
    }

    func searchNearestPOI(query: String, from origin: CLLocationCoordinate2D, cameras: [SpeedCamera], radarEngine: RadarAlertEngine) async {
        searchRequestToken += 1
        let token = searchRequestToken
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.region = MKCoordinateRegion(center: origin, latitudinalMeters: 25_000, longitudinalMeters: 25_000)
        isSearchingRoutes = true
        searchErrorMessage = nil
        do {
            let response = try await MKLocalSearch(request: request).start()
            guard token == searchRequestToken else { return }
            let sorted = response.mapItems.sorted { a, b in
                GeoMath.haversineDistance(origin, a.placemark.coordinate) < GeoMath.haversineDistance(origin, b.placemark.coordinate)
            }
            guard let nearest = sorted.first else {
                searchErrorMessage = "No se encontró '\(query)' cerca."
                isSearchingRoutes = false
                return
            }
            waypoints = []
            await calculateRoutes(to: nearest.placemark.coordinate, name: nearest.name ?? query, from: origin, cameras: cameras, radarEngine: radarEngine, requestToken: token)
        } catch {
            guard token == searchRequestToken else { return }
            searchErrorMessage = "Error buscando '\(query)': \(error.localizedDescription)"
            isSearchingRoutes = false
        }
    }

    func searchNearestPOIForWaypoint(query: String, from origin: CLLocationCoordinate2D, cameras: [SpeedCamera], radarEngine: RadarAlertEngine) async {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.region = MKCoordinateRegion(center: origin, latitudinalMeters: 30_000, longitudinalMeters: 30_000)
        do {
            let response = try await MKLocalSearch(request: request).start()
            let sorted = response.mapItems.sorted { a, b in
                GeoMath.haversineDistance(origin, a.placemark.coordinate) < GeoMath.haversineDistance(origin, b.placemark.coordinate)
            }
            guard let nearest = sorted.first else {
                searchErrorMessage = "No se encontró '\(query)' cerca."
                return
            }
            await addWaypoint(RouteWaypoint(name: nearest.name ?? query, coordinate: nearest.placemark.coordinate), from: origin, cameras: cameras, radarEngine: radarEngine)
        } catch {
            searchErrorMessage = "Error buscando '\(query)': \(error.localizedDescription)"
        }
    }

    func addWaypoint(_ wp: RouteWaypoint, from origin: CLLocationCoordinate2D?, cameras: [SpeedCamera], radarEngine: RadarAlertEngine) async {
        waypoints.append(wp)
        guard let dest = destinationCoordinate else { return }
        if isNavigating, let origin {
            await rebuildActiveMultiLegRoute(from: origin, to: dest)
            voiceService?.speak("Parada \(wp.name) agregada a la ruta.")
        } else {
            await calculateRoutes(to: dest, name: destinationName, from: origin, cameras: cameras, radarEngine: radarEngine)
        }
    }

    func removeWaypoint(id: UUID, from origin: CLLocationCoordinate2D?, cameras: [SpeedCamera], radarEngine: RadarAlertEngine) async {
        waypoints.removeAll { $0.id == id }
        guard let dest = destinationCoordinate else { return }
        if isNavigating, let origin {
            await rebuildActiveMultiLegRoute(from: origin, to: dest)
        } else {
            await calculateRoutes(to: dest, name: destinationName, from: origin, cameras: cameras, radarEngine: radarEngine)
        }
    }

    func calculateRoutes(
        to destination: CLLocationCoordinate2D,
        name: String,
        from origin: CLLocationCoordinate2D?,
        cameras: [SpeedCamera],
        radarEngine: RadarAlertEngine,
        requestToken: Int? = nil
    ) async {
        let token: Int
        if let requestToken {
            token = requestToken
        } else {
            searchRequestToken += 1
            token = searchRequestToken
        }

        guard let origin else {
            guard token == searchRequestToken else { return }
            searchErrorMessage = "Esperando señal GPS para trazar la ruta."
            isSearchingRoutes = false
            return
        }

        destinationName = name
        destinationCoordinate = destination
        isSearchingRoutes = true
        searchErrorMessage = nil
        routeOptions = []

        if !waypoints.isEmpty {
            let stops = waypoints
            var stopsCoords = [origin]
            stopsCoords.append(contentsOf: stops.map(\.coordinate))
            stopsCoords.append(destination)

            var computedLegs: [MKRoute] = []
            var combinedCoords: [CLLocationCoordinate2D] = []
            var totalDist = 0.0
            var totalTime: TimeInterval = 0

            do {
                for i in 0..<(stopsCoords.count - 1) {
                    guard token == searchRequestToken else { return }
                    let req = MKDirections.Request()
                    req.source = MKMapItem(placemark: MKPlacemark(coordinate: stopsCoords[i]))
                    req.destination = MKMapItem(placemark: MKPlacemark(coordinate: stopsCoords[i + 1]))
                    req.transportType = .automobile
                    req.requestsAlternateRoutes = false
                    if avoidTolls { req.tollPreference = .avoid }
                    if avoidHighways { req.highwayPreference = .avoid }
                    let resp = try await MKDirections(request: req).calculate()
                    guard token == searchRequestToken else { return }
                    guard let leg = resp.routes.first else {
                        searchErrorMessage = "No se pudo trazar el tramo hacia una parada."
                        isSearchingRoutes = false
                        return
                    }
                    computedLegs.append(leg)
                    totalDist += leg.distance
                    totalTime += leg.expectedTravelTime
                    let legCoords = extractCoords(from: leg.polyline)
                    if !combinedCoords.isEmpty && !legCoords.isEmpty {
                        combinedCoords.append(contentsOf: legCoords.dropFirst())
                    } else {
                        combinedCoords.append(contentsOf: legCoords)
                    }
                }

                guard let firstLeg = computedLegs.first else {
                    searchErrorMessage = "No se encontraron rutas disponibles."
                    isSearchingRoutes = false
                    return
                }
                let radarCount = radarEngine.countRadars(along: combinedCoords, cameras: cameras)
                let tolls = UruguayTollMatcher.tollsAlongRoute(combinedCoords)
                let stopLabel = stops.count == 1 ? "Con 1 parada" : "Con \(stops.count) paradas"
                let option = RouteOption(
                    label: stopLabel,
                    subtitle: stops.map(\.name).joined(separator: " → "),
                    route: firstLeg,
                    radarsOnRouteCount: radarCount,
                    avoidsTolls: avoidTolls,
                    avoidsHighways: avoidHighways,
                    coordinates: combinedCoords,
                    tollsOnRoute: tolls,
                    legRoutes: computedLegs,
                    totalDistanceMeters: totalDist,
                    totalTravelTimeSeconds: totalTime
                )
                routeOptions = [option]
                selectedOptionID = option.id
            } catch {
                guard token == searchRequestToken else { return }
                searchErrorMessage = "No se pudo calcular la ruta con paradas: \(error.localizedDescription)"
            }
            if token == searchRequestToken {
                isSearchingRoutes = false
            }
            return
        }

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
            var candidateRoutes: [MKRoute] = []
            if preferScenicCurvyRoutes {
                let scenicReq = MKDirections.Request()
                scenicReq.source = MKMapItem(placemark: MKPlacemark(coordinate: origin))
                scenicReq.destination = MKMapItem(placemark: MKPlacemark(coordinate: destination))
                scenicReq.transportType = .automobile
                scenicReq.requestsAlternateRoutes = true
                scenicReq.highwayPreference = .avoid
                scenicReq.tollPreference = .avoid

                async let primaryTask = MKDirections(request: request).calculate()
                async let scenicTask: MKDirections.Response? = try? MKDirections(request: scenicReq).calculate()
                let primaryResp = try await primaryTask
                let scenicResp = await scenicTask
                guard token == searchRequestToken else { return }

                var merged: [MKRoute] = []
                if let scenicRoutes = scenicResp?.routes {
                    merged.append(contentsOf: scenicRoutes)
                }
                merged.append(contentsOf: primaryResp.routes)

                for route in merged {
                    let coords = extractCoords(from: route.polyline)
                    let mid = coords.isEmpty ? destination : coords[coords.count / 2]
                    let isDuplicate = candidateRoutes.contains { existing in
                        let distDiff = abs(existing.distance - route.distance) / max(1.0, existing.distance)
                        let eCoords = extractCoords(from: existing.polyline)
                        let eMid = eCoords.isEmpty ? destination : eCoords[eCoords.count / 2]
                        return distDiff <= 0.03 && GeoMath.haversineDistance(eMid, mid) <= 400.0
                    }
                    if !isDuplicate {
                        candidateRoutes.append(route)
                    }
                }
                candidateRoutes = Array(candidateRoutes.prefix(4))
            } else {
                let response = try await MKDirections(request: request).calculate()
                guard token == searchRequestToken else { return }
                candidateRoutes = Array(response.routes.prefix(3))
            }

            var built: [RouteOption] = []
            for (idx, route) in candidateRoutes.enumerated() {
                let coords = extractCoords(from: route.polyline)
                let count = radarEngine.countRadars(along: coords, cameras: cameras)
                let tolls = UruguayTollMatcher.tollsAlongRoute(coords)
                let label: String
                let subtitle: String
                if idx == 0 {
                    label = preferScenicCurvyRoutes ? "Escénica" : "Más rápida"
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
                    avoidsTolls: avoidTolls || preferScenicCurvyRoutes,
                    avoidsHighways: avoidHighways || preferScenicCurvyRoutes,
                    coordinates: coords,
                    tollsOnRoute: tolls,
                    legRoutes: [route],
                    totalDistanceMeters: route.distance,
                    totalTravelTimeSeconds: route.expectedTravelTime
                ))
            }

            if preferScenicCurvyRoutes && built.count > 1 {
                built.sort { $0.curviness.degreesPerKm > $1.curviness.degreesPerKm }
                built = built.enumerated().map { idx, opt in
                    let label = idx == 0 ? "Escénica • Curvas" : "Alternativa \(idx)"
                    return RouteOption(
                        label: label,
                        subtitle: opt.subtitle,
                        route: opt.route,
                        radarsOnRouteCount: opt.radarsOnRouteCount,
                        avoidsTolls: opt.avoidsTolls,
                        avoidsHighways: opt.avoidsHighways,
                        coordinates: opt.coordinates,
                        tollsOnRoute: opt.tollsOnRoute,
                        legRoutes: opt.legRoutes,
                        totalDistanceMeters: opt.totalDistanceMeters,
                        totalTravelTimeSeconds: opt.totalTravelTimeSeconds
                    )
                }
            }

            if built.isEmpty {
                searchErrorMessage = "No se encontraron rutas disponibles."
            } else {
                routeOptions = built
                selectedOptionID = built[0].id
            }
        } catch {
            guard token == searchRequestToken else { return }
            searchErrorMessage = "No se pudo calcular la ruta: \(error.localizedDescription)"
        }
        if token == searchRequestToken {
            isSearchingRoutes = false
        }
    }

    private func rebuildActiveMultiLegRoute(from origin: CLLocationCoordinate2D, to destination: CLLocationCoordinate2D) async {
        cancelRecalculation()
        let stops = waypoints
        var stopsCoords = [origin]
        stopsCoords.append(contentsOf: stops.map(\.coordinate))
        stopsCoords.append(destination)

        var newLegs: [MKRoute] = []
        for i in 0..<(stopsCoords.count - 1) {
            if let leg = await fetchRecalculatedRoute(
                from: stopsCoords[i],
                to: stopsCoords[i + 1],
                avoidTolls: avoidTolls,
                avoidHighways: avoidHighways
            ) {
                newLegs.append(leg)
            } else {
                searchErrorMessage = "No se pudo recalcular con la parada."
                return
            }
        }
        guard !newLegs.isEmpty else { return }
        legRoutes = newLegs
        legDestinationNames = stops.map(\.name) + [destinationName]
        legDestinationCoordinates = stops.map(\.coordinate) + [destination]
        activeLegIndex = 0
        activeLegDestinationName = legDestinationNames[0]
        activeRoute = newLegs[0]
        loadRouteGeometry(newLegs[0])
        routeGeneration += 1
        announcedStepThresholds.removeAll()
        offRouteCount = 0
        remainingDistanceMeters = newLegs.reduce(0) { $0 + $1.distance }
        remainingTimeSeconds = newLegs.reduce(0) { $0 + $1.expectedTravelTime }
        distanceToNextTurnMeters = newLegs[0].steps.first?.distance ?? newLegs[0].distance
        refreshCurrentStepUI()
    }

    var selectedOption: RouteOption? {
        routeOptions.first(where: { $0.id == selectedOptionID }) ?? routeOptions.first
    }

    func startNavigation(option: RouteOption? = nil) {
        guard let chosen = option ?? selectedOption else { return }
        cancelRecalculation()
        routeOptions = []
        selectedOptionID = nil
        activeGPXCoordinates = []
        isFollowingGPXTrack = false
        gpxTotalDistanceMeters = 0
        gpxMaxProgressFraction = 0

        let resolvedLegs = chosen.legRoutes.isEmpty ? [chosen.route] : chosen.legRoutes
        legRoutes = resolvedLegs
        if resolvedLegs.count == waypoints.count + 1, let dest = destinationCoordinate {
            legDestinationNames = waypoints.map(\.name) + [destinationName]
            legDestinationCoordinates = waypoints.map(\.coordinate) + [dest]
        } else {
            legDestinationNames = [destinationName]
            legDestinationCoordinates = destinationCoordinate.map { [$0] } ?? []
        }
        activeLegIndex = 0
        activeLegDestinationName = legDestinationNames.first ?? destinationName
        activeRoute = resolvedLegs[0]
        loadRouteGeometry(resolvedLegs[0])
        isNavigating = true
        hasArrived = false
        routeGeneration += 1
        offRouteCount = 0
        announcedStepThresholds.removeAll()

        distanceToNextTurnMeters = resolvedLegs[0].steps.first?.distance ?? resolvedLegs[0].distance
        remainingDistanceMeters = chosen.totalDistanceMeters
        remainingTimeSeconds = chosen.totalTravelTimeSeconds
        refreshCurrentStepUI()

        let etaText = VoiceAlertService.formatSpokenDuration(chosen.totalTravelTimeSeconds)
        var startPrompt = "Iniciando ruta hacia \(destinationName), tiempo estimado \(etaText)."
        if distanceToNextTurnMeters > 0 && distanceToNextTurnMeters <= 2500 && currentManeuver != .straight && currentManeuver != .arrive {
            let firstDist = VoiceAlertService.formatSpokenDistance(distanceToNextTurnMeters)
            let cleanedFirst = Self.lowercaseLeadingVerb(
                VoiceAlertService.normalizeTextForSpeech(currentInstruction)
                    .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            )
            if !cleanedFirst.isEmpty {
                startPrompt += " En \(firstDist), \(cleanedFirst)."
            }
        }
        voiceService?.speak(startPrompt, force: true, priority: .high)
    }

    enum TurnPromptPhase: Sendable {
        case highway1km
        case advance
        case close
        case now
    }

    nonisolated static func lowercaseLeadingVerb(_ text: String) -> String {
        let verbs = [
            "Doblá", "Seguí", "Mantenete", "Tomá",
            "Incorporate", "Salí", "Andá", "Hacé", "Continuá"
        ]
        for verb in verbs {
            if text.hasPrefix(verb) {
                let nextIdx = text.index(text.startIndex, offsetBy: verb.count)
                if nextIdx == text.endIndex || !text[nextIdx].isLetter {
                    return text.prefix(1).lowercased() + text.dropFirst()
                }
            }
        }
        return text
    }

    nonisolated static func buildSpokenTurnPrompt(
        phase: TurnPromptPhase,
        distanceMeters: Double,
        instruction: String,
        maneuver: ManeuverType,
        nextInstruction: String? = nil,
        nextStepDistanceMeters: Double? = nil
    ) -> String? {
        if maneuver == .arrive {
            switch phase {
            case .now:
                return "Tu destino está acá adelante."
            case .close, .advance:
                return "En \(VoiceAlertService.formatSpokenDistance(distanceMeters)), llegás a tu destino."
            case .highway1km:
                return nil
            }
        }

        let cleanRaw = VoiceAlertService.normalizeTextForSpeech(instruction)
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let lowerRaw = cleanRaw.lowercased()

        if maneuver == .straight {
            switch phase {
            case .advance:
                guard !cleanRaw.isEmpty,
                      lowerRaw != "continuá por la ruta",
                      lowerRaw != "seguí por la ruta" else {
                    return nil
                }
                return "En \(VoiceAlertService.formatSpokenDistance(distanceMeters)), \(lowercaseLeadingVerb(cleanRaw))."
            case .highway1km, .close, .now:
                return nil
            }
        }

        guard !cleanRaw.isEmpty else { return nil }
        let leadText = lowercaseLeadingVerb(cleanRaw)

        var chainClause = ""
        if let nextRaw = nextInstruction,
           let nextDist = nextStepDistanceMeters,
           nextDist > 0 {
            let maxChainDist: Double?
            let connector: String
            switch phase {
            case .close:
                maxChainDist = 125.0
                connector = ", y luego "
            case .now:
                maxChainDist = 95.0
                connector = ", y enseguida "
            case .highway1km, .advance:
                maxChainDist = nil
                connector = ""
            }
            if let limit = maxChainDist, nextDist <= limit {
                let nextManeuver = ManeuverType.parse(from: nextRaw)
                if nextManeuver != .straight && nextManeuver != .arrive {
                    let cleanNext = VoiceAlertService.normalizeTextForSpeech(nextRaw)
                        .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
                    if !cleanNext.isEmpty {
                        chainClause = connector + lowercaseLeadingVerb(cleanNext)
                    }
                }
            }
        }

        switch phase {
        case .highway1km:
            return "En 1 kilómetro, \(leadText)."
        case .advance:
            return "En \(VoiceAlertService.formatSpokenDistance(distanceMeters)), \(leadText)."
        case .close:
            return "En \(VoiceAlertService.formatSpokenDistance(distanceMeters)), \(leadText)\(chainClause)."
        case .now:
            return "Ahora, \(leadText)\(chainClause)."
        }
    }

    func startFollowingGPXTrack(_ track: ImportedTrackDTO) {
        guard track.coordinates.count >= 2 else { return }
        cancelRecalculation()
        activeRoute = nil
        legRoutes = []
        legDestinationNames = []
        legDestinationCoordinates = []
        waypoints = []
        activeLegIndex = 0
        activeLegDestinationName = ""
        routeOptions = []
        selectedOptionID = nil
        activeGPXCoordinates = track.coordinates
        activeRouteCoordinates = track.coordinates
        stepCoordinates = []
        currentSegmentIndex = 0
        activeStepIndex = 0
        offRouteCount = 0
        distanceToNextTurnMeters = 0
        announcedStepThresholds.removeAll()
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
        gpxTotalDistanceMeters = totalDist
        gpxMaxProgressFraction = 0
        remainingDistanceMeters = totalDist
        remainingTimeSeconds = totalDist / 13.8
        voiceService?.speak("Siguiendo traza GPX \(track.name).", force: true)
    }

    func refreshFuelStopsAlongRoute(
        coords: [CLLocationCoordinate2D],
        from origin: CLLocationCoordinate2D,
        knownFuelCameras: [SpeedCamera]
    ) async {
        fuelSearchToken += 1
        let token = fuelSearchToken
        guard coords.count >= 2 else {
            fuelStopsOnRoute = []
            return
        }

        var candidates: [(name: String, coordinate: CLLocationCoordinate2D)] = knownFuelCameras
            .filter { $0.isEnabled && $0.kind == .fuel }
            .map { ($0.name, $0.coordinate) }

        var totalMeters = 0.0
        for i in 1..<coords.count {
            totalMeters += GeoMath.haversineDistance(coords[i - 1], coords[i])
        }
        let sampleFractions: [Double] = totalMeters > 25_000 ? [0.25, 0.55, 0.80] : [0.50]

        for frac in sampleFractions {
            let idx = min(coords.count - 1, max(0, Int(Double(coords.count - 1) * frac)))
            let sampleCoord = coords[idx]
            let req = MKLocalSearch.Request()
            req.naturalLanguageQuery = "Estación de servicio ANCAP"
            req.region = MKCoordinateRegion(center: sampleCoord, latitudinalMeters: 15_000, longitudinalMeters: 15_000)
            if let resp = try? await MKLocalSearch(request: req).start() {
                guard token == fuelSearchToken else { return }
                for item in resp.mapItems {
                    let name = item.name?.trimmingCharacters(in: .whitespacesAndNewlines)
                    candidates.append((name?.isEmpty == false ? name! : "ANCAP", item.placemark.coordinate))
                }
            }
        }

        guard token == fuelSearchToken else { return }
        fuelStopsOnRoute = RouteFuelAdvisor.selectFuelStopsAlongRoute(
            candidates: candidates,
            routeCoordinates: coords,
            riderCoordinate: origin
        )
    }

    func stopNavigation() {
        cancelRecalculation()
        fuelSearchToken += 1
        fuelStopsOnRoute = []
        isNavigating = false
        isFollowingGPXTrack = false
        hasArrived = false
        activeRoute = nil
        activeRouteCoordinates = []
        activeGPXCoordinates = []
        stepCoordinates = []
        legRoutes = []
        legDestinationNames = []
        legDestinationCoordinates = []
        waypoints = []
        activeLegIndex = 0
        activeLegDestinationName = ""
        currentSegmentIndex = 0
        activeStepIndex = 0
        routeOptions = []
        selectedOptionID = nil
        destinationCoordinate = nil
        currentInstruction = ""
        distanceToNextTurnMeters = 0
        remainingDistanceMeters = 0
        remainingTimeSeconds = 0
        gpxTotalDistanceMeters = 0
        gpxMaxProgressFraction = 0
        offRouteCount = 0
        announcedStepThresholds.removeAll()
        routeGeneration += 1
    }

    private func cancelRecalculation() {
        recalculationTask?.cancel()
        recalculationTask = nil
        recalculationToken += 1
        isRecalculating = false
    }

    func updateProgress(location: CLLocation, cameras: [SpeedCamera], radarEngine: RadarAlertEngine) {
        if isFollowingGPXTrack && activeGPXCoordinates.count >= 2 {
            let coord = location.coordinate
            let progress = GeoMath.remainingDistanceAlongPolyline(from: coord, polyline: activeGPXCoordinates)
            let offDist = progress.closestDistanceMeters
            if offDist > 60.0 {
                offRouteCount += 1
                if offRouteCount == 4 {
                    voiceService?.speak("Te saliste de la traza GPX. Volvé al camino marcado.")
                }
            } else {
                offRouteCount = 0
            }

            remainingDistanceMeters = progress.remainingMeters
            remainingTimeSeconds = progress.remainingMeters / max(8.0, location.speed > 2 ? location.speed : 12.0)

            if gpxTotalDistanceMeters > 1.0 {
                let frac = max(0.0, min(1.0, 1.0 - (progress.remainingMeters / gpxTotalDistanceMeters)))
                gpxMaxProgressFraction = max(gpxMaxProgressFraction, frac)
            } else {
                gpxMaxProgressFraction = 1.0
            }

            if let dest = destinationCoordinate {
                let destDist = GeoMath.haversineDistance(coord, dest)
                let reachedLoopEnd = (gpxTotalDistanceMeters < 200.0) || (gpxMaxProgressFraction >= 0.80)
                if destDist < 45.0 && reachedLoopEnd {
                    hasArrived = true
                    isNavigating = false
                    isFollowingGPXTrack = false
                    activeRoute = nil
                    activeRouteCoordinates = []
                    activeGPXCoordinates = []
                    stepCoordinates = []
                    destinationCoordinate = nil
                    distanceToNextTurnMeters = 0
                    remainingDistanceMeters = 0
                    remainingTimeSeconds = 0
                    gpxTotalDistanceMeters = 0
                    gpxMaxProgressFraction = 0
                    routeGeneration += 1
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

        // Check arrival at active leg (intermediate waypoint or final destination)
        let currentLegDest: CLLocationCoordinate2D? = legDestinationCoordinates.indices.contains(activeLegIndex)
            ? legDestinationCoordinates[activeLegIndex]
            : destinationCoordinate
        if let legDest = currentLegDest, GeoMath.haversineDistance(coord, legDest) < 45.0 {
            if activeLegIndex < legRoutes.count - 1 {
                let finishedName = legDestinationNames.indices.contains(activeLegIndex) ? legDestinationNames[activeLegIndex] : "parada"
                activeLegIndex += 1
                if !waypoints.isEmpty {
                    waypoints.removeFirst()
                }
                let nextName = legDestinationNames.indices.contains(activeLegIndex) ? legDestinationNames[activeLegIndex] : destinationName
                activeLegDestinationName = nextName
                let nextRoute = legRoutes[activeLegIndex]
                activeRoute = nextRoute
                cancelRecalculation()
                loadRouteGeometry(nextRoute)
                routeGeneration += 1
                offRouteCount = 0
                announcedStepThresholds.removeAll()
                distanceToNextTurnMeters = nextRoute.steps.first?.distance ?? nextRoute.distance
                refreshCurrentStepUI()
                voiceService?.speak("Llegaste a la parada \(finishedName). Continuando hacia \(nextName).", force: true)
                return
            } else if GeoMath.haversineDistance(coord, legDest) < 40.0 {
                cancelRecalculation()
                hasArrived = true
                isNavigating = false
                activeRoute = nil
                activeRouteCoordinates = []
                activeGPXCoordinates = []
                stepCoordinates = []
                legRoutes = []
                legDestinationNames = []
                legDestinationCoordinates = []
                waypoints = []
                activeLegIndex = 0
                activeLegDestinationName = ""
                destinationCoordinate = nil
                currentManeuver = .arrive
                currentInstruction = "Llegaste a \(destinationName)"
                distanceToNextTurnMeters = 0
                remainingDistanceMeters = 0
                remainingTimeSeconds = 0
                routeGeneration += 1
                voiceService?.speak("Llegaste a tu destino: \(destinationName)", force: true)
                return
            }
        }

        // Track rider along current step segment (maneuver of activeStepIndex occurs at END of currentSegmentIndex)
        let clampedSeg = min(currentSegmentIndex, allSteps.count - 1)
        var currentSegInfo = GeoMath.remainingDistanceAlongPolyline(from: coord, polyline: stepCoordinates[clampedSeg])

        if currentSegInfo.remainingMeters < 25.0 && currentSegInfo.closestDistanceMeters < 45.0 && currentSegmentIndex < allSteps.count - 1 {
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

        let isOnFinalStep = (currentSegmentIndex == allSteps.count - 1)
        var currentLegRemaining: Double
        if isOnFinalStep {
            activeStepIndex = allSteps.count - 1
            currentManeuver = .arrive
            let label = activeLegDestinationName.isEmpty ? destinationName : activeLegDestinationName
            currentInstruction = "Llegada a \(label)"
            distanceToNextTurnMeters = currentSegInfo.remainingMeters
            currentLegRemaining = currentSegInfo.remainingMeters
        } else {
            activeStepIndex = min(currentSegmentIndex + 1, allSteps.count - 1)
            refreshCurrentStepUI()
            distanceToNextTurnMeters = currentSegInfo.remainingMeters
            var remDist = distanceToNextTurnMeters
            for i in activeStepIndex..<allSteps.count {
                remDist += allSteps[i].distance
            }
            currentLegRemaining = remDist
        }

        let extraLegs = activeLegIndex + 1 < legRoutes.count ? Array(legRoutes[(activeLegIndex + 1)...]) : []
        let extraDistance = extraLegs.reduce(0.0) { $0 + $1.distance }
        let extraTime = extraLegs.reduce(0.0) { $0 + $1.expectedTravelTime }

        remainingDistanceMeters = currentLegRemaining + extraDistance
        let avgSpeedMps = max(8.0, route.distance / max(1.0, route.expectedTravelTime))
        remainingTimeSeconds = (currentLegRemaining / avgSpeedMps) + extraTime

        // Speed-adaptive voice turn prompts (1km highway, 500m highway / 300m city, 150m close, immediate "Ahora")
        let promptKey = isOnFinalStep ? -1 : activeStepIndex
        var spoken = announcedStepThresholds[promptKey] ?? []
        let speedMps = location.speed > 2 ? location.speed : 12.0
        let speedKmh = speedMps * 3.6
        let nextStep = (activeStepIndex + 1 < allSteps.count) ? allSteps[activeStepIndex + 1] : nil
        let nextStepDist: Double? = (nextStep != nil) ? allSteps[activeStepIndex].distance : nil
        let nowThreshold = max(35.0, min(85.0, speedMps * 3.2))

        func triggerTurnPrompt(
            _ phase: NavigationEngine.TurnPromptPhase,
            code: Int,
            force: Bool = false,
            minCooldown: TimeInterval = 3.0,
            priority: SpeechPriority = .normal
        ) {
            guard !spoken.contains(code) else { return }
            guard let prompt = Self.buildSpokenTurnPrompt(
                phase: phase,
                distanceMeters: distanceToNextTurnMeters,
                instruction: currentInstruction,
                maneuver: currentManeuver,
                nextInstruction: nextStep?.instructions,
                nextStepDistanceMeters: nextStepDist
            ) else {
                spoken.insert(code)
                announcedStepThresholds[promptKey] = spoken
                return
            }
            guard let vs = voiceService else { return }
            if !vs.isVoiceEnabled || vs.speak(prompt, force: force, minCooldown: minCooldown, priority: priority) {
                spoken.insert(code)
                announcedStepThresholds[promptKey] = spoken
            }
        }

        if speedKmh >= 70.0 && distanceToNextTurnMeters >= 850 && distanceToNextTurnMeters <= 1150 {
            triggerTurnPrompt(.highway1km, code: 1000, minCooldown: 3.5, priority: .normal)
        } else if speedKmh >= 65.0 && distanceToNextTurnMeters >= 420 && distanceToNextTurnMeters <= 560 {
            triggerTurnPrompt(.advance, code: 500, minCooldown: 3.0, priority: .normal)
        } else if speedKmh < 65.0 && distanceToNextTurnMeters >= 260 && distanceToNextTurnMeters <= 350 {
            triggerTurnPrompt(.advance, code: 300, minCooldown: 3.0, priority: .normal)
        } else if distanceToNextTurnMeters >= 85 && distanceToNextTurnMeters <= 180 {
            triggerTurnPrompt(.close, code: 150, minCooldown: 2.0, priority: .normal)
        } else if distanceToNextTurnMeters <= nowThreshold {
            triggerTurnPrompt(.now, code: 50, force: true, minCooldown: 1.5, priority: .high)
        }

        // Off-route detection using cached polyline with cooldown and cancellation token
        let offDist = GeoMath.distanceToPolylineMeters(point: coord, polyline: activeRouteCoordinates)
        if offDist > 65.0 {
            offRouteCount += 1
            if offRouteCount >= 4 && !isRecalculating && Date().timeIntervalSince(lastRecalculationAt) >= 15.0,
               let targetDest = currentLegDest {
                offRouteCount = 0
                isRecalculating = true
                lastRecalculationAt = Date()
                recalculationToken += 1
                let token = recalculationToken
                let legSnapshot = activeLegIndex
                let avoidTollsSnap = avoidTolls
                let avoidHighwaysSnap = avoidHighways
                voiceService?.speak("Recalculando ruta", force: true)
                recalculationTask = Task { [weak self] in
                    let newRoute = await self?.fetchRecalculatedRoute(
                        from: coord,
                        to: targetDest,
                        avoidTolls: avoidTollsSnap,
                        avoidHighways: avoidHighwaysSnap
                    )
                    guard let self else { return }
                    guard token == self.recalculationToken,
                          self.isNavigating,
                          !self.isFollowingGPXTrack,
                          !Task.isCancelled else {
                        if token == self.recalculationToken {
                            self.isRecalculating = false
                            self.recalculationTask = nil
                        }
                        return
                    }
                    if let newRoute {
                        if self.legRoutes.indices.contains(legSnapshot) {
                            self.legRoutes[legSnapshot] = newRoute
                        } else {
                            self.legRoutes = [newRoute]
                        }
                        self.activeRoute = newRoute
                        self.loadRouteGeometry(newRoute)
                        self.routeGeneration += 1
                        self.announcedStepThresholds.removeAll()
                        let tailLegs = self.activeLegIndex + 1 < self.legRoutes.count ? Array(self.legRoutes[(self.activeLegIndex + 1)...]) : []
                        self.remainingDistanceMeters = newRoute.distance + tailLegs.reduce(0) { $0 + $1.distance }
                        self.remainingTimeSeconds = newRoute.expectedTravelTime + tailLegs.reduce(0) { $0 + $1.expectedTravelTime }
                        self.distanceToNextTurnMeters = newRoute.steps.first?.distance ?? newRoute.distance
                        self.refreshCurrentStepUI()
                    }
                    self.isRecalculating = false
                    self.recalculationTask = nil
                }
            }
        } else {
            offRouteCount = 0
        }
    }

    private func fetchRecalculatedRoute(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        avoidTolls: Bool,
        avoidHighways: Bool
    ) async -> MKRoute? {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: origin))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: destination))
        request.transportType = .automobile
        request.requestsAlternateRoutes = false
        if avoidTolls {
            request.tollPreference = .avoid
        }
        if avoidHighways {
            request.highwayPreference = .avoid
        }
        return try? await MKDirections(request: request).calculate().routes.first
    }

    private func remainingCombinedCoordinates() -> [CLLocationCoordinate2D] {
        guard !legRoutes.isEmpty, activeLegIndex < legRoutes.count else {
            return activeRoute.map { extractCoords(from: $0.polyline) } ?? []
        }
        var combined: [CLLocationCoordinate2D] = []
        for idx in activeLegIndex..<legRoutes.count {
            let coords = extractCoords(from: legRoutes[idx].polyline)
            if !combined.isEmpty && !coords.isEmpty {
                combined.append(contentsOf: coords.dropFirst())
            } else {
                combined.append(contentsOf: coords)
            }
        }
        return combined
    }

    private func loadRouteGeometry(_ route: MKRoute) {
        activeRouteCoordinates = remainingCombinedCoordinates()
        if activeRouteCoordinates.isEmpty {
            activeRouteCoordinates = extractCoords(from: route.polyline)
        }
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
