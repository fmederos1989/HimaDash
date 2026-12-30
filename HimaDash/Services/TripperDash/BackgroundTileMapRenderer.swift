import Foundation
import UIKit
import CoreLocation
import CoreGraphics

/// Pure-CPU Heading-Up moving map renderer safe to run when the iPhone screen is locked
/// (`UIApplication.applicationState == .background`). ZERO UIKit/Metal GPU calls!
final class BackgroundTileMapRenderer {
    private let memoryCache = NSCache<NSString, UIImage>()
    private var inFlightTiles = Set<String>()
    private let lock = NSLock()
    private let tileSize: CGFloat = 256.0
    private let diskDir: URL

    var activeRouteCoordinates: [CLLocationCoordinate2D] = []
    var cameraMarkers: [(coord: CLLocationCoordinate2D, limit: Int?, colorHex: String)] = []

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        diskDir = caches.appendingPathComponent("OSMTiles", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)
        memoryCache.countLimit = 120
    }

    func renderMapFrame(
        size: CGSize,
        center: CLLocationCoordinate2D,
        courseDegrees: Double,
        zoom: Int = 15
    ) -> UIImage {
        let w = Int(max(200, size.width))
        let h = Int(max(200, size.height))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return UIImage()
        }

        // Dark Hanle Black base
        ctx.setFillColor(UIColor(hex: "#0A0E14").cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        // Flip CoreGraphics bottom-left origin to top-left UIKit/OSM coordinates (Y grows downward)
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)

        let z = max(11, min(17, zoom))
        let centerWorld = Self.latLonToWorldPixel(lat: center.latitude, lon: center.longitude, zoom: z)
        let centerTileX = Int(floor(centerWorld.x / Double(tileSize)))
        let centerTileY = Int(floor(centerWorld.y / Double(tileSize)))

        let focalX = CGFloat(w) * 0.5
        let focalY = CGFloat(h) * 0.58

        // Rotate Heading-Up around focal point
        ctx.saveGState()
        ctx.translateBy(x: focalX, y: focalY)
        ctx.rotate(by: CGFloat(GeoMath.degreesToRadians(-courseDegrees)))

        // Draw 3x3 surrounding OSM tiles
        let nTiles = 1 << z
        for dx in -1...1 {
            for dy in -1...1 {
                let tx = (centerTileX + dx + nTiles) % nTiles
                let ty = centerTileY + dy
                guard ty >= 0 && ty < nTiles else { continue }

                let tileOriginX = CGFloat(Double((centerTileX + dx) * Int(tileSize)) - centerWorld.x)
                let tileOriginY = CGFloat(Double(ty * Int(tileSize)) - centerWorld.y)
                let drawRect = CGRect(x: tileOriginX, y: tileOriginY, width: tileSize, height: tileSize)

                if let tileImg = loadOrScheduleTile(z: z, x: tx, y: ty), let cgTile = tileImg.cgImage {
                    ctx.saveGState()
                    // Flip tile upright inside CoreGraphics bottom-left coordinate space
                    ctx.translateBy(x: drawRect.minX, y: drawRect.maxY)
                    ctx.scaleBy(x: 1, y: -1)
                    ctx.draw(cgTile, in: CGRect(x: 0, y: 0, width: tileSize, height: tileSize))
                    // Subtle dark overlay for crisp contrast
                    ctx.setFillColor(UIColor(red: 0.04, green: 0.06, blue: 0.09, alpha: 0.35).cgColor)
                    ctx.fill(CGRect(x: 0, y: 0, width: tileSize, height: tileSize))
                    ctx.restoreGState()
                } else {
                    // Subtle tactical grid cell while tile loads
                    ctx.setStrokeColor(UIColor(white: 0.22, alpha: 0.35).cgColor)
                    ctx.setLineWidth(1)
                    ctx.stroke(drawRect)
                }
            }
        }

        // Draw active route / GPX polyline in glowing cyan
        if activeRouteCoordinates.count >= 2 {
            ctx.setStrokeColor(HimaTheme.uiRouteCyan.withAlphaComponent(0.32).cgColor)
            ctx.setLineWidth(14)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            strokeRoute(ctx: ctx, centerWorld: centerWorld, zoom: z)

            ctx.setStrokeColor(HimaTheme.uiRouteCyan.cgColor)
            ctx.setLineWidth(6)
            strokeRoute(ctx: ctx, centerWorld: centerWorld, zoom: z)
        }

        ctx.restoreGState()

        // Draw upright radar pins around focal point
        let rad = GeoMath.degreesToRadians(-courseDegrees)
        let cosA = cos(rad)
        let sinA = sin(rad)
        for marker in cameraMarkers {
            let dist = GeoMath.haversineDistance(center, marker.coord)
            guard dist < 3500 else { continue }
            let mw = Self.latLonToWorldPixel(lat: marker.coord.latitude, lon: marker.coord.longitude, zoom: z)
            let dx = mw.x - centerWorld.x
            let dy = mw.y - centerWorld.y
            let rx = dx * cosA - dy * sinA
            let ry = dx * sinA + dy * cosA
            let px = focalX + CGFloat(rx)
            let py = focalY + CGFloat(ry)
            guard px >= -16, px <= CGFloat(w) + 16, py >= -16, py <= CGFloat(h) + 16 else { continue }

            ctx.setFillColor(UIColor(hex: marker.colorHex).cgColor)
            ctx.fillEllipse(in: CGRect(x: px - 10, y: py - 10, width: 20, height: 20))
            ctx.setStrokeColor(UIColor.white.cgColor)
            ctx.setLineWidth(2)
            ctx.strokeEllipse(in: CGRect(x: px - 10, y: py - 10, width: 20, height: 20))
        }

        guard let output = ctx.makeImage() else { return UIImage() }
        return UIImage(cgImage: output)
    }

    private func strokeRoute(ctx: CGContext, centerWorld: (x: Double, y: Double), zoom: Int) {
        for (idx, coord) in activeRouteCoordinates.enumerated() {
            let p = Self.latLonToWorldPixel(lat: coord.latitude, lon: coord.longitude, zoom: zoom)
            let pt = CGPoint(x: p.x - centerWorld.x, y: p.y - centerWorld.y)
            if idx == 0 {
                ctx.move(to: pt)
            } else {
                ctx.addLine(to: pt)
            }
        }
        ctx.strokePath()
    }

    /// Prefetches OSM tiles along a planned route so background & offline projection works seamlessly.
    func prefetchTiles(along coords: [CLLocationCoordinate2D], zoom: Int = 14) async -> Int {
        guard !coords.isEmpty else { return 0 }
        var tileKeys = Set<String>()
        var targets: [(z: Int, x: Int, y: Int)] = []
        let nTiles = 1 << zoom

        for c in coords {
            let wp = Self.latLonToWorldPixel(lat: c.latitude, lon: c.longitude, zoom: zoom)
            let tx = Int(floor(wp.x / Double(tileSize)))
            let ty = Int(floor(wp.y / Double(tileSize)))
            let key = "\(zoom)/\(tx)/\(ty)"
            if tx >= 0 && tx < nTiles && ty >= 0 && ty < nTiles && !tileKeys.contains(key) {
                tileKeys.insert(key)
                targets.append((zoom, tx, ty))
            }
        }

        var downloaded = 0
        for item in targets.prefix(36) {
            if let _ = readTileFromDisk(z: item.z, x: item.x, y: item.y) {
                continue
            }
            if await downloadAndCacheTile(z: item.z, x: item.x, y: item.y) {
                downloaded += 1
            }
        }
        return downloaded
    }

    private func loadOrScheduleTile(z: Int, x: Int, y: Int) -> UIImage? {
        let key = "\(z)_\(x)_\(y)" as NSString
        if let mem = memoryCache.object(forKey: key) {
            return mem
        }
        if let disk = readTileFromDisk(z: z, x: x, y: y) {
            memoryCache.setObject(disk, forKey: key)
            return disk
        }

        let keyStr = key as String
        lock.lock()
        let alreadyFetching = inFlightTiles.contains(keyStr)
        if !alreadyFetching {
            inFlightTiles.insert(keyStr)
        }
        lock.unlock()

        if !alreadyFetching {
            Task.detached(priority: .utility) { [weak self] in
                _ = await self?.downloadAndCacheTile(z: z, x: x, y: y)
                self?.finishInFlightTile(keyStr)
            }
        }
        return nil
    }

    private func finishInFlightTile(_ key: String) {
        lock.lock()
        inFlightTiles.remove(key)
        lock.unlock()
    }

    private func tileFileURL(z: Int, x: Int, y: Int) -> URL {
        diskDir.appendingPathComponent("\(z)_\(x)_\(y).png")
    }

    private func readTileFromDisk(z: Int, x: Int, y: Int) -> UIImage? {
        let url = tileFileURL(z: z, x: x, y: y)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    private func downloadAndCacheTile(z: Int, x: Int, y: Int) async -> Bool {
        guard let url = URL(string: "https://tile.openstreetmap.org/\(z)/\(x)/\(y).png") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.setValue("HimaDash-iOS/1.0 (Himalayan 450 companion)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let img = UIImage(data: data) else {
                return false
            }
            try? data.write(to: tileFileURL(z: z, x: x, y: y), options: .atomic)
            memoryCache.setObject(img, forKey: "\(z)_\(x)_\(y)" as NSString)
            return true
        } catch {
            return false
        }
    }

    static func latLonToWorldPixel(lat: Double, lon: Double, zoom: Int) -> (x: Double, y: Double) {
        let scale = Double(1 << zoom) * 256.0
        let x = (lon + 180.0) / 360.0 * scale
        let latRad = max(-85.0511, min(85.0511, lat)) * .pi / 180.0
        let y = (1.0 - log(tan(latRad) + 1.0 / cos(latRad)) / .pi) * 0.5 * scale
        return (x, y)
    }
}
