import Foundation
import CoreLocation

struct ImportedTrackDTO: Sendable {
    let name: String
    let coordinates: [CLLocationCoordinate2D]
}

enum GPXService {
    static func parseGPXTrack(data: Data) -> ImportedTrackDTO? {
        let delegate = GPXTrackParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        guard delegate.coordinates.count >= 2 else { return nil }
        let title = delegate.trackName.trimmingCharacters(in: .whitespacesAndNewlines)
        return ImportedTrackDTO(name: title.isEmpty ? "Ruta GPX" : title, coordinates: delegate.coordinates)
    }

    // MARK: - Export Route to GPX 1.1

    static func exportRouteToGPX(route: RideRoute) -> String {
        let iso = ISO8601DateFormatter()
        let points = route.decodeTrackPoints()
        let escapedName = xmlEscape(route.name)
        let escapedDesc = xmlEscape(route.notes.isEmpty ? "Grabado con HimaDash en Himalayan 450 (\(route.terrainTag.displayName))" : route.notes)

        var lines: [String] = [
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
            "<gpx version=\"1.1\" creator=\"HimaDash-iOS\" xmlns=\"http://www.topografix.com/GPX/1/1\">",
            "  <metadata>",
            "    <name>\(escapedName)</name>",
            "    <desc>\(escapedDesc)</desc>",
            "    <time>\(iso.string(from: route.startedAt))</time>",
            "  </metadata>",
            "  <trk>",
            "    <name>\(escapedName)</name>",
            "    <type>\(xmlEscape(route.terrainTag.displayName))</type>",
            "    <trkseg>"
        ]
        lines.reserveCapacity(points.count + 16)

        for pt in points {
            let latStr = String(format: "%.6f", pt.lat)
            let lonStr = String(format: "%.6f", pt.lon)
            let eleStr = String(format: "%.1f", pt.altitude)
            lines.append("      <trkpt lat=\"\(latStr)\" lon=\"\(lonStr)\"><ele>\(eleStr)</ele><time>\(iso.string(from: pt.timestamp))</time></trkpt>")
        }

        lines.append("    </trkseg>")
        lines.append("  </trk>")
        lines.append("</gpx>")
        return lines.joined(separator: "\n")
    }

