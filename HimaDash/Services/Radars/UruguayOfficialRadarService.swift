import Foundation
import CoreLocation

enum OfficialRadarError: LocalizedError {
    case networkFailed(String)
    case invalidData

    var errorDescription: String? {
        switch self {
        case .networkFailed(let detail):
            return "No se pudo consultar el servicio oficial: \(detail)"
        case .invalidData:
            return "Formato inválido en respuesta oficial de radares."
        }
    }
}

actor UruguayOfficialRadarService {
    static let mtopWFSURL = "https://geoservicios.mtop.gub.uy/geoserver/inf_tte_ttelog_terrestre/wfs?service=WFS&version=1.0.0&request=GetFeature&typeName=inf_tte_ttelog_terrestre:radares_rutas&outputFormat=application/json&srsName=EPSG:4326"
    static let montevideoKMLURL = "https://www.google.com/maps/d/kml?forcekml=1&mid=1qHufbpdlD5dIh2FLWjAxNxGjOpcq9Cw"

    private struct MTOPFeatureCollection: Decodable {
        let features: [MTOPFeature]
    }

    private struct MTOPFeature: Decodable {
        let id: String?
        let geometry: MTOPGeometry?
        let properties: MTOPProperties?
    }

    private struct MTOPGeometry: Decodable {
        let type: String
        let coordinates: [Double]?
    }

    private struct FlexibleString: Decodable {
        let value: String

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                value = ""
            } else if let str = try? container.decode(String.self) {
                value = str
            } else if let intVal = try? container.decode(Int.self) {
                value = String(intVal)
            } else if let doubleVal = try? container.decode(Double.self) {
                if doubleVal.rounded() == doubleVal {
                    value = String(Int(doubleVal))
                } else {
                    value = String(doubleVal)
                }
            } else {
                value = ""
            }
        }
    }

    private struct MTOPProperties: Decodable {
        let ruta: FlexibleString?
        let progresiva: FlexibleString?
        let gestion: FlexibleString?
        let descrip: FlexibleString?
    }

    func fetchMTOPRouteRadars() async throws -> [ImportedCameraDTO] {
        guard let url = URL(string: Self.mtopWFSURL) else {
            throw OfficialRadarError.invalidData
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 25
        request.setValue("HimaDash-iOS/1.0 (Himalayan 450 companion)", forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw OfficialRadarError.networkFailed(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw OfficialRadarError.networkFailed("MTOP HTTP \(code)")
        }
        return try Self.parseMTOPGeoJSON(data)
    }

    func fetchMontevideoFixedRadars() async throws -> [ImportedCameraDTO] {
        guard let url = URL(string: Self.montevideoKMLURL) else {
            throw OfficialRadarError.invalidData
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 25
        request.setValue("HimaDash-iOS/1.0 (Himalayan 450 companion)", forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw OfficialRadarError.networkFailed(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw OfficialRadarError.networkFailed("IM KML HTTP \(code)")
        }
        return Self.parseMontevideoKML(data)
    }

    static func parseMTOPGeoJSON(_ data: Data) throws -> [ImportedCameraDTO] {
        let decoded: MTOPFeatureCollection
        do {
            decoded = try JSONDecoder().decode(MTOPFeatureCollection.self, from: data)
        } catch {
            throw OfficialRadarError.invalidData
        }

        var results: [ImportedCameraDTO] = []
        results.reserveCapacity(decoded.features.count)

        for feature in decoded.features {
            guard let geom = feature.geometry,
                  geom.type == "Point",
                  let coords = geom.coordinates,
                  coords.count >= 2 else {
                continue
            }
            let lon = coords[0]
            let lat = coords[1]
            guard GPXService.isValidCoordinate(lat: lat, lon: lon),
                  (-35.2 ... -29.9).contains(lat),
                  (-58.6 ... -53.0).contains(lon) else {
                continue
            }

            let props = feature.properties
            let rawRuta = (props?.ruta?.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let rawProg = (props?.progresiva?.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let descrip = (props?.descrip?.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

            let routeLabel = formatRouteLabel(rawRuta)
            let kmLabel = formatProgresiva(rawProg)

            var nameParts: [String] = [routeLabel]
            if !kmLabel.isEmpty {
                nameParts.append(kmLabel)
            }
            var displayName = nameParts.joined(separator: " ")
            if !descrip.isEmpty {
                displayName += " — \(descrip)"
            }

            let extID: String
            if let fid = feature.id, !fid.isEmpty {
                extID = "mtop-\(fid)"
            } else {
                extID = String(format: "mtop-%.5f-%.5f", lat, lon)
            }

            let notesParts = ["MTOP Oficial", rawProg, descrip]
                .filter { !$0.isEmpty }
            let speedLimit = GPXService.extractSpeedLimit(from: descrip)

            results.append(ImportedCameraDTO(
                externalID: extID,
                name: displayName,
                kind: .fixedRadar,
                source: .officialUY,
                latitude: lat,
                longitude: lon,
                speedLimitKmh: speedLimit,
                directionDegrees: nil,
                notes: notesParts.joined(separator: " • ")
            ))
        }

        return results
    }

    static func parseMontevideoKML(_ data: Data) -> [ImportedCameraDTO] {
        let delegate = KMLFixedRadarParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.results
    }

    static func formatRouteLabel(_ rawRuta: String) -> String {
        let trimmed = rawRuta.trimmingCharacters(in: .whitespacesAndNewlines)
        if let rutaInt = Int(trimmed) {
            if rutaInt == 0 { return "Accesos MVD" }
            if rutaInt == 200 { return "Ruta IB" }
            if rutaInt > 0 { return "Ruta \(rutaInt)" }
        } else if let rutaDouble = Double(trimmed), rutaDouble.rounded() == rutaDouble {
            let rutaInt = Int(rutaDouble)
            if rutaInt == 0 { return "Accesos MVD" }
            if rutaInt == 200 { return "Ruta IB" }
            if rutaInt > 0 { return "Ruta \(rutaInt)" }
        }
        return "Ruta Nacional"
    }

    static func formatProgresiva(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let firstPart = trimmed.components(separatedBy: "/").first?.trimmingCharacters(in: .whitespaces) ?? trimmed
        let pattern = #"^(\d+)[kK](\d{1,3})$"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: firstPart, range: NSRange(firstPart.startIndex..., in: firstPart)),
           let kmRange = Range(match.range(at: 1), in: firstPart),
           let mRange = Range(match.range(at: 2), in: firstPart),
           let kmVal = Double(firstPart[kmRange]) {
            let mStr = String(firstPart[mRange]).padding(toLength: 3, withPad: "0", startingAt: 0)
            let meters = Double(mStr) ?? 0
            let totalKm = kmVal + (meters / 1000.0)
            if meters == 0 {
                return "km \(Int(kmVal))"
            }
            return String(format: "km %.1f", totalKm)
        }
        return trimmed
    }
}

private final class KMLFixedRadarParserDelegate: NSObject, XMLParserDelegate {
    var results: [ImportedCameraDTO] = []

    private var inPlacemark = false
    private var inPoint = false
    private var currentElement = ""
    private var nameText = ""
    private var descText = ""
    private var coordsText = ""
    private var sawPoint = false

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let tag = elementName.lowercased()
        currentElement = tag
        if tag == "placemark" {
            inPlacemark = true
            inPoint = false
            sawPoint = false
            nameText = ""
            descText = ""
            coordsText = ""
        } else if inPlacemark && tag == "point" {
            inPoint = true
            sawPoint = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inPlacemark else { return }
        switch currentElement {
        case "name":
            nameText += string
        case "description":
            descText += string
        case "coordinates":
            if inPoint {
                coordsText += string
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard inPlacemark, let text = String(data: CDATABlock, encoding: .utf8) else { return }
        switch currentElement {
        case "name":
            nameText += text
        case "description":
            descText += text
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let tag = elementName.lowercased()
        if tag == "point" {
            inPoint = false
        }
        if tag == currentElement {
            currentElement = ""
        }
        guard tag == "placemark", inPlacemark else { return }
        defer { inPlacemark = false }

        // Strictly ignore LineString/Polygon placemarks (e.g. portable zones) without a Point
        guard sawPoint else { return }

        let coordToken = coordsText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespacesAndNewlines)
            .first(where: { !$0.isEmpty }) ?? ""
        let parts = coordToken.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2,
              let lon = Double(parts[0]),
              let lat = Double(parts[1]),
              GPXService.isValidCoordinate(lat: lat, lon: lon) else {
            return
        }

        let cleanName = stripHTMLAndNormalize(nameText)
        let cleanDesc = stripHTMLAndNormalize(descText)
        let folded = [cleanName, cleanDesc]
            .joined(separator: " ")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)

        let kind: CameraKind = (folded.contains("luz roja") || folded.contains("semaforo")) ? .redLightCamera : .fixedRadar
        let limit = GPXService.extractSpeedLimit(from: cleanName) ?? GPXService.extractSpeedLimit(from: cleanDesc)
        let displayName = cleanName.isEmpty ? "\(kind.displayName) (IM)" : cleanName
        let notes = cleanDesc.isEmpty ? "Intendencia de Montevideo Oficial" : "Intendencia de Montevideo • \(cleanDesc)"

        results.append(ImportedCameraDTO(
            externalID: String(format: "im-mvd-%.5f-%.5f", lat, lon),
            name: displayName,
            kind: kind,
            source: .officialUY,
            latitude: lat,
            longitude: lon,
            speedLimitKmh: limit,
            directionDegrees: nil,
            notes: notes
        ))
    }

    private func stripHTMLAndNormalize(_ raw: String) -> String {
        let withoutTags = raw.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        let unescaped = withoutTags
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
        return unescaped
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
