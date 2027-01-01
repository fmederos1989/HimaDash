import Foundation
import UIKit
import CoreLocation
import CoreGraphics
import CoreText

/// Exact invertible chase-camera perspective projection used by both the warped ground plane
/// and all 3D vector overlays (route ribbon, flowing chevrons, standing radar signs).
struct Perspective3DProjection: Sendable {
    let width: Double
    let height: Double
    let cx: Double
    let riderY: Double
    let horizonCutY: Double
    let horizonFogEndY: Double
    let yVanish: Double
    let sRider: Double
    let baseScale: Double
    let verticalStretch: Double

    init(width: Double, height: Double) {
        self.width = width
        self.height = height
        self.cx = width * 0.5
        self.riderY = height * 0.74
        self.horizonCutY = height * 0.16
        self.horizonFogEndY = height * 0.36
        self.yVanish = -height * 0.085
        self.sRider = self.riderY - self.yVanish
        self.baseScale = 0.65
        self.verticalStretch = 1.65
    }

    var nearClipV: Double {
        screenToWorld(x: cx, y: height + 24.0)?.vAhead ?? -60.0
    }

    var farClipV: Double {
        screenToWorld(x: cx, y: horizonCutY - 2.0)?.vAhead ?? 620.0
    }

    /// Maps screen pixel `(x, y)` to rider-local world coordinates `(u right, vAhead forward)`.
    func screenToWorld(x: Double, y: Double) -> (u: Double, vAhead: Double, ratio: Double)? {
        let s = y - yVanish
        guard s > 4.0, sRider > 0, baseScale > 0 else { return nil }
        let ratio = sRider / s
        let u = (x - cx) * baseScale * ratio
        let vAhead = baseScale * sRider * verticalStretch * (ratio - 1.0)
        return (u, vAhead, ratio)
    }

    /// Exact algebraic inverse of `screenToWorld`.
    func worldToScreen(u: Double, vAhead: Double) -> (x: Double, y: Double, scale: Double)? {
        let denom = baseScale * sRider * verticalStretch
        guard denom > 0, baseScale > 0 else { return nil }
        let ratio = 1.0 + vAhead / denom
        guard ratio > 0.15 else { return nil }
        let y = yVanish + sRider / ratio
        let x = cx + u / (baseScale * ratio)
        return (x, y, 1.0 / ratio)
    }
}

/// Pure-CPU Waze-style 3D perspective & 2D Heading-Up moving map renderer.
/// Safe to execute both in foreground AND with the iPhone screen locked
/// (`UIApplication.applicationState == .background`). ZERO UIKit/Metal GPU calls!
final class BackgroundTileMapRenderer {
    private let memoryCache = NSCache<NSString, UIImage>()
    private var inFlightTiles = Set<String>()
    private let lock = NSLock()
    private let tileSize: CGFloat = 256.0
    private let diskDir: URL

