import Foundation
import CoreLocation

enum GeoMath {
    static let earthRadiusMeters: Double = 6_371_000.0

    static func degreesToRadians(_ degrees: Double) -> Double {
        degrees * .pi / 180.0
    }

    static func radiansToDegrees(_ radians: Double) -> Double {
        radians * 180.0 / .pi
    }

    static func haversineDistance(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let dLat = degreesToRadians(lat2 - lat1)
        let dLon = degreesToRadians(lon2 - lon1)
        let phi1 = degreesToRadians(lat1)
        let phi2 = degreesToRadians(lat2)

        let a = sin(dLat / 2.0) * sin(dLat / 2.0) +
                cos(phi1) * cos(phi2) * sin(dLon / 2.0) * sin(dLon / 2.0)
        let c = 2.0 * atan2(sqrt(a), sqrt(max(0.0, 1.0 - a)))
        return earthRadiusMeters * c
    }

    static func haversineDistance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        haversineDistance(lat1: a.latitude, lon1: a.longitude, lat2: b.latitude, lon2: b.longitude)
    }

    static func bearingDegrees(fromLat lat1: Double, fromLon lon1: Double, toLat lat2: Double, toLon lon2: Double) -> Double {
        let phi1 = degreesToRadians(lat1)
        let phi2 = degreesToRadians(lat2)
        let dLon = degreesToRadians(lon2 - lon1)

        let y = sin(dLon) * cos(phi2)
        let x = cos(phi1) * sin(phi2) - sin(phi1) * cos(phi2) * cos(dLon)
        let raw = radiansToDegrees(atan2(y, x))
        let normalized = raw.truncatingRemainder(dividingBy: 360.0)
        return normalized >= 0 ? normalized : normalized + 360.0
    }

    static func bearingDegrees(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) -> Double {
        bearingDegrees(fromLat: from.latitude, fromLon: from.longitude, toLat: to.latitude, toLon: to.longitude)
    }

    static func angularDifference(_ a: Double, _ b: Double) -> Double {
        let diff = abs(a - b).truncatingRemainder(dividingBy: 360.0)
        return diff > 180.0 ? 360.0 - diff : diff
    }

    static func cardinalDirection(for degrees: Double) -> String {
        let dirs = ["N", "NE", "E", "SE", "S", "SO", "O", "NO"]
        let normalized = (degrees.truncatingRemainder(dividingBy: 360.0) + 360.0).truncatingRemainder(dividingBy: 360.0)
        let index = Int((normalized + 22.5) / 45.0) % 8
        return dirs[index]
    }

    /// Equirectangular local projection distance from point P to line segment A-B (accurate for < 50 km segments).
    static func distanceFromPointToSegmentMeters(
        pointLat: Double, pointLon: Double,
        segStartLat: Double, segStartLon: Double,
        segEndLat: Double, segEndLon: Double
    ) -> Double {
        let refLatRad = degreesToRadians((segStartLat + segEndLat) * 0.5)
        let cosLat = cos(refLatRad)

        let px = degreesToRadians(pointLon - segStartLon) * cosLat * earthRadiusMeters
        let py = degreesToRadians(pointLat - segStartLat) * earthRadiusMeters

        let bx = degreesToRadians(segEndLon - segStartLon) * cosLat * earthRadiusMeters
        let by = degreesToRadians(segEndLat - segStartLat) * earthRadiusMeters

        let segLenSq = bx * bx + by * by
        if segLenSq < 1e-6 {
            return hypot(px, py)
        }

        let t = max(0.0, min(1.0, (px * bx + py * by) / segLenSq))
        let projX = t * bx
        let projY = t * by
        return hypot(px - projX, py - projY)
    }

    static func distanceToPolylineMeters(point: CLLocationCoordinate2D, polyline: [CLLocationCoordinate2D]) -> Double {
        guard !polyline.isEmpty else { return .infinity }
        if polyline.count == 1 {
            return haversineDistance(point, polyline[0])
        }

        var minDist = Double.infinity
        for i in 0..<(polyline.count - 1) {
            let d = distanceFromPointToSegmentMeters(
                pointLat: point.latitude, pointLon: point.longitude,
                segStartLat: polyline[i].latitude, segStartLon: polyline[i].longitude,
                segEndLat: polyline[i + 1].latitude, segEndLon: polyline[i + 1].longitude
            )
            if d < minDist {
                minDist = d
            }
        }
        return minDist
    }

    static func distanceToPolylineMeters(point: CoordinatePoint, polyline: [CoordinatePoint]) -> Double {
        guard !polyline.isEmpty else { return .infinity }
        if polyline.count == 1 {
            return haversineDistance(lat1: point.lat, lon1: point.lon, lat2: polyline[0].lat, lon2: polyline[0].lon)
        }

        var minDist = Double.infinity
        for i in 0..<(polyline.count - 1) {
            let d = distanceFromPointToSegmentMeters(
                pointLat: point.lat, pointLon: point.lon,
                segStartLat: polyline[i].lat, segStartLon: polyline[i].lon,
                segEndLat: polyline[i + 1].lat, segEndLon: polyline[i + 1].lon
            )
            if d < minDist {
                minDist = d
            }
        }
        return minDist
    }

    static func relativeForwardAndLateralMeters(
        from origin: CLLocationCoordinate2D,
        headingDegrees: Double,
        to target: CLLocationCoordinate2D
    ) -> (forward: Double, lateral: Double) {
        let refLatRad = degreesToRadians((origin.latitude + target.latitude) * 0.5)
        let dx = degreesToRadians(target.longitude - origin.longitude) * cos(refLatRad) * earthRadiusMeters
        let dy = degreesToRadians(target.latitude - origin.latitude) * earthRadiusMeters
        let hRad = degreesToRadians(headingDegrees)
        let forward = dx * sin(hRad) + dy * cos(hRad)
        let lateral = abs(dx * cos(hRad) - dy * sin(hRad))
        return (forward, lateral)
    }

    static func offsetCoordinate(
        from origin: CLLocationCoordinate2D,
        distanceMeters: Double,
        bearingDegrees: Double
    ) -> CLLocationCoordinate2D {
        let hRad = degreesToRadians(bearingDegrees)
        let dLat = radiansToDegrees((distanceMeters * cos(hRad)) / earthRadiusMeters)
        let cosLat = max(0.01, cos(degreesToRadians(origin.latitude)))
        let dLon = radiansToDegrees((distanceMeters * sin(hRad)) / (earthRadiusMeters * cosLat))
        return CLLocationCoordinate2D(latitude: origin.latitude + dLat, longitude: origin.longitude + dLon)
    }

    static func remainingDistanceAlongPolyline(
        from point: CLLocationCoordinate2D,
        polyline: [CLLocationCoordinate2D]
    ) -> (closestDistanceMeters: Double, remainingMeters: Double, closestSegmentIndex: Int) {
        guard !polyline.isEmpty else { return (.infinity, 0, 0) }
        if polyline.count == 1 {
            return (haversineDistance(point, polyline[0]), 0, 0)
        }

        let segCount = polyline.count - 1
        var segLengths = Array(repeating: 0.0, count: segCount)
        for i in 0..<segCount {
            segLengths[i] = haversineDistance(polyline[i], polyline[i + 1])
        }

        var suffixLengths = Array(repeating: 0.0, count: segCount + 1)
        for i in stride(from: segCount - 1, through: 0, by: -1) {
            suffixLengths[i] = suffixLengths[i + 1] + segLengths[i]
        }

        var bestDist = Double.infinity
        var bestRemaining = 0.0
        var bestSegIndex = 0

        for i in 0..<segCount {
            let a = polyline[i]
            let b = polyline[i + 1]
            let refLatRad = degreesToRadians((a.latitude + b.latitude) * 0.5)
            let cosLat = cos(refLatRad)

            let px = degreesToRadians(point.longitude - a.longitude) * cosLat * earthRadiusMeters
            let py = degreesToRadians(point.latitude - a.latitude) * earthRadiusMeters

            let bx = degreesToRadians(b.longitude - a.longitude) * cosLat * earthRadiusMeters
            let by = degreesToRadians(b.latitude - a.latitude) * earthRadiusMeters

            let segLenSq = bx * bx + by * by
            let t: Double
            let d: Double
            if segLenSq < 1e-6 {
                t = 0.0
                d = hypot(px, py)
            } else {
                t = max(0.0, min(1.0, (px * bx + py * by) / segLenSq))
                let projX = t * bx
                let projY = t * by
                d = hypot(px - projX, py - projY)
            }

            if d < bestDist {
                bestDist = d
                bestSegIndex = i
                bestRemaining = (1.0 - t) * segLengths[i] + suffixLengths[i + 1]
            }
        }

        return (bestDist, bestRemaining, bestSegIndex)
    }

    /// Iterative Douglas-Peucker polyline simplification (tolerance in meters).
    static func douglasPeuckerSimplify(_ points: [CoordinatePoint], toleranceMeters: Double) -> [CoordinatePoint] {
        guard points.count > 2, toleranceMeters > 0 else { return points }

        var keep = Array(repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true

        var stack: [(Int, Int)] = [(0, points.count - 1)]

        while let (startIdx, endIdx) = stack.popLast() {
            guard endIdx - startIdx > 1 else { continue }

            var maxDist = -1.0
            var splitIdx = startIdx

            let a = points[startIdx]
            let b = points[endIdx]

            for i in (startIdx + 1)..<endIdx {
                let p = points[i]
                let d = distanceFromPointToSegmentMeters(
                    pointLat: p.lat, pointLon: p.lon,
                    segStartLat: a.lat, segStartLon: a.lon,
                    segEndLat: b.lat, segEndLon: b.lon
                )
                if d > maxDist {
                    maxDist = d
                    splitIdx = i
                }
            }

            if maxDist > toleranceMeters {
                keep[splitIdx] = true
                stack.append((startIdx, splitIdx))
                stack.append((splitIdx, endIdx))
            }
        }

        var result: [CoordinatePoint] = []
        result.reserveCapacity(points.count / 2 + 2)
        for i in 0..<points.count where keep[i] {
            result.append(points[i])
        }
        return result
    }

    static func formatDistance(_ meters: Double) -> String {
        if !meters.isFinite || meters < 0 { return "--" }
        if meters < 950 {
            let rounded = Int((meters / 10.0).rounded() * 10.0)
            return "\(max(0, rounded)) m"
        }
        let km = meters / 1000.0
        if km < 10 {
            return String(format: "%.1f km", km)
        }
        return String(format: "%.0f km", km)
    }

    private static let etaLock = NSLock()
    private static let etaFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    static func formatDistanceCompact(_ meters: Double) -> String {
        if !meters.isFinite || meters < 0 { return "--" }
        if meters < 950 {
            let rounded = Int((meters / 10.0).rounded() * 10.0)
            return "\(max(0, rounded))m"
        }
        let km = meters / 1000.0
        return km < 10 ? String(format: "%.1fkm", km) : String(format: "%.0fkm", km)
    }

    static func formatDuration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--" }
        let totalMinutes = Int((seconds / 60.0).rounded())
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours == 0 {
            return "\(max(1, minutes)) min"
        }
        return "\(hours) h \(minutes) min"
    }

    static func formatChrono(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = max(0, Int(seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    static func formatETA(remainingSeconds: TimeInterval, from date: Date = Date()) -> String {
        guard remainingSeconds.isFinite else { return "--:--" }
        let arrival = date.addingTimeInterval(max(0, remainingSeconds))
        etaLock.lock()
        defer { etaLock.unlock() }
        return etaFormatter.string(from: arrival)
    }

    struct CurvinessMetrics: Equatable, Sendable {
        let degreesPerKm: Double
        let ratingLabel: String
        let isCurvy: Bool
    }

    static func computeCurviness(along coords: [CLLocationCoordinate2D]) -> CurvinessMetrics {
        guard coords.count >= 3 else {
            return CurvinessMetrics(degreesPerKm: 0, ratingLabel: "Directa", isCurvy: false)
        }
        var sampled: [CLLocationCoordinate2D] = [coords[0]]
        var totalMeters = 0.0
        for i in 1..<coords.count {
            let prev = coords[i - 1]
            let curr = coords[i]
            let step = haversineDistance(prev, curr)
            guard step.isFinite else { continue }
            totalMeters += step
            if haversineDistance(sampled[sampled.count - 1], curr) >= 25.0 {
                sampled.append(curr)
            }
        }
        if let last = coords.last, haversineDistance(sampled[sampled.count - 1], last) > 1.0 {
            sampled.append(last)
        }

        let totalKm = totalMeters / 1000.0
        guard totalKm >= 0.3, sampled.count >= 3 else {
            return CurvinessMetrics(degreesPerKm: 0, ratingLabel: "Directa", isCurvy: false)
        }

        var totalTurnDegrees = 0.0
        for i in 1..<(sampled.count - 1) {
            let a = sampled[i - 1]
            let b = sampled[i]
            let c = sampled[i + 1]
            if haversineDistance(a, b) >= 20.0 && haversineDistance(b, c) >= 20.0 {
                let b1 = bearingDegrees(from: a, to: b)
                let b2 = bearingDegrees(from: b, to: c)
                let turn = angularDifference(b1, b2)
                if (8.0...160.0).contains(turn) {
                    totalTurnDegrees += turn
                }
            }
        }

        let degPerKm = totalTurnDegrees / totalKm
        let label: String
        if degPerKm >= 110.0 {
            label = "Muy curva"
        } else if degPerKm >= 55.0 {
            label = "Curvas"
        } else if degPerKm >= 25.0 {
            label = "Mixta"
        } else {
            label = "Directa"
        }
        return CurvinessMetrics(degreesPerKm: degPerKm, ratingLabel: label, isCurvy: degPerKm >= 55.0)
    }
}