    static func writeTemporaryGPXFile(for route: RideRoute) throws -> URL {
        let safeTitle = route.name
            .folding(options: [.diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "[^a-zA-Z0-9_-]", with: "_", options: .regularExpression)
        let fileName = safeTitle.isEmpty ? "ruta_himadash.gpx" : "\(safeTitle).gpx"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        let gpx = exportRouteToGPX(route: route)
        try gpx.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private static func xmlEscape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    // MARK: - Import GPX Waypoints (Mapear / Radares AR / Garmin)

    static func parseGPXWaypoints(data: Data, source: CameraSource = .importedGPX) -> [ImportedCameraDTO] {
        let delegate = GPXWaypointParserDelegate(source: source)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.results
    }

    // MARK: - Import CSV Radars (Garmin POI / iGO Speedcam / Generic)

    static func parseCSVRadars(text: String, source: CameraSource = .importedCSV) -> [ImportedCameraDTO] {
        let cleanedText = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let lines = cleanedText.components(separatedBy: .newlines)
        var results: [ImportedCameraDTO] = []

        var headerColumns: [String]?
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }

            let separator: Character = detectCSVSeparator(line)
            let cols = splitCSVLine(line, separator: separator)
            guard cols.count >= 2 else { continue }

            // Detect header row (non-numeric first two columns)
            if Double(cols[0]) == nil && Double(cols[1]) == nil {
                headerColumns = cols.map { $0.lowercased() }
                continue
            }

            if let header = headerColumns, header.count >= 2,
               let xIdx = header.firstIndex(where: { $0 == "x" || $0.contains("lon") || $0.contains("lng") }),
               let yIdx = header.firstIndex(where: { $0 == "y" || $0.contains("lat") }),
               xIdx < cols.count, yIdx < cols.count,
               let lon = Double(cols[xIdx]), let lat = Double(cols[yIdx]),
               isValidCoordinate(lat: lat, lon: lon) {
                let speedIdx = header.firstIndex(where: { $0.contains("speed") || $0.contains("max") || $0.contains("vel") })
                let dirTypeIdx = header.firstIndex(where: { $0.contains("dirtype") || $0 == "dir_type" })
                let dirIdx = header.firstIndex(where: { $0.contains("dir") && !$0.contains("type") })
                let nameIdx = header.firstIndex(where: { $0.contains("name") || $0.contains("nombre") || $0.contains("desc") })

                let nameText = nameIdx.flatMap { $0 < cols.count ? cols[$0] : nil } ?? "Radar importado"
                let explicitSpeed = speedIdx.flatMap { idx -> Int? in
                    guard idx < cols.count else { return nil }
                    let raw = cols[idx].trimmingCharacters(in: .whitespaces)
                    if let n = Int(raw), (20...160).contains(n) { return n }
                    return extractSpeedLimit(from: raw)
                }
                let speedLimit = explicitSpeed ?? extractSpeedLimit(from: nameText)
                let isOmnidirectional = dirTypeIdx.flatMap { idx -> Bool? in
                    guard idx < cols.count else { return nil }
                    return cols[idx].trimmingCharacters(in: .whitespaces) == "0"
                } ?? false
                let direction: Double?
                if isOmnidirectional {
                    direction = nil
                } else {
                    direction = dirIdx.flatMap { idx -> Double? in
                        guard idx < cols.count,
                              let d = Double(cols[idx].trimmingCharacters(in: .whitespaces)),
                              d.isFinite, (0...360).contains(d) else { return nil }
                        return d.truncatingRemainder(dividingBy: 360.0)
                    }
                }
                let kind = classifyCameraKind(from: nameText)

                results.append(ImportedCameraDTO(
                    externalID: nil,
                    name: nameText.isEmpty ? "\(kind.displayName)" : nameText,
                    kind: kind,
                    source: source,
                    latitude: lat,
                    longitude: lon,
                    speedLimitKmh: speedLimit,
                    directionDegrees: direction,
                    notes: "Importado desde CSV"
                ))
                continue
            }

            // Headerless format: Garmin POI (lon,lat,name,desc) or generic (lat,lon,speed,name)
            guard let v0 = Double(cols[0]), let v1 = Double(cols[1]) else { continue }
            let (lat, lon) = inferLatLon(first: v0, second: v1)
            guard isValidCoordinate(lat: lat, lon: lon) else { continue }

            let col2 = cols.count > 2 ? cols[2] : ""
            let col3 = cols.count > 3 ? cols[3] : ""
            let combined = [col2, col3].filter { !$0.isEmpty }.joined(separator: " ")

            var speedLimit: Int?
            if let s = Int(col2.trimmingCharacters(in: .whitespaces)), (20...160).contains(s) {
                speedLimit = s
            } else {
                speedLimit = extractSpeedLimit(from: combined)
            }

            let kind = classifyCameraKind(from: combined)
            let name = !col2.isEmpty && Int(col2) == nil ? col2 : (!col3.isEmpty ? col3 : kind.displayName)
            results.append(ImportedCameraDTO(
                externalID: nil,
                name: name,
                kind: kind,
                source: source,
                latitude: lat,
                longitude: lon,
                speedLimitKmh: speedLimit,
                directionDegrees: nil,
                notes: col3
            ))
        }

        return results
    }

    // MARK: - Helpers

    static func inferLatLon(first: Double, second: Double) -> (lat: Double, lon: Double) {
        // Argentina/South America common Garmin POI: first = lon (-74..-53), second = lat (-55..-21)
        if (-75.0 ... -50.0).contains(first) && (-56.0 ... -20.0).contains(second) {
            return (second, first)
        }
        // General case: if |first| > 90 it must be longitude
        if abs(first) > 90.0 && abs(second) <= 90.0 {
            return (second, first)
        }
        return (first, second)
    }

    static func isValidCoordinate(lat: Double, lon: Double) -> Bool {
        lat.isFinite && lon.isFinite && (-90.0...90.0).contains(lat) && (-180.0...180.0).contains(lon) && !(lat == 0 && lon == 0)
    }