    var activeRouteCoordinates: [CLLocationCoordinate2D] = []
    var cameraMarkers: [(coord: CLLocationCoordinate2D, limit: Int?, colorHex: String, kind: CameraKind)] = []

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        diskDir = caches.appendingPathComponent("OSMTiles", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)
        memoryCache.countLimit = 180
    }

    // MARK: - Pure Waze Night / Day-Sun Tile Color Styler

    static func transformTilePixel(
        r: UInt8,
        g: UInt8,
        b: UInt8,
        isDaySunMode: Bool
    ) -> (r: UInt8, g: UInt8, b: UInt8) {
        let ri = Int(r)
        let gi = Int(g)
        let bi = Int(b)
        let maxC = max(ri, max(gi, bi))
        let minC = min(ri, min(gi, bi))
        let chroma = maxC - minC
        let luma = (ri * 299 + gi * 587 + bi * 114) / 1000

        if isDaySunMode {
            // Vivid high-contrast sunlight palette (crisp Waze pearl land, azure water, mint parks)
            if bi > ri + 10 && bi + 4 >= gi && ri < 215 {
                // Water
                return (134, 197, 250) // #86C5FA
            }
            if gi > ri + 6 && gi >= bi + 4 && ri < 232 {
                // Parks / vegetation
                return (196, 232, 194) // #C4E8C2
            }
            if ri >= 244 && gi >= 244 && bi >= 244 {
                // White residential streets
                return (255, 255, 255)
            }
            if ri > 210 && ri > bi + 24 && gi > 105 {
                // Major avenues / highways — slightly punchier warm gold-amber
                let nr = min(255, ri)
                let ng = max(0, min(255, gi - 6))
                let nb = max(0, min(255, bi - 18))
                return (UInt8(nr), UInt8(ng), UInt8(nb))
            }
            if luma < 115 && chroma < 40 {
                // Street names / labels — razor-sharp dark ink
                return (20, 29, 44)
            }
            if luma >= 230 && chroma < 24 {
                // Cool beige land into crisp Waze pearl
                return (238, 242, 247) // #EEF2F7
            }
            if luma >= 196 && chroma < 24 {
                // Building footprints
                return (214, 224, 235)
            }
            // Road casings & medium greys
            let nr = max(0, min(255, (ri * 85) / 100))
            let ng = max(0, min(255, (gi * 88) / 100))
            let nb = max(0, min(255, (bi * 96) / 100))
            return (UInt8(nr), UInt8(ng), UInt8(nb))
        }

        // Waze Night 3D palette (deep midnight slate, glowing avenues, crisp luminous labels)
        if bi > ri + 10 && bi + 4 >= gi && ri < 215 {
            // Water -> rich midnight ocean modulated subtly by luminance
            let factor = max(0.75, min(1.15, Double(luma) / 195.0))
            return (
                UInt8(max(0, min(255, Int(11.0 * factor)))),
                UInt8(max(0, min(255, Int(32.0 * factor)))),
                UInt8(max(0, min(255, Int(56.0 * factor))))
            ) // ~#0B2038
        }
        if gi > ri + 6 && gi >= bi + 4 && ri < 232 {
            // Parks / vegetation -> deep twilight emerald
            return (16, 41, 39) // #102927
        }
        if ri > 210 && ri > bi + 24 && gi > 105 {
            // Major arterials / avenues / highways -> warm illuminated asphalt-gold
            let warmth = max(0.0, min(1.0, Double(ri - bi) / 120.0))
            let nr = Int(88.0 + 22.0 * warmth) // 0x58 -> 0x6E
            let ng = Int(80.0 + 13.0 * warmth) // 0x50 -> 0x5D
            let nb = Int(66.0 + 4.0 * warmth)  // 0x42 -> 0x46
            return (UInt8(nr), UInt8(ng), UInt8(nb))
        }
        if ri >= 245 && gi >= 245 && bi >= 245 {
            // Pure white residential streets -> crisp slate-blue road
            return (48, 65, 88) // #304158
        }
        if luma < 120 && chroma < 40 {
            // Dark street labels & text -> crisp luminous silver-blue
            return (200, 216, 240) // #C8D8F0
        }
        if luma >= 230 && chroma < 24 {
            // Land -> deep Waze midnight slate
            return (17, 26, 39) // #111A27
        }
        if luma >= 196 && chroma < 24 {
            // Building footprints -> subtly raised dark indigo-slate
            return (27, 40, 60) // #1B283C
        }
        // Road edges & medium greys
        return (36, 52, 75) // #24344B
    }

    // MARK: - Frame Rendering Entry Point

    func renderMapFrame(
        size: CGSize,
        center: CLLocationCoordinate2D,
        courseDegrees: Double,
        zoom: Int = 15,
        perspective3D: Bool = true,
        isDaySunMode: Bool = false,
        speedKmh: Double = 0,
        isOverspeeding: Bool = false,
        animationPhase: TimeInterval = 0
    ) -> UIImage {
        let w = Int(max(200, size.width.rounded()))
        let h = Int(max(200, size.height.rounded()))
        let z = max(11, min(17, zoom))

        if perspective3D {
            return render3DPerspectiveFrame(
                width: w,
                height: h,
                center: center,
                courseDegrees: courseDegrees,
                zoom: z,
                isDaySunMode: isDaySunMode,
                isOverspeeding: isOverspeeding,
                animationPhase: animationPhase
            )
        } else {
            return render2DHeadingUpFrame(
                width: w,
                height: h,
                center: center,
                courseDegrees: courseDegrees,
                zoom: z,
                isDaySunMode: isDaySunMode,
                isOverspeeding: isOverspeeding,
                animationPhase: animationPhase
            )
        }
    }

    // MARK: - Waze 3D Perspective Render Pipeline

    private func render3DPerspectiveFrame(
        width w: Int,
        height h: Int,
        center: CLLocationCoordinate2D,
        courseDegrees: Double,
        zoom z: Int,
        isDaySunMode: Bool,
        isOverspeeding: Bool,
        animationPhase: TimeInterval
    ) -> UIImage {
        let proj = Perspective3DProjection(width: Double(w), height: Double(h))
        let farV = proj.farClipV
        let nearV = proj.nearClipV

        // Compute horizontal half-span needed at horizon corners so corners never show black gaps
        let cornerLeft = proj.screenToWorld(x: -4.0, y: proj.horizonCutY - 2.0)
        let cornerRight = proj.screenToWorld(x: Double(w) + 4.0, y: proj.horizonCutY - 2.0)
        let maxAbsU = max(abs(cornerLeft?.u ?? 580.0), abs(cornerRight?.u ?? 580.0)) + 24.0
        let paddedFarV = max(120.0, farV + 20.0)
        let paddedNearV = min(-40.0, nearV - 18.0)

        // Cap source buffer around ~1100x760 for < 4 ms CPU warp even on 480x480
        let rawSrcW = maxAbsU * 2.0
        let rawSrcH = paddedFarV - paddedNearV
        let srcScale = min(1.0, min(1160.0 / max(1.0, rawSrcW), 760.0 / max(1.0, rawSrcH)))
        let srcW = max(320, Int((rawSrcW * srcScale).rounded(.up)))
        let srcH = max(240, Int((rawSrcH * srcScale).rounded(.up)))
        let srcRiderX = Double(srcW) * 0.5
        let srcRiderY = paddedFarV * srcScale

        // Step A: Render Heading-Up 2D source plane into BGRA byte buffer
        var srcPixels = [UInt8](repeating: 0, count: srcW * srcH * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let centerWorld = Self.latLonToWorldPixel(lat: center.latitude, lon: center.longitude, zoom: z)
        let rad = GeoMath.degreesToRadians(-courseDegrees)
        let cosA = cos(rad)
        let sinA = sin(rad)

        srcPixels.withUnsafeMutableBytes { rawPtr in
            guard let base = rawPtr.baseAddress,
                  let srcCtx = CGContext(
                    data: base,
                    width: srcW,
                    height: srcH,
                    bitsPerComponent: 8,
                    bytesPerRow: srcW * 4,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                  ) else {
                return
            }

            // Land base matching Waze palette
            let landColor = isDaySunMode ? UIColor(hex: "#EEF2F7") : UIColor(hex: "#111A27")
            srcCtx.setFillColor(landColor.cgColor)
            srcCtx.fill(CGRect(x: 0, y: 0, width: srcW, height: srcH))

            // Flip CoreGraphics origin to top-left (Y grows downward) matching OSM & srcPixels indexing
            srcCtx.translateBy(x: 0, y: CGFloat(srcH))
            srcCtx.scaleBy(x: 1, y: -1)

            drawHeadingUpTiles(
                ctx: srcCtx,
                centerWorld: centerWorld,
                zoom: z,
                focalX: CGFloat(srcRiderX),
                focalY: CGFloat(srcRiderY),
                courseDegrees: courseDegrees,
                worldScale: CGFloat(srcScale),
                isDaySunMode: isDaySunMode,
                planeBounds: CGRect(x: 0, y: 0, width: srcW, height: srcH)
            )
        }

        // Step B: Fast row-by-row perspective warp + sky gradient + smooth horizon distance mist
        var outPixels = [UInt8](repeating: 0, count: w * h * 4)

        let skyTop: (r: Double, g: Double, b: Double) = isDaySunMode ? (95, 168, 236) : (6, 11, 22)     // #5FA8EC / #060B16
        let skyBot: (r: Double, g: Double, b: Double) = isDaySunMode ? (203, 228, 250) : (19, 38, 69)  // #CBE4FA / #132645
        let fogCol: (r: Double, g: Double, b: Double) = isDaySunMode ? (203, 228, 250) : (19, 38, 69)
        let mistBand: (r: Double, g: Double, b: Double) = isDaySunMode ? (224, 240, 255) : (30, 60, 102) // #1E3C66

        let horizonYInt = max(0, min(h - 1, Int(proj.horizonCutY.rounded(.down))))
        let fogRange = max(1.0, proj.horizonFogEndY - proj.horizonCutY)
        let srcMaxX = Double(srcW - 1)
        let srcMaxY = Double(srcH - 1)
        let fallbackB: UInt8 = isDaySunMode ? 247 : 39
        let fallbackG: UInt8 = isDaySunMode ? 242 : 26
        let fallbackR: UInt8 = isDaySunMode ? 238 : 17

        srcPixels.withUnsafeBufferPointer { srcPtr in
            outPixels.withUnsafeMutableBufferPointer { dstPtr in
                guard let sBase = srcPtr.baseAddress, let dBase = dstPtr.baseAddress else { return }

                // Sky rows with vertical gradient + subtle luminous mist band right above horizon
                for y in 0..<horizonYInt {
                    let t = Double(y) / Double(max(1, horizonYInt))
                    let smoothT = t * t * (3.0 - 2.0 * t)
                    var r = skyTop.r + (skyBot.r - skyTop.r) * smoothT
                    var g = skyTop.g + (skyBot.g - skyTop.g) * smoothT
                    var b = skyTop.b + (skyBot.b - skyTop.b) * smoothT
                    let glow = max(0.0, (t - 0.65) / 0.35)
                    let glowAmt = glow * glow * 0.45
                    r += (mistBand.r - r) * glowAmt
                    g += (mistBand.g - g) * glowAmt
                    b += (mistBand.b - b) * glowAmt
                    let rb = UInt8(max(0, min(255, Int(r))))
                    let gb = UInt8(max(0, min(255, Int(g))))
                    let bb = UInt8(max(0, min(255, Int(b))))

                    var idx = y * w * 4
                    for _ in 0..<w {
                        dBase[idx] = bb
                        dBase[idx + 1] = gb
                        dBase[idx + 2] = rb
                        dBase[idx + 3] = 255
                        idx += 4
                    }
                }

                // Warped perspective ground rows
                let denom = proj.baseScale * proj.sRider * proj.verticalStretch
                for y in horizonYInt..<h {
                    let s = Double(y) - proj.yVanish
                    let ratio = s > 4.0 ? (proj.sRider / s) : 10.0
                    let vAhead = denom * (ratio - 1.0)
                    let srcY = srcRiderY - vAhead * srcScale
                    let uScale = proj.baseScale * ratio * srcScale

                    // Smooth distance mist from horizonCutY (1.0) down to horizonFogEndY (0.0)
                    let fogT = max(0.0, min(1.0, (proj.horizonFogEndY - Double(y)) / fogRange))
                    let fogAlpha = fogT * fogT * (3.0 - 2.0 * fogT)
                    let invFog = 1.0 - fogAlpha

                    var dstIdx = y * w * 4

                    if srcY < 0 || srcY > srcMaxY {
                        let rb = UInt8(max(0, min(255, Int(Double(fallbackR) * invFog + fogCol.r * fogAlpha))))
                        let gb = UInt8(max(0, min(255, Int(Double(fallbackG) * invFog + fogCol.g * fogAlpha))))
                        let bb = UInt8(max(0, min(255, Int(Double(fallbackB) * invFog + fogCol.b * fogAlpha))))
                        for _ in 0..<w {
                            dBase[dstIdx] = bb
                            dBase[dstIdx + 1] = gb
                            dBase[dstIdx + 2] = rb
                            dBase[dstIdx + 3] = 255
                            dstIdx += 4
                        }
                        continue
                    }

                    let y0 = Int(srcY)
                    let y1 = min(srcH - 1, y0 + 1)
                    let fy = srcY - Double(y0)
                    let oneMinusFy = 1.0 - fy
                    let row0 = y0 * srcW * 4
                    let row1 = y1 * srcW * 4

                    let startSrcX = srcRiderX - proj.cx * uScale
                    var srcX = startSrcX

                    for _ in 0..<w {
                        var bVal: Double
                        var gVal: Double
                        var rVal: Double

                        if srcX >= 0 && srcX <= srcMaxX {
                            let x0 = Int(srcX)
                            let x1 = min(srcW - 1, x0 + 1)
                            let fx = srcX - Double(x0)
                            let oneMinusFx = 1.0 - fx

                            let w00 = oneMinusFx * oneMinusFy
                            let w10 = fx * oneMinusFy
                            let w01 = oneMinusFx * fy
                            let w11 = fx * fy

                            let i00 = row0 + x0 * 4
                            let i10 = row0 + x1 * 4
                            let i01 = row1 + x0 * 4
                            let i11 = row1 + x1 * 4

                            bVal = Double(sBase[i00]) * w00 + Double(sBase[i10]) * w10 + Double(sBase[i01]) * w01 + Double(sBase[i11]) * w11
                            gVal = Double(sBase[i00 + 1]) * w00 + Double(sBase[i10 + 1]) * w10 + Double(sBase[i01 + 1]) * w01 + Double(sBase[i11 + 1]) * w11
                            rVal = Double(sBase[i00 + 2]) * w00 + Double(sBase[i10 + 2]) * w10 + Double(sBase[i01 + 2]) * w01 + Double(sBase[i11 + 2]) * w11
                        } else {
                            bVal = Double(fallbackB)
                            gVal = Double(fallbackG)
                            rVal = Double(fallbackR)
                        }

                        if fogAlpha > 0.002 {
                            bVal = bVal * invFog + fogCol.b * fogAlpha
                            gVal = gVal * invFog + fogCol.g * fogAlpha
                            rVal = rVal * invFog + fogCol.r * fogAlpha
                        }

                        dBase[dstIdx] = UInt8(max(0, min(255, Int(bVal))))
                        dBase[dstIdx + 1] = UInt8(max(0, min(255, Int(gVal))))
                        dBase[dstIdx + 2] = UInt8(max(0, min(255, Int(rVal))))
                        dBase[dstIdx + 3] = 255
                        dstIdx += 4
                        srcX += uScale
                    }
                }
            }
        }

        // Step C: Draw razor-sharp 3D vector overlays (tapered ribbon, chevrons, standing radar pins)
        guard let finalImg = outPixels.withUnsafeMutableBytes({ rawPtr -> CGImage? in
            guard let base = rawPtr.baseAddress,
                  let outCtx = CGContext(
                    data: base,
                    width: w,
                    height: h,
                    bitsPerComponent: 8,
                    bytesPerRow: w * 4,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                  ) else {
                return nil
            }

            // Flip to top-left UIKit coordinate space matching proj.worldToScreen(u, vAhead)
            outCtx.translateBy(x: 0, y: CGFloat(h))
            outCtx.scaleBy(x: 1, y: -1)

            // Subtle luminous horizon haze divider line
            outCtx.setStrokeColor((isDaySunMode ? UIColor.white.withAlphaComponent(0.45) : UIColor(hex: "#3868A8").withAlphaComponent(0.32)).cgColor)
            outCtx.setLineWidth(1.5)
            outCtx.move(to: CGPoint(x: 0, y: proj.horizonCutY))
            outCtx.addLine(to: CGPoint(x: CGFloat(w), y: proj.horizonCutY))
            outCtx.strokePath()

            // Clip vector route neatly below horizon sky
            outCtx.saveGState()
            outCtx.clip(to: CGRect(x: 0, y: proj.horizonCutY, width: CGFloat(w), height: CGFloat(h) - CGFloat(proj.horizonCutY)))

            if activeRouteCoordinates.count >= 2 {
                draw3DRouteRibbon(
                    ctx: outCtx,
                    proj: proj,
                    centerWorld: centerWorld,
                    zoom: z,
                    cosA: cosA,
                    sinA: sinA,
                    isDaySunMode: isDaySunMode,
                    isOverspeeding: isOverspeeding,
                    animationPhase: animationPhase
                )
            }
            outCtx.restoreGState()

            // Draw upright standing 3D radar & hazard pins sorted back-to-front
            draw3DRadarPins(
                ctx: outCtx,
                proj: proj,
                center: center,
                centerWorld: centerWorld,
                zoom: z,
                cosA: cosA,
                sinA: sinA,
                viewportW: CGFloat(w),
                viewportH: CGFloat(h)
            )

            return outCtx.makeImage()
        }) else {
            return UIImage()
        }

        return UIImage(cgImage: finalImg)
    }

    // MARK: - 3D Route Ribbon & Flowing Chevrons

    private struct ClippedRouteSegment {
        let p0: (u: Double, v: Double)
        let p1: (u: Double, v: Double)
        let screen0: (x: Double, y: Double, scale: Double)
        let screen1: (x: Double, y: Double, scale: Double)
        let midScale: Double
    }

    private func clipSegmentToFrustum(
        u1: Double, v1: Double,
        u2: Double, v2: Double,
        nearV: Double, farV: Double
    ) -> ((Double, Double), (Double, Double))? {
        if v1 < nearV && v2 < nearV { return nil }
        if v1 > farV && v2 > farV { return nil }

        var aU = u1, aV = v1
        var bU = u2, bV = v2
        let dv = bV - aV

        if abs(dv) > 1e-6 {
            if aV < nearV {
                let t = (nearV - aV) / dv
                aU += (bU - aU) * t
                aV = nearV
            } else if aV > farV {
                let t = (farV - aV) / dv
                aU += (bU - aU) * t
                aV = farV
            }
            if bV < nearV {
                let t = (nearV - bV) / (aV - bV)
                bU += (aU - bU) * t
                bV = nearV
            } else if bV > farV {
                let t = (farV - bV) / (aV - bV)
                bU += (aU - bU) * t
                bV = farV
            }
        }
        return ((aU, aV), (bU, bV))
    }

    private func draw3DRouteRibbon(
        ctx: CGContext,
        proj: Perspective3DProjection,
        centerWorld: (x: Double, y: Double),
        zoom z: Int,
        cosA: Double,
        sinA: Double,
        isDaySunMode: Bool,
        isOverspeeding: Bool,
        animationPhase: TimeInterval
    ) {
        let nearV = proj.nearClipV
        let farV = proj.farClipV
        var projectedSegments: [ClippedRouteSegment] = []
        var worldPolylines: [[(u: Double, v: Double)]] = []
        var currentChain: [(u: Double, v: Double)] = []

        var prevLocal: (u: Double, v: Double)?
        for coord in activeRouteCoordinates {
            let mw = Self.latLonToWorldPixel(lat: coord.latitude, lon: coord.longitude, zoom: z)
            let dx = mw.x - centerWorld.x
            let dy = mw.y - centerWorld.y
            let u = dx * cosA - dy * sinA
            let vAhead = -(dx * sinA + dy * cosA)
            let cur = (u: u, v: vAhead)

            if let prev = prevLocal {
                if let clipped = clipSegmentToFrustum(
                    u1: prev.u, v1: prev.v,
                    u2: cur.u, v2: cur.v,
                    nearV: nearV, farV: farV
                ) {
                    let s0 = clipped.0
                    let s1 = clipped.1
                    let segLen = hypot(s1.0 - s0.0, s1.1 - s0.1)
                    let steps = max(1, Int((segLen / 22.0).rounded(.up)))

                    if currentChain.isEmpty {
                        currentChain.append(s0)
                    } else if let last = currentChain.last, hypot(last.u - s0.0, last.v - s0.1) > 1.0 {
                        if currentChain.count >= 2 { worldPolylines.append(currentChain) }
                        currentChain = [s0]
                    }

                    for k in 1...steps {
                        let t0 = Double(k - 1) / Double(steps)
                        let t1 = Double(k) / Double(steps)
                        let aU = s0.0 + (s1.0 - s0.0) * t0
                        let aV = s0.1 + (s1.1 - s0.1) * t0
                        let bU = s0.0 + (s1.0 - s0.0) * t1
                        let bV = s0.1 + (s1.1 - s0.1) * t1
                        currentChain.append((bU, bV))

                        if let pA = proj.worldToScreen(u: aU, vAhead: aV),
                           let pB = proj.worldToScreen(u: bU, vAhead: bV) {
                            projectedSegments.append(ClippedRouteSegment(
                                p0: (aU, aV),
                                p1: (bU, bV),
                                screen0: pA,
                                screen1: pB,
                                midScale: (pA.scale + pB.scale) * 0.5
                            ))
                        }
                    }
                } else if currentChain.count >= 2 {
                    worldPolylines.append(currentChain)
                    currentChain.removeAll(keepingCapacity: true)
                }
            }
            prevLocal = cur
        }
        if currentChain.count >= 2 {
            worldPolylines.append(currentChain)
        }
        guard !projectedSegments.isEmpty else { return }

        // Overspeed gentle pulse shift on glow only (keeps core route unmistakable)
        let pulseOn = (Int(animationPhase * 2.5) % 2) == 0
        let glowColor: UIColor
        let casingColor: UIColor
        let coreColor: UIColor
        if isDaySunMode {
            glowColor = isOverspeeding && pulseOn
                ? UIColor(hex: "#FF5E3A").withAlphaComponent(0.28)
                : UIColor(hex: "#2563EB").withAlphaComponent(0.20)
            casingColor = UIColor(hex: "#0E2B66")
            coreColor = UIColor(hex: "#2B6CFF")
        } else {
            glowColor = isOverspeeding && pulseOn
                ? UIColor(hex: "#FF6B4A").withAlphaComponent(0.32)
                : UIColor(hex: "#00D8FF").withAlphaComponent(0.26)
            casingColor = UIColor(hex: "#06203B")
            coreColor = UIColor(hex: "#00DCFF")
        }

        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        // Pass 1: Outer neon glow
        for seg in projectedSegments {
            let coreW = max(3.5, 22.0 * seg.midScale)
            ctx.setStrokeColor(glowColor.cgColor)
            ctx.setLineWidth(coreW * 2.1)
            ctx.move(to: CGPoint(x: seg.screen0.x, y: seg.screen0.y))
            ctx.addLine(to: CGPoint(x: seg.screen1.x, y: seg.screen1.y))
            ctx.strokePath()
        }

        // Pass 2: High-contrast dark casing border
        for seg in projectedSegments {
            let coreW = max(3.5, 22.0 * seg.midScale)
            ctx.setStrokeColor(casingColor.cgColor)
            ctx.setLineWidth(coreW * 1.38)
            ctx.move(to: CGPoint(x: seg.screen0.x, y: seg.screen0.y))
            ctx.addLine(to: CGPoint(x: seg.screen1.x, y: seg.screen1.y))
            ctx.strokePath()
        }

        // Pass 3: Vibrant luminous core ribbon
        for seg in projectedSegments {
            let coreW = max(3.5, 22.0 * seg.midScale)
            ctx.setStrokeColor(coreColor.cgColor)
            ctx.setLineWidth(coreW)
            ctx.move(to: CGPoint(x: seg.screen0.x, y: seg.screen0.y))
            ctx.addLine(to: CGPoint(x: seg.screen1.x, y: seg.screen1.y))
            ctx.strokePath()
        }

        // Pass 4: Subtle inner white highlight rail
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.34).cgColor)
        for seg in projectedSegments {
            let coreW = max(3.5, 22.0 * seg.midScale)
            ctx.setLineWidth(max(1.2, coreW * 0.24))
            ctx.move(to: CGPoint(x: seg.screen0.x, y: seg.screen0.y))
            ctx.addLine(to: CGPoint(x: seg.screen1.x, y: seg.screen1.y))
            ctx.strokePath()
        }

        // Pass 5: Animated flowing directional chevrons (>>>) along upcoming route
        let spacing = 55.0
        let rawPhase = (animationPhase * 38.0).truncatingRemainder(dividingBy: spacing)
        let phaseOffset = rawPhase >= 0 ? rawPhase : rawPhase + spacing

        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.88).cgColor)
        for chain in worldPolylines {
            var accumulated = 0.0
            var nextMark = phaseOffset
            for idx in 1..<chain.count {
                let a = chain[idx - 1]
                let b = chain[idx]
                let segLen = hypot(b.u - a.u, b.v - a.v)
                guard segLen > 1e-4 else { continue }

                while nextMark <= accumulated + segLen {
                    let t = (nextMark - accumulated) / segLen
                    let cu = a.u + (b.u - a.u) * t
                    let cv = a.v + (b.v - a.v) * t
                    if cv > 18.0,
                       let p0 = proj.worldToScreen(u: cu, vAhead: cv),
                       let p1 = proj.worldToScreen(u: cu + (b.u - a.u) * (4.0 / segLen), vAhead: cv + (b.v - a.v) * (4.0 / segLen)) {
                        let sdx = p1.x - p0.x
                        let sdy = p1.y - p0.y
                        let sLen = hypot(sdx, sdy)
                        if sLen > 0.2 {
                            let angle = atan2(sdy, sdx)
                            let chevSize = max(2.8, CGFloat(6.5 * p0.scale))
                            ctx.saveGState()
                            ctx.translateBy(x: CGFloat(p0.x), y: CGFloat(p0.y))
                            ctx.rotate(by: CGFloat(angle))
                            ctx.setLineWidth(max(1.2, chevSize * 0.34))
                            ctx.setLineCap(.round)
                            ctx.setLineJoin(.round)
                            ctx.move(to: CGPoint(x: -chevSize * 0.65, y: -chevSize * 0.72))
                            ctx.addLine(to: CGPoint(x: chevSize * 0.55, y: 0))
                            ctx.addLine(to: CGPoint(x: -chevSize * 0.65, y: chevSize * 0.72))
                            ctx.strokePath()
                            ctx.restoreGState()
                        }
                    }
                    nextMark += spacing
                }
                accumulated += segLen
            }
        }
    }

    // MARK: - 3D Standing Radar & Hazard Pins

    private func draw3DRadarPins(
        ctx: CGContext,
        proj: Perspective3DProjection,
        center: CLLocationCoordinate2D,
        centerWorld: (x: Double, y: Double),
        zoom z: Int,
        cosA: Double,
        sinA: Double,
        viewportW: CGFloat,
        viewportH: CGFloat
    ) {
        struct ProjectedPin {
            let pt: CGPoint
            let scale: Double
            let limit: Int?
            let colorHex: String
            let kind: CameraKind
        }

        let minV = proj.nearClipV * 0.4
        let maxV = proj.farClipV
        var visible: [ProjectedPin] = []

        for marker in cameraMarkers {
            let dist = GeoMath.haversineDistance(center, marker.coord)
            guard dist < 3200 else { continue }
            let mw = Self.latLonToWorldPixel(lat: marker.coord.latitude, lon: marker.coord.longitude, zoom: z)
            let dx = mw.x - centerWorld.x
            let dy = mw.y - centerWorld.y
            let u = dx * cosA - dy * sinA
            let vAhead = -(dx * sinA + dy * cosA)
            guard vAhead >= minV && vAhead <= maxV else { continue }
            guard let sp = proj.worldToScreen(u: u, vAhead: vAhead) else { continue }
            guard sp.x >= -24, sp.x <= Double(viewportW) + 24,
                  sp.y >= proj.horizonCutY - 6, sp.y <= Double(viewportH) + 24 else { continue }
            visible.append(ProjectedPin(
                pt: CGPoint(x: sp.x, y: sp.y),
                scale: sp.scale,
                limit: marker.limit,
                colorHex: marker.colorHex,
                kind: marker.kind
            ))
        }

        // Back-to-front painter's sort so nearer signs stand in front of distant ones
        visible.sort { $0.pt.y < $1.pt.y }

        for pin in visible {
            let pinR = CGFloat(max(7.0, min(19.0, 17.5 * pin.scale)))
            let stemH = pinR * 0.65
            let signCenter = CGPoint(x: pin.pt.x, y: pin.pt.y - stemH - pinR * 0.85)

            // Soft elliptical ground shadow
            ctx.setFillColor(UIColor.black.withAlphaComponent(0.38).cgColor)
            ctx.fillEllipse(in: CGRect(
                x: pin.pt.x - pinR * 0.62,
                y: pin.pt.y - pinR * 0.22,
                width: pinR * 1.24,
                height: pinR * 0.44
            ))

            // Vertical pin stem
            ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.92).cgColor)
            ctx.setLineWidth(max(1.5, pinR * 0.16))
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: pin.pt.x, y: pin.pt.y))
            ctx.addLine(to: CGPoint(x: signCenter.x, y: signCenter.y + pinR * 0.72))
            ctx.strokePath()

            let signRect = CGRect(
                x: signCenter.x - pinR,
                y: signCenter.y - pinR,
                width: pinR * 2,
                height: pinR * 2
            )

            if let limit = pin.limit, pin.kind.category == .radar {
                // Crisp European/UY speed limit circle sign
                ctx.setFillColor(UIColor.white.cgColor)
                ctx.fillEllipse(in: signRect)
                let ringW = max(2.2, pinR * 0.20)
                ctx.setStrokeColor(HimaTheme.uiAlertRed.cgColor)
                ctx.setLineWidth(ringW)
                ctx.strokeEllipse(in: signRect.insetBy(dx: ringW * 0.5, dy: ringW * 0.5))

                drawCenteredLabel(
                    "\(limit)",
                    center: signCenter,
                    font: .monospacedDigitSystemFont(ofSize: max(7.5, pinR * 0.88), weight: .black),
                    color: .black,
                    in: ctx
                )
            } else if pin.kind.category == .roadHazard {
                // Distinct upright amber/yellow warning triangle with bold black exclamation
                drawWarningTriangle(
                    center: signCenter,
                    radius: pinR * 1.08,
                    fillColor: UIColor(hex: pin.colorHex),
                    in: ctx
                )
            } else {
                // Attention point (or radar without speed limit): colored badge with crisp glyph/limit
                ctx.setFillColor(UIColor(hex: pin.colorHex).cgColor)
                ctx.fillEllipse(in: signRect)
                ctx.setStrokeColor(UIColor.white.cgColor)
                ctx.setLineWidth(max(1.6, pinR * 0.15))
                ctx.strokeEllipse(in: signRect.insetBy(dx: 1, dy: 1))

                let label = pin.limit.map { "\($0)" } ?? pin.kind.mapBadgeGlyph
                drawCenteredLabel(
                    label,
                    center: signCenter,
                    font: .systemFont(ofSize: max(8.0, pinR * (pin.limit != nil ? 0.85 : 1.05)), weight: .black),
                    color: .white,
                    in: ctx
                )
            }
        }
    }

    private func drawWarningTriangle(center: CGPoint, radius: CGFloat, fillColor: UIColor, in ctx: CGContext) {
        let top = CGPoint(x: center.x, y: center.y - radius * 0.96)
        let left = CGPoint(x: center.x - radius * 0.96, y: center.y + radius * 0.72)
        let right = CGPoint(x: center.x + radius * 0.96, y: center.y + radius * 0.72)
        ctx.saveGState()
        ctx.move(to: top)
        ctx.addLine(to: right)
        ctx.addLine(to: left)
        ctx.closePath()
        ctx.setFillColor(fillColor.cgColor)
        ctx.fillPath()

        ctx.move(to: top)
        ctx.addLine(to: right)
        ctx.addLine(to: left)
        ctx.closePath()
        ctx.setStrokeColor(UIColor.black.withAlphaComponent(0.85).cgColor)
        ctx.setLineWidth(max(1.6, radius * 0.16))
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()

        drawCenteredLabel(
            "!",
            center: CGPoint(x: center.x, y: center.y + radius * 0.18),
            font: .systemFont(ofSize: max(8.0, radius * 0.95), weight: .black),
            color: .black,
            in: ctx
        )
    }

    // MARK: - Upgraded Waze-Styled 2D Classic Mode

    private func render2DHeadingUpFrame(
        width w: Int,
        height h: Int,
        center: CLLocationCoordinate2D,
        courseDegrees: Double,
        zoom z: Int,
        isDaySunMode: Bool,
        isOverspeeding: Bool,
        animationPhase: TimeInterval
    ) -> UIImage {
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

        let landColor = isDaySunMode ? UIColor(hex: "#EEF2F7") : UIColor(hex: "#111A27")
        ctx.setFillColor(landColor.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        // Flip to top-left UIKit/OSM coordinates
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)

        let centerWorld = Self.latLonToWorldPixel(lat: center.latitude, lon: center.longitude, zoom: z)
        let focalX = CGFloat(w) * 0.5
        let focalY = CGFloat(h) * 0.74
        let rad = GeoMath.degreesToRadians(-courseDegrees)
        let cosA = cos(rad)
        let sinA = sin(rad)

        drawHeadingUpTiles(
            ctx: ctx,
            centerWorld: centerWorld,
            zoom: z,
            focalX: focalX,
            focalY: focalY,
            courseDegrees: courseDegrees,
            worldScale: 1.0,
            isDaySunMode: isDaySunMode,
            planeBounds: CGRect(x: 0, y: 0, width: w, height: h)
        )

        if activeRouteCoordinates.count >= 2 {
            let pulseOn = (Int(animationPhase * 2.5) % 2) == 0
            let glowColor = isDaySunMode
                ? UIColor(hex: "#2563EB").withAlphaComponent(0.22)
                : (isOverspeeding && pulseOn ? UIColor(hex: "#FF6B4A").withAlphaComponent(0.32) : UIColor(hex: "#00D8FF").withAlphaComponent(0.28))
            let casingColor = isDaySunMode ? UIColor(hex: "#0E2B66") : UIColor(hex: "#06203B")
            let coreColor = isDaySunMode ? UIColor(hex: "#2B6CFF") : UIColor(hex: "#00DCFF")

            ctx.saveGState()
            ctx.translateBy(x: focalX, y: focalY)
            ctx.rotate(by: CGFloat(rad))
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            ctx.setStrokeColor(glowColor.cgColor)
            ctx.setLineWidth(18)
            strokeRoute(ctx: ctx, centerWorld: centerWorld, zoom: z)

            ctx.setStrokeColor(casingColor.cgColor)
            ctx.setLineWidth(12)
            strokeRoute(ctx: ctx, centerWorld: centerWorld, zoom: z)

            ctx.setStrokeColor(coreColor.cgColor)
            ctx.setLineWidth(8)
            strokeRoute(ctx: ctx, centerWorld: centerWorld, zoom: z)

            ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.34).cgColor)
            ctx.setLineWidth(2)
            strokeRoute(ctx: ctx, centerWorld: centerWorld, zoom: z)
            ctx.restoreGState()
        }

        // Upright radar, hazard triangle & attention pins
        for marker in cameraMarkers {
            let dist = GeoMath.haversineDistance(center, marker.coord)
            guard dist < 3200 else { continue }
            let mw = Self.latLonToWorldPixel(lat: marker.coord.latitude, lon: marker.coord.longitude, zoom: z)
            let dx = mw.x - centerWorld.x
            let dy = mw.y - centerWorld.y
            let rx = dx * cosA - dy * sinA
            let ry = dx * sinA + dy * cosA
            let px = focalX + CGFloat(rx)
            let py = focalY + CGFloat(ry)
            guard px >= -18, px <= CGFloat(w) + 18, py >= -18, py <= CGFloat(h) + 18 else { continue }

            let r: CGFloat = 13
            let rect = CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2)
            if let limit = marker.limit, marker.kind.category == .radar {
                ctx.setFillColor(UIColor.white.cgColor)
                ctx.fillEllipse(in: rect)
                ctx.setStrokeColor(HimaTheme.uiAlertRed.cgColor)
                ctx.setLineWidth(2.8)
                ctx.strokeEllipse(in: rect.insetBy(dx: 1.4, dy: 1.4))
                drawCenteredLabel("\(limit)", center: CGPoint(x: px, y: py), font: .monospacedDigitSystemFont(ofSize: 11, weight: .black), color: .black, in: ctx)
            } else if marker.kind.category == .roadHazard {
                drawWarningTriangle(center: CGPoint(x: px, y: py), radius: r * 1.05, fillColor: UIColor(hex: marker.colorHex), in: ctx)
            } else {
                ctx.setFillColor(UIColor(hex: marker.colorHex).cgColor)
                ctx.fillEllipse(in: rect)
                ctx.setStrokeColor(UIColor.white.cgColor)
                ctx.setLineWidth(2)
                ctx.strokeEllipse(in: rect.insetBy(dx: 1, dy: 1))
                let glyph = marker.limit.map { "\($0)" } ?? marker.kind.mapBadgeGlyph
                drawCenteredLabel(glyph, center: CGPoint(x: px, y: py), font: .systemFont(ofSize: marker.limit != nil ? 10 : 12, weight: .black), color: .white, in: ctx)
            }
        }

        guard let output = ctx.makeImage() else { return UIImage() }
        return UIImage(cgImage: output)
    }

    // MARK: - Shared Tile Rendering

    private func drawHeadingUpTiles(
        ctx: CGContext,
        centerWorld: (x: Double, y: Double),
        zoom z: Int,
        focalX: CGFloat,
        focalY: CGFloat,
        courseDegrees: Double,
        worldScale: CGFloat,
        isDaySunMode: Bool,
        planeBounds: CGRect
    ) {
        let rad = GeoMath.degreesToRadians(-courseDegrees)
        let cosR = cos(rad)
        let sinR = sin(rad)

        // Shift tile search center slightly forward along heading so horizon tiles are always loaded
        let forwardPx = Double(planeBounds.height) * 0.30 / Double(max(0.1, worldScale))
        let courseRad = GeoMath.degreesToRadians(courseDegrees)
        let searchCenterX = centerWorld.x + sin(courseRad) * forwardPx
        let searchCenterY = centerWorld.y - cos(courseRad) * forwardPx
        let centerTileX = Int(floor(searchCenterX / Double(tileSize)))
        let centerTileY = Int(floor(searchCenterY / Double(tileSize)))

        let nTiles = 1 << z
        let scaledTileSize = tileSize * worldScale
        let cullRadius = hypot(planeBounds.width, planeBounds.height) * 0.65

        ctx.saveGState()
        ctx.translateBy(x: focalX, y: focalY)
        ctx.rotate(by: CGFloat(rad))
        if abs(worldScale - 1.0) > 0.001 {
            ctx.scaleBy(x: worldScale, y: worldScale)
        }

        for dx in -3...3 {
            for dy in -3...3 {
                let rawTX = centerTileX + dx
                let rawTY = centerTileY + dy
                guard rawTY >= 0 && rawTY < nTiles else { continue }
                let tx = ((rawTX % nTiles) + nTiles) % nTiles

                let tileOriginX = CGFloat(Double(rawTX * Int(tileSize)) - centerWorld.x)
                let tileOriginY = CGFloat(Double(rawTY * Int(tileSize)) - centerWorld.y)
                let drawRect = CGRect(x: tileOriginX, y: tileOriginY, width: tileSize, height: tileSize)

                // Quick bounding check in plane coordinates to skip invisible corners
                let midX = Double(drawRect.midX) * Double(worldScale)
                let midY = Double(drawRect.midY) * Double(worldScale)
                let rotMidX = Double(focalX) + midX * cosR - midY * sinR
                let rotMidY = Double(focalY) + midX * sinR + midY * cosR
                if hypot(rotMidX - Double(planeBounds.midX), rotMidY - Double(planeBounds.midY)) > Double(cullRadius + scaledTileSize) {
                    continue
                }

                if let styledImg = loadOrScheduleTile(z: z, x: tx, y: rawTY, isDaySunMode: isDaySunMode),
                   let cgTile = styledImg.cgImage {
                    ctx.saveGState()
                    // Flip tile upright inside top-left Y-down coordinate space
                    ctx.translateBy(x: drawRect.minX, y: drawRect.maxY)
                    ctx.scaleBy(x: 1, y: -1)
                    ctx.draw(cgTile, in: CGRect(x: 0, y: 0, width: tileSize, height: tileSize))
                    ctx.restoreGState()
                } else {
                    // Crisp subtle tactical grid cell while tile downloads
                    let gridColor = isDaySunMode
                        ? UIColor(hex: "#CBD5E1").withAlphaComponent(0.55)
                        : UIColor(hex: "#1E3048").withAlphaComponent(0.65)
                    ctx.setStrokeColor(gridColor.cgColor)
                    ctx.setLineWidth(1)
                    ctx.stroke(drawRect)
                }
            }
        }
        ctx.restoreGState()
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

    private func drawCenteredLabel(_ text: String, center: CGPoint, font: UIFont, color: UIColor, in ctx: CGContext) {
        // Flip locally back to Y-up CoreText space so glyphs always render upright & subpixel-centered
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.scaleBy(x: 1, y: -1)
        let attr = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let line = CTLineCreateWithAttributedString(attr)
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: -bounds.midX, y: -bounds.midY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    // MARK: - Tile Prefetch, Disk Cache & One-Time Style Transform

    /// Prefetches OSM tiles along a planned route so background & offline 3D projection works seamlessly.
    func prefetchTiles(along coords: [CLLocationCoordinate2D], zoom: Int = 15) async -> Int {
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
        for item in targets.prefix(48) {
            if readRawTileFromDisk(z: item.z, x: item.x, y: item.y) != nil {
                continue
            }
            if await downloadAndCacheTile(z: item.z, x: item.x, y: item.y) {
                downloaded += 1
            }
        }
        return downloaded
    }

    private func loadOrScheduleTile(z: Int, x: Int, y: Int, isDaySunMode: Bool) -> UIImage? {
        let styleKey = "\(isDaySunMode ? "day" : "dark")_\(z)_\(x)_\(y)" as NSString
        if let cached = memoryCache.object(forKey: styleKey) {
            return cached
        }

        if let rawTile = readRawTileFromDisk(z: z, x: x, y: y),
           let styled = Self.styleTile(rawTile, isDaySunMode: isDaySunMode) {
            memoryCache.setObject(styled, forKey: styleKey)
            return styled
        }

        let rawKey = "\(z)_\(x)_\(y)"
        lock.lock()
        let alreadyFetching = inFlightTiles.contains(rawKey)
        if !alreadyFetching {
            inFlightTiles.insert(rawKey)
        }
        lock.unlock()

        if !alreadyFetching {
            Task.detached(priority: .utility) { [weak self] in
                _ = await self?.downloadAndCacheTile(z: z, x: x, y: y)
                self?.finishInFlightTile(rawKey)
            }
        }
        return nil
    }

    private static func styleTile(_ image: UIImage, isDaySunMode: Bool) -> UIImage? {
        guard let cgImage = image.cgImage else { return nil }
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0 else { return nil }

        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

        return pixels.withUnsafeMutableBytes { rawPtr -> UIImage? in
            guard let base = rawPtr.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: w,
                    height: h,
                    bitsPerComponent: 8,
                    bytesPerRow: w * 4,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                  ) else {
                return nil
            }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            let count = w * h
            for i in 0..<count {
                let idx = i * 4
                let b = bytes[idx]
                let g = bytes[idx + 1]
                let r = bytes[idx + 2]
                let out = transformTilePixel(r: r, g: g, b: b, isDaySunMode: isDaySunMode)
                bytes[idx] = out.b
                bytes[idx + 1] = out.g
                bytes[idx + 2] = out.r
                bytes[idx + 3] = 255
            }
            guard let outCG = ctx.makeImage() else { return nil }
            return UIImage(cgImage: outCG)
        }
    }

    private func finishInFlightTile(_ key: String) {
        lock.lock()
        inFlightTiles.remove(key)
        lock.unlock()
    }

    private func tileFileURL(z: Int, x: Int, y: Int) -> URL {
        diskDir.appendingPathComponent("\(z)_\(x)_\(y).png")
    }

    private func readRawTileFromDisk(z: Int, x: Int, y: Int) -> UIImage? {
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
            if let darkStyled = Self.styleTile(img, isDaySunMode: false) {
                memoryCache.setObject(darkStyled, forKey: "dark_\(z)_\(x)_\(y)" as NSString)
            }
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
