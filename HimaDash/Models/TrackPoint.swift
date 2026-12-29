import Foundation
import CoreLocation

struct CoordinatePoint: Codable, Hashable, Sendable {
    var lat: Double
    var lon: Double

    var clCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    init(lat: Double, lon: Double) {
        self.lat = lat
        self.lon = lon
    }

    init(_ coordinate: CLLocationCoordinate2D) {
        self.lat = coordinate.latitude
        self.lon = coordinate.longitude
    }
}

struct TrackPoint: Codable, Hashable, Sendable {
    var lat: Double
    var lon: Double
    var altitude: Double
    var speedKmh: Double
    var course: Double
    var horizontalAccuracy: Double
    var timestamp: Date

    var clCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    var coordinatePoint: CoordinatePoint {
        CoordinatePoint(lat: lat, lon: lon)
    }
}

enum TrackCodec {
    private static let lzfseMagic = Data([0x48, 0x44, 0x5A, 0x31]) // "HDZ1"

    static func encodePoints(_ points: [TrackPoint]) -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        guard let rawJSON = try? encoder.encode(points) else { return Data() }

        if let compressed = try? (rawJSON as NSData).compressed(using: .lzfse) as Data,
           compressed.count < rawJSON.count {
            var payload = Data()
            payload.reserveCapacity(lzfseMagic.count + compressed.count)
            payload.append(lzfseMagic)
            payload.append(compressed)
            return payload
        }
        return rawJSON
    }

    static func decodePoints(from data: Data) -> [TrackPoint] {
        guard !data.isEmpty else { return [] }
        let jsonData: Data
        if data.count > lzfseMagic.count && data.prefix(lzfseMagic.count) == lzfseMagic {
            let body = data.dropFirst(lzfseMagic.count)
            guard let decompressed = try? (Data(body) as NSData).decompressed(using: .lzfse) as Data else {
                return []
            }
            jsonData = decompressed
        } else {
            jsonData = data
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return (try? decoder.decode([TrackPoint].self, from: jsonData)) ?? []
    }

    static func encodePreview(_ coordinates: [CoordinatePoint]) -> Data {
        (try? JSONEncoder().encode(coordinates)) ?? Data()
    }

    static func decodePreview(from data: Data) -> [CoordinatePoint] {
        guard !data.isEmpty else { return [] }
        return (try? JSONDecoder().decode([CoordinatePoint].self, from: data)) ?? []
    }
}