    static func extractSpeedLimit(from text: String) -> Int? {
        let patterns = [
            #"@\s*(\d{2,3})"#,
            #"(\d{2,3})\s*km/h"#,
            #"(\d{2,3})\s*kmh"#,
            #"max(?:ima|\.)?\s*(\d{2,3})"#,
            #"vel(?:ocidad|\.)?\s*(\d{2,3})"#
        ]
        let lower = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
                  let range = Range(match.range(at: 1), in: lower),
                  let val = Int(lower[range]),
                  (20...160).contains(val) else {
                continue
            }
            return val
        }
        return nil
    }

    static func classifyCameraKind(from text: String) -> CameraKind {
        let lower = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        if lower.contains("paso a nivel") || lower.contains("ferrocarril") || lower.contains("level crossing") || lower.contains("via del tren") || lower.contains("tren") {
            return .railroadCrossing
        }
        if lower.contains("peatonal elevado") || lower.contains("senda elevada") || lower.contains("cebra elevada") || lower.contains("raised crosswalk") || lower.contains("table") {
            return .raisedCrosswalk
        }
        if lower.contains("puente estrecho") || lower.contains("puente angosto") || lower.contains("narrow bridge") {
            return .narrowBridge
        }
        if lower.contains("cruce peligroso") || lower.contains("interseccion") || lower.contains("dangerous intersection") || lower.contains("crossroad") {
            return .dangerousIntersection
        }
        if lower.contains("curva peligrosa") || lower.contains("curva cerrada") || lower.contains("curvas") || lower.contains("curva") || lower.contains("sharp curve") || lower.contains("hairpin") {
            return .sharpCurve
        }
        if lower.contains("lomo") || lower.contains("reductor") || lower.contains("speed bump") || lower.contains("baden") {
            return .speedBump
        }
        if lower.contains("cruce de animales") || lower.contains("animales") || lower.contains("ganado") || lower.contains("fauna") || lower.contains("animal crossing") {
            return .animalCrossing
        }
        if lower.contains("peaje") || lower.contains("telepeaje") || lower.contains("toll") {
            return .tollBooth
        }
        if lower.contains("zona escolar") || lower.contains("escuela") || lower.contains("colegio") || lower.contains("school") {
            return .schoolZone
        }
        if lower.contains("zona urbana") || lower.contains("poblado") || lower.contains("urban zone") || lower.contains("city limit") {
            return .urbanZone
        }
        if lower.contains("tramo") || lower.contains("velocidad promedio") || lower.contains("average speed") || lower.contains("section") {
            return .sectionRadar
        }
        if lower.contains("semaforo") || lower.contains("red light") || lower.contains("luz roja") {
            return .redLightCamera
        }
        if lower.contains("movil") || lower.contains("mobile") {
            return .mobileRadar
        }
        if lower.contains("policia") || lower.contains("caminera") || lower.contains("control") || lower.contains("police") || lower.contains("gendarmeria") {
            return .policeControl
        }
        if lower.contains("peligro") || lower.contains("ripio") || lower.contains("bache") || lower.contains("pozo") || lower.contains("hazard") || lower.contains("hielo") {
            return .hazard
        }
        if lower.contains("nafta") || lower.contains("ancap") || lower.contains("ypf") || lower.contains("shell") || lower.contains("axion") || lower.contains("fuel") || lower.contains("combustible") {
            return .fuel
        }
        return .fixedRadar
    }

    static func extractDirection(from text: String) -> Double? {
        let lower = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let patterns = [
            #"\bdir\s*[:=]\s*(\d{1,3})\b"#,
            #"\brumbo\s*[:=]\s*(\d{1,3})\b"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
                  let range = Range(match.range(at: 1), in: lower),
                  let val = Double(lower[range]),
                  val.isFinite,
                  (0.0...360.0).contains(val) else {
                continue
            }
            return val.truncatingRemainder(dividingBy: 360.0)
        }
        return nil
    }

    private static func isFixedOrRedLight(_ kind: CameraKind) -> Bool {
        kind == .fixedRadar || kind == .redLightCamera
    }

    static func findDuplicate(
        lat: Double,
        lon: Double,
        externalID: String?,
        existing: [SpeedCamera],
        thresholdMeters: Double = 40.0,
        kind: CameraKind? = nil,
        directionDegrees: Double? = nil,
        allowCrossEnforcementMerge: Bool = false
    ) -> SpeedCamera? {
        for cam in existing {
            if let ext = externalID, let existingExt = cam.externalID, ext == existingExt {
                return cam
            }
        }
        for cam in existing {
            let d = GeoMath.haversineDistance(lat1: lat, lon1: lon, lat2: cam.latitude, lon2: cam.longitude)
            if d < thresholdMeters {
                if let kind {
                    let compatibleKind = cam.kind == kind || (allowCrossEnforcementMerge && isFixedOrRedLight(cam.kind) && isFixedOrRedLight(kind))
                    if !compatibleKind {
                        continue
                    }
                }
                if let d1 = directionDegrees, let d2 = cam.directionDegrees,
                   GeoMath.angularDifference(d1, d2) > 60.0 {
                    continue
                }
                return cam
            }
        }
        return nil
    }

    static func isDuplicate(
        lat: Double,
        lon: Double,
        externalID: String?,
        existing: [SpeedCamera],
        thresholdMeters: Double = 40.0,
        kind: CameraKind? = nil,
        directionDegrees: Double? = nil
    ) -> Bool {
        findDuplicate(
            lat: lat,
            lon: lon,
            externalID: externalID,
            existing: existing,
            thresholdMeters: thresholdMeters,
            kind: kind,
            directionDegrees: directionDegrees
        ) != nil
    }

    private static func detectCSVSeparator(_ line: String) -> Character {
        var inQuotes = false
        var commaCount = 0
        var semicolonCount = 0
        for char in line {
            if char == "\"" {
                inQuotes.toggle()
            } else if !inQuotes {
                if char == ";" { semicolonCount += 1 }
                else if char == "," { commaCount += 1 }
            }
        }
        return semicolonCount > commaCount ? ";" : ","
    }

    private static func splitCSVLine(_ line: String, separator: Character) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuotes = false
        for char in line {
            if char == "\"" {
                inQuotes.toggle()
            } else if char == separator && !inQuotes {
                result.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(char)
            }
        }
        result.append(current.trimmingCharacters(in: .whitespaces))
        return result
    }
}

private final class GPXWaypointParserDelegate: NSObject, XMLParserDelegate {
    let source: CameraSource
    var results: [ImportedCameraDTO] = []

    private var inWpt = false
    private var currentLat: Double?
    private var currentLon: Double?
    private var currentTag = ""
    private var nameText = ""
    private var descText = ""
    private var symText = ""

    init(source: CameraSource) {
        self.source = source
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let tag = elementName.lowercased()
        currentTag = tag
        if tag == "wpt" {
            inWpt = true
            currentLat = attributeDict["lat"].flatMap(Double.init)
            currentLon = attributeDict["lon"].flatMap(Double.init)
            nameText = ""
            descText = ""
            symText = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inWpt else { return }
        switch currentTag {
        case "name": nameText += string
        case "desc", "cmt": descText += string
        case "sym": symText += string
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let tag = elementName.lowercased()
        if tag == currentTag {
            currentTag = ""
        }
        guard tag == "wpt", inWpt else { return }
        defer { inWpt = false }

        guard let lat = currentLat, let lon = currentLon,
              GPXService.isValidCoordinate(lat: lat, lon: lon) else { return }

        let cleanName = nameText.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDesc = descText.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSym = symText.trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = [cleanName, cleanDesc, cleanSym].joined(separator: " ")

        let kind = GPXService.classifyCameraKind(from: combined)
        let limit = GPXService.extractSpeedLimit(from: cleanName) ?? GPXService.extractSpeedLimit(from: cleanDesc)
        let direction = GPXService.extractDirection(from: cleanDesc)

        results.append(ImportedCameraDTO(
            externalID: nil,
            name: cleanName.isEmpty ? kind.displayName : cleanName,
            kind: kind,
            source: source,
            latitude: lat,
            longitude: lon,
            speedLimitKmh: limit,
            directionDegrees: direction,
            notes: cleanDesc
        ))
    }
}

private final class GPXTrackParserDelegate: NSObject, XMLParserDelegate {
    var trackName: String {
        let primary = trackOrRouteName.trimmingCharacters(in: .whitespacesAndNewlines)
        return primary.isEmpty ? metadataName.trimmingCharacters(in: .whitespacesAndNewlines) : primary
    }
    var coordinates: [CLLocationCoordinate2D] = []

    private var trackOrRouteName = ""
    private var metadataName = ""
    private var inWaypoint = false
    private var inTrackOrRoute = false
    private var inMetadata = false
    private var inName = false
    private var capturedTrackName = false
    private var capturedMetadataName = false

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let tag = elementName.lowercased()
        switch tag {
        case "wpt":
            inWaypoint = true
        case "trk", "rte":
            inTrackOrRoute = true
        case "metadata":
            inMetadata = true
        case "name":
            if inTrackOrRoute && !inWaypoint && !capturedTrackName {
                inName = true
            } else if inMetadata && !inWaypoint && !capturedMetadataName {
                inName = true
            }
        case "trkpt", "rtept":
            if let lat = attributeDict["lat"].flatMap(Double.init),
               let lon = attributeDict["lon"].flatMap(Double.init),
               GPXService.isValidCoordinate(lat: lat, lon: lon) {
                coordinates.append(CLLocationCoordinate2D(latitude: lat, longitude: lon))
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inName else { return }
        if inTrackOrRoute {
            trackOrRouteName += string
        } else if inMetadata {
            metadataName += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let tag = elementName.lowercased()
        switch tag {
        case "name":
            if inName {
                inName = false
                if inTrackOrRoute {
                    capturedTrackName = true
                } else if inMetadata {
                    capturedMetadataName = true
                }
            }
        case "wpt":
            inWaypoint = false
        case "trk", "rte":
            inTrackOrRoute = false
        case "metadata":
            inMetadata = false
        default:
            break
        }
    }
}
