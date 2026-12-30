import UIKit
import CoreVideo
import CoreGraphics

/// Renders crisp circular-safe Tripper Dash cockpit frames for both:
/// - In-app Himalayan 450 TFT simulator (`UIImage`)
/// - VideoToolbox H.264 hardware encoder (`CVPixelBuffer`)
final class TripperDashRenderer {
    private var pool: CVPixelBufferPool?
    private var poolWidth: Int = 0
    private var poolHeight: Int = 0

    func renderFrame(
        size: CGSize,
        state: NavigationDisplayState,
        mapSnapshot: UIImage?
    ) -> (image: UIImage, pixelBuffer: CVPixelBuffer?) {
        // Wall-clock pulse (~1.25 Hz) so alert blink speed stays calm at 4, 12, or 15 FPS
        let pulsePhase = (Int(Date().timeIntervalSince1970 * 2.5) % 2) == 0

        let w = max(200, Int(size.width))
        let h = max(200, Int(size.height))
        let targetSize = CGSize(width: w, height: h)

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1.0
        format.opaque = true

        let image = UIGraphicsImageRenderer(size: targetSize, format: format).image { rendererCtx in
            let ctx = rendererCtx.cgContext
            let rect = CGRect(origin: .zero, size: targetSize)

            // Base Hanle Black background
            ctx.setFillColor(HimaTheme.uiBgPrimary.cgColor)
            ctx.fill(rect)

            let center = CGPoint(x: targetSize.width * 0.5, y: targetSize.height * 0.5)
            let radius = min(targetSize.width, targetSize.height) * 0.495

            ctx.saveGState()
            if w == h {
                ctx.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
                ctx.clip()
            }

            switch state.displayMode {
            case .map3D:
                drawMapMode(ctx: ctx, rect: rect, center: center, radius: radius, state: state, mapSnapshot: mapSnapshot)
            case .turnFocus:
                drawTurnFocusMode(ctx: ctx, rect: rect, center: center, radius: radius, state: state, pulse: pulsePhase)
            case .compassOffroad:
                drawCompassMode(ctx: ctx, rect: rect, center: center, radius: radius, state: state, pulse: pulsePhase)
            case .telemetryRadar:
                drawTelemetryRadarMode(ctx: ctx, rect: rect, center: center, radius: radius, state: state, pulse: pulsePhase)
            }

            // Continuous Upper-Semicircle Speed Rim Arc (Green = OK, Pulsing Red = Overspeed from street OR radar!)
            if w > h {
                let isOver = state.isOverspeeding || state.activeRadarAlert?.isOverspeeding == true
                let rimColor: UIColor = isOver ? (pulsePhase ? HimaTheme.uiAlertRed : UIColor(hex: "#FF6B6B")) : HimaTheme.uiSafeGreen
                let rimWidth: CGFloat = isOver ? 13 : 8
                ctx.setStrokeColor(rimColor.cgColor)
                ctx.setLineWidth(rimWidth)
                ctx.setLineCap(.round)
                // Upper dome arc centered on the real 526px circular glass (center = (263, 263), R = 263)
                let arcCenter = CGPoint(x: rect.width * 0.5, y: rect.width * 0.5)
                let arcRadius = rect.width * 0.5 - rimWidth * 0.5 - 3
                let belowHorizon = asin(min(0.95, max(0, (rect.height - arcCenter.y) / arcRadius)))
                ctx.addArc(center: arcCenter, radius: arcRadius, startAngle: .pi - belowHorizon, endAngle: belowHorizon, clockwise: false)
                ctx.strokePath()
            }

            // Active Radar Alert Ring & Pill overlay (Waze-style high visibility!)
            if let alert = state.activeRadarAlert {
                drawRadarOverride(ctx: ctx, rect: rect, center: center, radius: radius, displayMode: state.displayMode, alert: alert, pulse: pulsePhase)
            } else if w == h {
                // Subtle outer green speed-OK rim on round mode
                ctx.setStrokeColor(HimaTheme.uiSafeGreen.withAlphaComponent(0.75).cgColor)
                ctx.setLineWidth(5)
                ctx.strokeEllipse(in: CGRect(x: center.x - radius + 3, y: center.y - radius + 3, width: radius * 2 - 6, height: radius * 2 - 6))
            }

            // Tiny REC dot in top-right safe area
            if state.isRecording {
                let dotX = center.x + radius * 0.54
                let dotY = center.y - radius * 0.52
                ctx.setFillColor(HimaTheme.uiAlertRed.withAlphaComponent(pulsePhase ? 1.0 : 0.45).cgColor)
                ctx.fillEllipse(in: CGRect(x: dotX - 6, y: dotY - 6, width: 12, height: 12))
            }

            ctx.restoreGState()
        }

        let buffer = makePixelBuffer(from: image, width: w, height: h)
        return (image, buffer)
    }

    // MARK: - Mode 1: Map 3D / Moving Map

    private func drawMapMode(ctx: CGContext, rect: CGRect, center: CGPoint, radius: CGFloat, state: NavigationDisplayState, mapSnapshot: UIImage?) {
        if let snap = mapSnapshot {
            // Aspect-fill draw
            let scale = max(rect.width / snap.size.width, rect.height / snap.size.height)
            let drawSize = CGSize(width: snap.size.width * scale, height: snap.size.height * scale)
            let drawRect = CGRect(
                x: center.x - drawSize.width * 0.5,
                y: center.y - drawSize.height * 0.5,
                width: drawSize.width,
                height: drawSize.height
            )
            snap.draw(in: drawRect)

            // Dark readability scrim top & bottom
            ctx.setFillColor(UIColor.black.withAlphaComponent(0.28).cgColor)
            ctx.fill(rect)
        } else {
            // Stylized tactical grid placeholder when no map snapshot yet
            drawTacticalGrid(ctx: ctx, rect: rect)
            // Draw cyan route ribbon
            ctx.setStrokeColor(HimaTheme.uiRouteCyan.withAlphaComponent(0.85).cgColor)
            ctx.setLineWidth(10)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: center.x - 10, y: rect.maxY - 20))
            ctx.addCurve(
                to: CGPoint(x: center.x + 12, y: rect.minY + 95),
                control1: CGPoint(x: center.x + 48, y: center.y + 45),
                control2: CGPoint(x: center.x - 52, y: center.y - 30)
            )
            ctx.strokePath()
        }

        // Rider navigation chevron at lower center
        let riderY = center.y + radius * 0.16
        drawRiderChevron(ctx: ctx, at: CGPoint(x: center.x, y: riderY), size: 22)

        let isSplitViewport = rect.width > rect.height

        // Maneuver Banner: left-docked badge inside circular glass safe zone (keeps central road ahead wide open!)
        if isSplitViewport {
            if !state.suppressLocalTurnCard {
                if state.isNavigating {
                    let badgeRect = CGRect(x: 42, y: 158, width: 154, height: 54)
                    drawRoundedPanel(ctx: ctx, rect: badgeRect, fill: HimaTheme.uiBgCard.withAlphaComponent(0.84), stroke: HimaTheme.uiRouteCyan.withAlphaComponent(0.70), radius: 14)

                    if let icon = UIImage(systemName: state.maneuver.systemImage)?.withTintColor(HimaTheme.uiAmber, renderingMode: .alwaysOriginal) {
                        icon.draw(in: CGRect(x: badgeRect.minX + 9, y: badgeRect.midY - 13, width: 26, height: 26))
                    }
                    let distText = GeoMath.formatDistanceCompact(state.distanceToNextTurnMeters)
                    drawText(distText, in: CGRect(x: badgeRect.minX + 41, y: badgeRect.minY + 9, width: badgeRect.width - 49, height: 20), font: .systemFont(ofSize: 17, weight: .black), color: .white, align: .left)
                    let rawSub = state.currentInstruction.isEmpty ? "Continuá" : state.currentInstruction
                    let subText = cleanTurnInstruction(rawSub)
                    drawText(subText, in: CGRect(x: badgeRect.minX + 41, y: badgeRect.minY + 30, width: badgeRect.width - 49, height: 16), font: .systemFont(ofSize: 10.5, weight: .semibold), color: HimaTheme.uiRouteCyan, align: .left)
                } else {
                    let pillRect = CGRect(x: 46, y: 170, width: 114, height: 30)
                    drawRoundedPanel(ctx: ctx, rect: pillRect, fill: HimaTheme.uiBgCard.withAlphaComponent(0.80), stroke: HimaTheme.uiAmber.withAlphaComponent(0.55), radius: 12)
                    drawText("\(GeoMath.cardinalDirection(for: state.courseDegrees)) \(Int(state.courseDegrees))°", in: pillRect.insetBy(dx: 8, dy: 6), font: .systemFont(ofSize: 13, weight: .bold), color: HimaTheme.uiAmber, align: .center)
                }
            }

            // Compact right-docked street maxspeed sign inside circular bezel when no radar alert is active
            if state.activeRadarAlert == nil, let limit = state.speedLimitKmh {
                drawSpeedLimitSign(ctx: ctx, center: CGPoint(x: rect.maxX - 64, y: 192), radius: 21, limit: limit)
            }

            let stripW = min(rect.width * 0.58, 296)
            let stripH: CGFloat = 30
            let stripRect = CGRect(x: center.x - stripW * 0.5, y: rect.maxY - stripH - 6, width: stripW, height: stripH)
            drawRoundedPanel(ctx: ctx, rect: stripRect, fill: HimaTheme.uiBgCard.withAlphaComponent(0.86), stroke: HimaTheme.uiAmber.withAlphaComponent(0.42), radius: 15)
            let etaPart = state.isNavigating ? "\(GeoMath.formatETA(remainingSeconds: state.remainingTimeSeconds))  •  \(GeoMath.formatDistanceCompact(state.remainingDistanceMeters))" : "ALT \(Int(state.altitudeMeters)) m"
            let radarPart = state.nearestRadarDistanceMeters.map { "  •  R \(GeoMath.formatDistanceCompact($0))" } ?? ""
            drawText(etaPart + radarPart, in: stripRect.insetBy(dx: 10, dy: 6), font: .monospacedDigitSystemFont(ofSize: 12, weight: .bold), color: HimaTheme.uiRouteCyan, align: .center)
            return
        }

        // Top Maneuver Banner (round 480x480 mode)
        if state.isNavigating {
            let bannerW = min(rect.width * 0.78, 340)
            let bannerH: CGFloat = 74
            let bannerRect = CGRect(x: center.x - bannerW * 0.5, y: max(22, center.y - radius * 0.80), width: bannerW, height: bannerH)
            drawRoundedPanel(ctx: ctx, rect: bannerRect, fill: HimaTheme.uiBgCard.withAlphaComponent(0.92), stroke: HimaTheme.uiRouteCyan.withAlphaComponent(0.75), radius: 22)

            if let icon = UIImage(systemName: state.maneuver.systemImage)?.withTintColor(HimaTheme.uiAmber, renderingMode: .alwaysOriginal) {
                icon.draw(in: CGRect(x: bannerRect.minX + 16, y: bannerRect.midY - 20, width: 40, height: 40))
            }

            let distText = GeoMath.formatDistance(state.distanceToNextTurnMeters)
            drawText(distText, in: CGRect(x: bannerRect.minX + 66, y: bannerRect.minY + 10, width: bannerRect.width - 78, height: 32), font: .systemFont(ofSize: 27, weight: .black), color: .white, align: .left)

            let subText = state.currentInstruction.isEmpty ? "Continuá" : state.currentInstruction
            drawText(subText, in: CGRect(x: bannerRect.minX + 66, y: bannerRect.minY + 42, width: bannerRect.width - 78, height: 22), font: .systemFont(ofSize: 15, weight: .semibold), color: UIColor(white: 0.82, alpha: 1), align: .left)
        } else {
            let pillW = min(rect.width * 0.58, 220)
            let pillRect = CGRect(x: center.x - pillW * 0.5, y: max(28, center.y - radius * 0.76), width: pillW, height: 36)
            drawRoundedPanel(ctx: ctx, rect: pillRect, fill: HimaTheme.uiBgCard.withAlphaComponent(0.86), stroke: HimaTheme.uiAmber.withAlphaComponent(0.55), radius: 18)
            drawText("HIMADASH • \(GeoMath.cardinalDirection(for: state.courseDegrees)) \(Int(state.courseDegrees))°", in: pillRect.insetBy(dx: 8, dy: 8), font: .systemFont(ofSize: 14, weight: .bold), color: HimaTheme.uiAmber, align: .center)
        }

        // Bottom HUD Capsule (round 480x480 mode)
        let hudW = min(rect.width * 0.76, 320)
        let hudH: CGFloat = 76
        let hudRect = CGRect(x: center.x - hudW * 0.5, y: min(rect.maxY - hudH - 22, center.y + radius * 0.44), width: hudW, height: hudH)
        drawRoundedPanel(ctx: ctx, rect: hudRect, fill: HimaTheme.uiBgCard.withAlphaComponent(0.92), stroke: HimaTheme.uiAmber.withAlphaComponent(0.45), radius: 24)

        // Speed on left
        let speedStr = "\(Int(state.speedKmh.rounded()))"
        drawText(speedStr, in: CGRect(x: hudRect.minX + 18, y: hudRect.minY + 8, width: 92, height: 42), font: .monospacedDigitSystemFont(ofSize: 38, weight: .black), color: .white, align: .center)
        drawText("KM/H", in: CGRect(x: hudRect.minX + 18, y: hudRect.minY + 48, width: 92, height: 18), font: .systemFont(ofSize: 11, weight: .bold), color: HimaTheme.uiAmber, align: .center)

        // Center ETA or Trip
        if state.isNavigating {
            let etaStr = GeoMath.formatETA(remainingSeconds: state.remainingTimeSeconds)
            let remStr = GeoMath.formatDistanceCompact(state.remainingDistanceMeters)
            drawText(etaStr, in: CGRect(x: hudRect.midX - 54, y: hudRect.minY + 14, width: 108, height: 28), font: .monospacedDigitSystemFont(ofSize: 23, weight: .bold), color: HimaTheme.uiRouteCyan, align: .center)
            drawText(remStr, in: CGRect(x: hudRect.midX - 54, y: hudRect.minY + 44, width: 108, height: 20), font: .systemFont(ofSize: 14, weight: .semibold), color: UIColor(white: 0.78, alpha: 1), align: .center)
        } else {
            let altStr = "\(Int(state.altitudeMeters)) m"
            drawText(altStr, in: CGRect(x: hudRect.midX - 54, y: hudRect.minY + 14, width: 108, height: 28), font: .monospacedDigitSystemFont(ofSize: 22, weight: .bold), color: UIColor(white: 0.92, alpha: 1), align: .center)
            drawText("ALTITUD", in: CGRect(x: hudRect.midX - 54, y: hudRect.minY + 44, width: 108, height: 18), font: .systemFont(ofSize: 11, weight: .bold), color: UIColor(white: 0.65, alpha: 1), align: .center)
        }

        // Right: Speed Limit sign if available
        if let limit = state.speedLimitKmh {
            drawSpeedLimitSign(ctx: ctx, center: CGPoint(x: hudRect.maxX - 44, y: hudRect.midY), radius: 24, limit: limit)
        } else if let nearest = state.nearestRadarDistanceMeters, nearest < 3000 {
            drawText(GeoMath.formatDistanceCompact(nearest), in: CGRect(x: hudRect.maxX - 84, y: hudRect.minY + 18, width: 70, height: 22), font: .systemFont(ofSize: 15, weight: .bold), color: HimaTheme.uiAmber, align: .center)
            drawText("RADAR", in: CGRect(x: hudRect.maxX - 84, y: hudRect.minY + 42, width: 70, height: 16), font: .systemFont(ofSize: 10, weight: .bold), color: UIColor(white: 0.7, alpha: 1), align: .center)
        }
    }

    // MARK: - Mode 2: Turn Focus (Ultra-High Contrast)

    private func drawTurnFocusMode(ctx: CGContext, rect: CGRect, center: CGPoint, radius: CGFloat, state: NavigationDisplayState, pulse: Bool) {
        drawTacticalGrid(ctx: ctx, rect: rect)

        let iconName = state.isNavigating ? state.maneuver.systemImage : "safari.fill"
        let iconColor = state.isNavigating ? HimaTheme.uiAmber : HimaTheme.uiRouteCyan
        let mainLabel = state.isNavigating ? GeoMath.formatDistanceCompact(state.distanceToNextTurnMeters) : "\(Int(state.speedKmh.rounded())) km/h"
        let rawSub = state.isNavigating ? (state.currentInstruction.isEmpty ? "Seguí derecho" : state.currentInstruction) : "Sin ruta activa"
        let subLabel = cleanTurnInstruction(rawSub)

        if rect.width > rect.height {
            if let alert = state.activeRadarAlert {
                // Zero-overlap 2-column split inside safe circular dome
                let leftX: CGFloat = 182
                if let icon = UIImage(systemName: iconName)?.withTintColor(iconColor, renderingMode: .alwaysOriginal) {
                    let s: CGFloat = 68
                    icon.draw(in: CGRect(x: leftX - s * 0.5, y: 74, width: s, height: s))
                }
                drawText(mainLabel, in: CGRect(x: leftX - 96, y: 146, width: 192, height: 48), font: .monospacedDigitSystemFont(ofSize: 40, weight: .black), color: .white, align: .center)
                drawText(subLabel, in: CGRect(x: leftX - 94, y: 198, width: 188, height: 24), font: .systemFont(ofSize: 15, weight: .bold), color: HimaTheme.uiRouteCyan, align: .center)

                // Subtle divider between turn column and radar card
                ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.14).cgColor)
                ctx.setLineWidth(1.5)
                ctx.move(to: CGPoint(x: 289, y: 128))
                ctx.addLine(to: CGPoint(x: 289, y: 228))
                ctx.strokePath()

                drawSplitRadarCard(ctx: ctx, center: CGPoint(x: 364, y: 180), alert: alert, pulse: pulse)
            } else {
                if let icon = UIImage(systemName: iconName)?.withTintColor(iconColor, renderingMode: .alwaysOriginal) {
                    let s: CGFloat = 78
                    icon.draw(in: CGRect(x: center.x - s * 0.5, y: 66, width: s, height: s))
                }
                drawText(mainLabel, in: CGRect(x: center.x - 160, y: 146, width: 320, height: 54), font: .monospacedDigitSystemFont(ofSize: 46, weight: .black), color: .white, align: .center)
                drawText(subLabel, in: CGRect(x: center.x - 160, y: 202, width: 320, height: 26), font: .systemFont(ofSize: 18, weight: .bold), color: HimaTheme.uiRouteCyan, align: .center)
            }

            drawSplitFooterStrip(ctx: ctx, rect: rect, center: center, state: state)
            return
        }

        // Round 480x480 layout
        let iconSize = min(rect.width, rect.height) * 0.30
        if let icon = UIImage(systemName: iconName)?.withTintColor(iconColor, renderingMode: .alwaysOriginal) {
            icon.draw(in: CGRect(x: center.x - iconSize * 0.5, y: center.y - iconSize * 0.92, width: iconSize, height: iconSize))
        }

        let roundMain = state.isNavigating ? GeoMath.formatDistance(state.distanceToNextTurnMeters) : "\(Int(state.speedKmh.rounded())) km/h"
        drawText(roundMain, in: CGRect(x: center.x - 160, y: center.y + 8, width: 320, height: 64), font: .monospacedDigitSystemFont(ofSize: 54, weight: .black), color: .white, align: .center)
        drawText(rawSub, in: CGRect(x: center.x - 150, y: center.y + 74, width: 300, height: 48), font: .systemFont(ofSize: 19, weight: .bold), color: HimaTheme.uiRouteCyan, align: .center)

        if state.isNavigating {
            let bottomText = "ETA \(GeoMath.formatETA(remainingSeconds: state.remainingTimeSeconds))  •  \(GeoMath.formatDistanceCompact(state.remainingDistanceMeters))"
            drawText(bottomText, in: CGRect(x: center.x - 140, y: center.y + radius * 0.56, width: 280, height: 28), font: .systemFont(ofSize: 17, weight: .bold), color: UIColor(white: 0.85, alpha: 1), align: .center)
        }
    }

    // MARK: - Mode 3: Off-Road Compass (Ripio / Ruta 40)

    private func compassMeta(for degrees: Double) -> (short: String, full: String, left: String, right: String) {
        let shorts = ["N", "NE", "E", "SE", "S", "SO", "O", "NO"]
        let fulls = ["NORTE", "NORESTE", "ESTE", "SURESTE", "SUR", "SUROESTE", "OESTE", "NOROESTE"]
        let norm = (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let idx = Int((norm / 45.0).rounded()) % 8
        return (shorts[idx], fulls[idx], shorts[(idx + 7) % 8], shorts[(idx + 1) % 8])
    }

    private func drawCompassMode(ctx: CGContext, rect: CGRect, center: CGPoint, radius: CGFloat, state: NavigationDisplayState, pulse: Bool) {
        if rect.width > rect.height {
            // Option 4: Barra Táctica + Doble Tarjeta (zero layout jump when radar alert activates!)
            drawTacticalGrid(ctx: ctx, rect: rect)

            let norm = (state.courseDegrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
            let meta = compassMeta(for: norm)
            let degInt = Int(norm.rounded()) % 360

            // Slimmer top directional pill bar safely inside the upper semicircle border
            let barW: CGFloat = 214
            let barH: CGFloat = 34
            let barRect = CGRect(x: center.x - barW * 0.5, y: 84, width: barW, height: barH)
            drawRoundedPanel(ctx: ctx, rect: barRect, fill: UIColor.white.withAlphaComponent(0.06), stroke: UIColor.white.withAlphaComponent(0.20), radius: 17)

            drawText("← \(meta.left)", in: CGRect(x: barRect.minX + 12, y: barRect.minY + 9, width: 52, height: 18), font: .systemFont(ofSize: 11.5, weight: .bold), color: UIColor.white.withAlphaComponent(0.58), align: .left)
            drawText("\(meta.short) \(degInt)°", in: CGRect(x: center.x - 46, y: barRect.minY + 8, width: 92, height: 20), font: .monospacedDigitSystemFont(ofSize: 14.5, weight: .black), color: HimaTheme.uiAmber, align: .center)
            drawText("\(meta.right) →", in: CGRect(x: barRect.maxX - 64, y: barRect.minY + 9, width: 52, height: 18), font: .systemFont(ofSize: 11.5, weight: .bold), color: UIColor.white.withAlphaComponent(0.58), align: .right)

            // Sliding red North indicator dot along bottom edge of top pill bar
            let rawDiff = (0 - norm).truncatingRemainder(dividingBy: 360)
            let nDiff = (rawDiff + 540).truncatingRemainder(dividingBy: 360) - 180
            let dotNorm = max(-1.0, min(1.0, nDiff / 120.0))
            let dotX = center.x + CGFloat(dotNorm) * 84.0
            let dotY = barRect.maxY
            ctx.setFillColor(HimaTheme.uiAlertRed.cgColor)
            ctx.fillEllipse(in: CGRect(x: dotX - 4.5, y: dotY - 4.5, width: 9, height: 9))

            // Two balanced glass cards (y = 130..236, x = 99..427)
            let cardY: CGFloat = 130
            let cardH: CGFloat = 106
            let cardW: CGFloat = 158
            let gap: CGFloat = 12
            let leftRect = CGRect(x: center.x - cardW - gap * 0.5, y: cardY, width: cardW, height: cardH)
            let rightRect = CGRect(x: center.x + gap * 0.5, y: cardY, width: cardW, height: cardH)

            // Left Card: Heading
            drawRoundedPanel(ctx: ctx, rect: leftRect, fill: UIColor(hex: "#121822").withAlphaComponent(0.88), stroke: HimaTheme.uiRouteCyan.withAlphaComponent(0.45), radius: 18)
            let leftAccent = UIBezierPath(roundedRect: CGRect(x: leftRect.minX + 18, y: leftRect.minY + 11, width: cardW - 36, height: 4), cornerRadius: 2)
            ctx.setFillColor(HimaTheme.uiAmber.cgColor)
            ctx.addPath(leftAccent.cgPath)
            ctx.fillPath()

            drawText(meta.short, in: CGRect(x: leftRect.minX + 8, y: leftRect.minY + 20, width: cardW - 16, height: 50), font: .systemFont(ofSize: 44, weight: .black), color: .white, align: .center)
            drawText("\(meta.full) • \(degInt)°", in: CGRect(x: leftRect.minX + 8, y: leftRect.minY + 74, width: cardW - 16, height: 20), font: .monospacedDigitSystemFont(ofSize: 12.5, weight: .bold), color: HimaTheme.uiRouteCyan, align: .center)

            // Right Card: Morphs in-place between status and active radar alert
            if let alert = state.activeRadarAlert {
                let colors = radarColors(for: alert, pulse: pulse)
                drawRoundedPanel(ctx: ctx, rect: rightRect, fill: colors.fill, stroke: colors.stroke, radius: 18)

                let title = alert.isOverspeeding ? "¡BAJÁ!" : alert.kind.shortLabel
                drawText(title, in: CGRect(x: rightRect.minX + 14, y: rightRect.minY + 14, width: cardW - 64, height: 18), font: .systemFont(ofSize: 12, weight: .black), color: .white, align: .left)
                drawText(GeoMath.formatDistanceCompact(alert.distanceMeters), in: CGRect(x: rightRect.minX + 14, y: rightRect.minY + 38, width: cardW - 58, height: 32), font: .monospacedDigitSystemFont(ofSize: 26, weight: .black), color: .white, align: .left)
                let camLabel = alert.name.isEmpty ? "Radar detectado" : alert.name
                drawText(camLabel, in: CGRect(x: rightRect.minX + 14, y: rightRect.minY + 74, width: cardW - 28, height: 18), font: .systemFont(ofSize: 11.5, weight: .bold), color: UIColor.white.withAlphaComponent(0.90), align: .left)

                if let limit = alert.speedLimitKmh {
                    drawSpeedLimitSign(ctx: ctx, center: CGPoint(x: rightRect.maxX - 30, y: rightRect.minY + 34), radius: 21, limit: limit)
                } else if let icon = UIImage(systemName: alert.kind.systemImage)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                    icon.draw(in: CGRect(x: rightRect.maxX - 44, y: rightRect.minY + 20, width: 28, height: 28))
                }
            } else {
                drawRoundedPanel(ctx: ctx, rect: rightRect, fill: UIColor(hex: "#121822").withAlphaComponent(0.88), stroke: HimaTheme.uiSafeGreen.withAlphaComponent(0.45), radius: 18)
                let rightAccent = UIBezierPath(roundedRect: CGRect(x: rightRect.minX + 18, y: rightRect.minY + 11, width: cardW - 36, height: 4), cornerRadius: 2)
                ctx.setFillColor(HimaTheme.uiSafeGreen.cgColor)
                ctx.addPath(rightAccent.cgPath)
                ctx.fillPath()

                let statusLabel = state.nearestRadarDistanceMeters != nil ? "PRÓX. RADAR" : "SIN RADARES"
                let mainDist = state.nearestRadarDistanceMeters.map { GeoMath.formatDistanceCompact($0) } ?? "LIMPIO"
                drawText(statusLabel, in: CGRect(x: rightRect.minX + 8, y: rightRect.minY + 20, width: cardW - 16, height: 16), font: .systemFont(ofSize: 11, weight: .black), color: HimaTheme.uiSafeGreen, align: .center)
                drawText(mainDist, in: CGRect(x: rightRect.minX + 8, y: rightRect.minY + 38, width: cardW - 16, height: 34), font: .monospacedDigitSystemFont(ofSize: 28, weight: .black), color: .white, align: .center)
                drawText("ALT \(Int(state.altitudeMeters.rounded())) m s.n.m.", in: CGRect(x: rightRect.minX + 8, y: rightRect.minY + 75, width: cardW - 16, height: 18), font: .systemFont(ofSize: 12.5, weight: .bold), color: HimaTheme.uiAmber, align: .center)
            }

            drawSplitFooterStrip(ctx: ctx, rect: rect, center: center, state: state)
            return
        }

        // Round 480x480 compass layout
        let compassCenter = center
        let compassR = min(rect.width, rect.height) * 0.37

        ctx.setStrokeColor(UIColor(white: 0.32, alpha: 1).cgColor)
        ctx.setLineWidth(2)
        ctx.strokeEllipse(in: CGRect(x: compassCenter.x - compassR, y: compassCenter.y - compassR, width: compassR * 2, height: compassR * 2))

        for deg in stride(from: 0, to: 360, by: 15) {
            let relDeg = Double(deg) - state.courseDegrees - 90.0
            let rad = GeoMath.degreesToRadians(relDeg)
            let isMajor = deg % 90 == 0
            let isMid = deg % 45 == 0
            let innerR = compassR - (isMajor ? 22 : (isMid ? 12 : 8))
            let p1 = CGPoint(x: compassCenter.x + CGFloat(cos(rad)) * innerR, y: compassCenter.y + CGFloat(sin(rad)) * innerR)
            let p2 = CGPoint(x: compassCenter.x + CGFloat(cos(rad)) * compassR, y: compassCenter.y + CGFloat(sin(rad)) * compassR)

            ctx.setStrokeColor((deg == 0 ? HimaTheme.uiAlertRed : (isMajor ? HimaTheme.uiAmber : UIColor(white: 0.55, alpha: 1))).cgColor)
            ctx.setLineWidth(isMajor ? 4 : 2)
            ctx.move(to: p1)
            ctx.addLine(to: p2)
            ctx.strokePath()

            if isMajor {
                let label = deg == 0 ? "N" : (deg == 90 ? "E" : (deg == 180 ? "S" : "O"))
                let lr = compassR - 42
                let lx = compassCenter.x + CGFloat(cos(rad)) * lr
                let ly = compassCenter.y + CGFloat(sin(rad)) * lr
                drawText(label, in: CGRect(x: lx - 14, y: ly - 12, width: 28, height: 24), font: .systemFont(ofSize: 21, weight: .black), color: deg == 0 ? HimaTheme.uiAlertRed : HimaTheme.uiAmber, align: .center)
            }
        }

        ctx.setFillColor(HimaTheme.uiAmber.cgColor)
        ctx.move(to: CGPoint(x: compassCenter.x, y: compassCenter.y - compassR - 3))
        ctx.addLine(to: CGPoint(x: compassCenter.x - 10, y: compassCenter.y - compassR - 19))
        ctx.addLine(to: CGPoint(x: compassCenter.x + 10, y: compassCenter.y - compassR - 19))
        ctx.closePath()
        ctx.fillPath()

        // Round 480x480 center telemetry
        drawText("\(Int(state.courseDegrees.rounded()))° \(GeoMath.cardinalDirection(for: state.courseDegrees))", in: CGRect(x: center.x - 110, y: center.y - 52, width: 220, height: 34), font: .monospacedDigitSystemFont(ofSize: 28, weight: .bold), color: HimaTheme.uiAmber, align: .center)
        drawText("\(Int(state.speedKmh.rounded())) km/h", in: CGRect(x: center.x - 110, y: center.y - 10, width: 220, height: 42), font: .monospacedDigitSystemFont(ofSize: 34, weight: .black), color: .white, align: .center)
        drawText("ALT \(Int(state.altitudeMeters.rounded())) m s.n.m.", in: CGRect(x: center.x - 120, y: center.y + 38, width: 240, height: 24), font: .systemFont(ofSize: 16, weight: .bold), color: HimaTheme.uiRouteCyan, align: .center)
    }

    // MARK: - Mode 4: Telemetry & Radar Focus

    private func drawTelemetryRadarMode(ctx: CGContext, rect: CGRect, center: CGPoint, radius: CGFloat, state: NavigationDisplayState, pulse: Bool) {
        drawTacticalGrid(ctx: ctx, rect: rect)

        if rect.width > rect.height {
            if let alert = state.activeRadarAlert {
                // Dedicated full-width radar alert card inside circular safe dome (x: 96..430, y: 118..238)
                let colors = radarColors(for: alert, pulse: pulse)
                let cardRect = CGRect(x: 96, y: 118, width: 334, height: 120)
                drawRoundedPanel(ctx: ctx, rect: cardRect, fill: colors.fill, stroke: colors.stroke, radius: 22)

                let signCenter = CGPoint(x: 158, y: 178)
                if let limit = alert.speedLimitKmh {
                    drawSpeedLimitSign(ctx: ctx, center: signCenter, radius: 38, limit: limit)
                } else if let icon = UIImage(systemName: alert.kind.systemImage)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                    icon.draw(in: CGRect(x: signCenter.x - 28, y: signCenter.y - 28, width: 56, height: 56))
                }

                let textX: CGFloat = 212
                let textW = cardRect.maxX - textX - 14
                let headline = alert.isOverspeeding ? "¡BAJÁ LA VELOCIDAD!" : alert.kind.displayName.uppercased()
                drawText(headline, in: CGRect(x: textX, y: 132, width: textW, height: 18), font: .systemFont(ofSize: 13, weight: .black), color: .white, align: .left)
                drawText(GeoMath.formatDistanceCompact(alert.distanceMeters), in: CGRect(x: textX, y: 152, width: textW, height: 48), font: .monospacedDigitSystemFont(ofSize: 42, weight: .black), color: .white, align: .left)
                let camLabel = alert.name.isEmpty ? "Radar detectado" : alert.name
                drawText(camLabel, in: CGRect(x: textX, y: 202, width: textW, height: 20), font: .systemFont(ofSize: 13, weight: .bold), color: UIColor.white.withAlphaComponent(0.90), align: .left)
            } else {
                let statusTitle = state.nearestRadarDistanceMeters != nil ? "PRÓXIMO RADAR" : "SIN RADARES CERCA"
                drawText(statusTitle, in: CGRect(x: center.x - 160, y: 100, width: 320, height: 20), font: .systemFont(ofSize: 14, weight: .black), color: HimaTheme.uiSafeGreen, align: .center)

                let mainText = state.nearestRadarDistanceMeters.map { GeoMath.formatDistanceCompact($0) } ?? "LIMPIO"
                drawText(mainText, in: CGRect(x: center.x - 160, y: 124, width: 320, height: 56), font: .monospacedDigitSystemFont(ofSize: 48, weight: .black), color: .white, align: .center)

                let metaText = "ALT \(Int(state.altitudeMeters)) m  •  \(GeoMath.formatChrono(state.recordedDurationSeconds))"
                if let limit = state.speedLimitKmh {
                    drawSpeedLimitSign(ctx: ctx, center: CGPoint(x: center.x - 86, y: 206), radius: 17, limit: limit)
                    drawText(metaText, in: CGRect(x: center.x - 60, y: 196, width: 220, height: 22), font: .monospacedDigitSystemFont(ofSize: 15, weight: .bold), color: HimaTheme.uiAmber, align: .left)
                } else {
                    drawText(metaText, in: CGRect(x: center.x - 160, y: 196, width: 320, height: 24), font: .monospacedDigitSystemFont(ofSize: 17, weight: .bold), color: HimaTheme.uiAmber, align: .center)
                }
            }

            drawSplitFooterStrip(ctx: ctx, rect: rect, center: center, state: state)
            return
        }

        // Round 480x480 layout: giant speedometer
        drawText("\(Int(state.speedKmh.rounded()))", in: CGRect(x: center.x - 150, y: center.y - 84, width: 300, height: 110), font: .monospacedDigitSystemFont(ofSize: 96, weight: .black), color: .white, align: .center)
        drawText("KM/H", in: CGRect(x: center.x - 80, y: center.y + 22, width: 160, height: 24), font: .systemFont(ofSize: 18, weight: .black), color: HimaTheme.uiAmber, align: .center)

        let tripStr = GeoMath.formatDistanceCompact(state.recordedDistanceMeters)
        let durStr = GeoMath.formatChrono(state.recordedDurationSeconds)
        drawText("VIAJE \(tripStr)   •   \(durStr)", in: CGRect(x: center.x - 150, y: center.y + 62, width: 300, height: 26), font: .monospacedDigitSystemFont(ofSize: 16, weight: .bold), color: UIColor(white: 0.85, alpha: 1), align: .center)

        let radarText: String
        if let dist = state.nearestRadarDistanceMeters {
            radarText = "PRÓX. RADAR: \(GeoMath.formatDistance(dist))"
        } else {
            radarText = "SIN RADARES CERCANOS"
        }
        drawText(radarText, in: CGRect(x: center.x - 150, y: center.y + 98, width: 300, height: 24), font: .systemFont(ofSize: 15, weight: .bold), color: state.activeRadarAlert != nil ? HimaTheme.uiAlertRed : HimaTheme.uiSafeGreen, align: .center)
    }

    // MARK: - Split-Screen Helpers (526x300)

    private func cleanTurnInstruction(_ text: String) -> String {
        let prefixes = ["Tomá ", "Seguí por ", "Continuá hacia ", "Doblá en ", "Salí por "]
        for prefix in prefixes where text.lowercased().hasPrefix(prefix.lowercased()) {
            return String(text.dropFirst(prefix.count))
        }
        return text
    }

    private func radarColors(for alert: ActiveRadarAlert, pulse: Bool) -> (fill: UIColor, stroke: UIColor) {
        if alert.isOverspeeding {
            let fill = pulse ? UIColor(hex: "#DC2626").withAlphaComponent(0.96) : UIColor(hex: "#B91C1C").withAlphaComponent(0.94)
            return (fill, .white)
        } else if alert.severity == .imminent {
            return (UIColor(hex: "#D94614").withAlphaComponent(0.94), UIColor(hex: "#FFCDD2"))
        } else {
            return (UIColor(hex: "#D98A0C").withAlphaComponent(0.93), UIColor(hex: "#FFE0A3"))
        }
    }

    private func drawSplitRadarCard(ctx: CGContext, center: CGPoint, alert: ActiveRadarAlert, pulse: Bool) {
        let cardSize = CGSize(width: 126, height: 118)
        let cardRect = CGRect(x: center.x - cardSize.width * 0.5, y: center.y - cardSize.height * 0.5, width: cardSize.width, height: cardSize.height)
        let colors = radarColors(for: alert, pulse: pulse)
        drawRoundedPanel(ctx: ctx, rect: cardRect, fill: colors.fill, stroke: colors.stroke, radius: 18)

        let title = alert.isOverspeeding ? "¡BAJÁ!" : alert.kind.shortLabel
        drawText(title, in: CGRect(x: cardRect.minX + 6, y: cardRect.minY + 9, width: cardRect.width - 12, height: 16), font: .systemFont(ofSize: 12, weight: .black), color: .white, align: .center)

        if let limit = alert.speedLimitKmh {
            drawSpeedLimitSign(ctx: ctx, center: CGPoint(x: center.x, y: center.y - 2), radius: 24, limit: limit)
        } else if let icon = UIImage(systemName: alert.kind.systemImage)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
            icon.draw(in: CGRect(x: center.x - 19, y: center.y - 21, width: 38, height: 38))
        }

        drawText(GeoMath.formatDistanceCompact(alert.distanceMeters), in: CGRect(x: cardRect.minX + 6, y: cardRect.maxY - 31, width: cardRect.width - 12, height: 24), font: .monospacedDigitSystemFont(ofSize: 20, weight: .black), color: .white, align: .center)
    }

    private func drawSplitFooterStrip(ctx: CGContext, rect: CGRect, center: CGPoint, state: NavigationDisplayState) {
        let stripW = min(rect.width * 0.62, 310)
        let stripH: CGFloat = 30
        let stripRect = CGRect(x: center.x - stripW * 0.5, y: rect.maxY - stripH - 7, width: stripW, height: stripH)
        drawRoundedPanel(ctx: ctx, rect: stripRect, fill: HimaTheme.uiBgCard.withAlphaComponent(0.86), stroke: HimaTheme.uiAmber.withAlphaComponent(0.42), radius: 15)
        let etaPart = state.isNavigating ? "\(GeoMath.formatETA(remainingSeconds: state.remainingTimeSeconds))  •  \(GeoMath.formatDistanceCompact(state.remainingDistanceMeters))" : "ALT \(Int(state.altitudeMeters)) m"
        let radarPart = state.nearestRadarDistanceMeters.map { "  •  R \(GeoMath.formatDistanceCompact($0))" } ?? ""
        drawText(etaPart + radarPart, in: stripRect.insetBy(dx: 10, dy: 6), font: .monospacedDigitSystemFont(ofSize: 12, weight: .bold), color: HimaTheme.uiRouteCyan, align: .center)
    }

    // MARK: - Radar Override Overlay

    private func drawRadarOverride(ctx: CGContext, rect: CGRect, center: CGPoint, radius: CGFloat, displayMode: DashDisplayMode, alert: ActiveRadarAlert, pulse: Bool) {
        let ringColor: UIColor
        if alert.isOverspeeding {
            ringColor = pulse ? HimaTheme.uiAlertRed : UIColor(hex: "#FF6B6B")
        } else if alert.severity == .imminent {
            ringColor = HimaTheme.uiAlertRed
        } else {
            ringColor = HimaTheme.uiAmber
        }

        // High-contrast outer alert ring (round mode only; 526x300 uses the upper-semicircle green/red speed rim)
        if rect.width == rect.height {
            ctx.setStrokeColor(ringColor.cgColor)
            ctx.setLineWidth(alert.isOverspeeding ? 14 : 9)
            ctx.strokeEllipse(in: CGRect(x: center.x - radius + 7, y: center.y - radius + 7, width: radius * 2 - 14, height: radius * 2 - 14))
        }

        // Minimalist right-docked radar badge in 526x300 split-screen ONLY in Map mode
        // (Giros, Brújula y Radar render integrated zero-overlap radar cards)
        if rect.width > rect.height {
            guard displayMode == .map3D else { return }
            let badgeW: CGFloat = 154
            let badgeRect = CGRect(x: rect.maxX - badgeW - 42, y: 158, width: badgeW, height: 54)
            drawRoundedPanel(ctx: ctx, rect: badgeRect, fill: ringColor.withAlphaComponent(0.94), stroke: .white.withAlphaComponent(0.9), radius: 16)
            if let limit = alert.speedLimitKmh {
                drawSpeedLimitSign(ctx: ctx, center: CGPoint(x: badgeRect.maxX - 26, y: badgeRect.midY), radius: 18, limit: limit)
            } else if let icon = UIImage(systemName: alert.kind.systemImage)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                icon.draw(in: CGRect(x: badgeRect.maxX - 40, y: badgeRect.midY - 14, width: 28, height: 28))
            }
            let shortTitle = alert.isOverspeeding ? "¡BAJÁ!" : alert.kind.shortLabel
            drawText(shortTitle, in: CGRect(x: badgeRect.minX + 8, y: badgeRect.minY + 9, width: badgeRect.width - 60, height: 15), font: .systemFont(ofSize: 11, weight: .black), color: .white, align: .right)
            drawText(GeoMath.formatDistanceCompact(alert.distanceMeters), in: CGRect(x: badgeRect.minX + 8, y: badgeRect.minY + 24, width: badgeRect.width - 60, height: 22), font: .monospacedDigitSystemFont(ofSize: 18, weight: .black), color: .white, align: .right)
            return
        }

        // Prominent floating Waze-style alert pill (round 480x480 mode)
        let pillW = min(rect.width * 0.82, 330)
        let pillH: CGFloat = 78
        let pillRect = CGRect(x: center.x - pillW * 0.5, y: max(22, center.y - radius * 0.78), width: pillW, height: pillH)
        drawRoundedPanel(ctx: ctx, rect: pillRect, fill: ringColor.withAlphaComponent(0.95), stroke: .white.withAlphaComponent(0.85), radius: 26)

        if let icon = UIImage(systemName: alert.kind.systemImage)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
            icon.draw(in: CGRect(x: pillRect.minX + 18, y: pillRect.midY - 21, width: 42, height: 42))
        }

        let title = alert.isOverspeeding ? "¡BAJÁ LA VELOCIDAD!" : alert.kind.shortLabel
        drawText(title, in: CGRect(x: pillRect.minX + 68, y: pillRect.minY + 12, width: pillRect.width - 142, height: 24), font: .systemFont(ofSize: 16, weight: .black), color: .white, align: .left)
        drawText(GeoMath.formatDistance(alert.distanceMeters), in: CGRect(x: pillRect.minX + 68, y: pillRect.minY + 34, width: pillRect.width - 142, height: 34), font: .monospacedDigitSystemFont(ofSize: 29, weight: .black), color: .white, align: .left)

        if let limit = alert.speedLimitKmh {
            drawSpeedLimitSign(ctx: ctx, center: CGPoint(x: pillRect.maxX - 42, y: pillRect.midY), radius: 26, limit: limit)
        }
    }

    // MARK: - Drawing Primitives

    private func drawTacticalGrid(ctx: CGContext, rect: CGRect) {
        ctx.setFillColor(UIColor(hex: "#0A0E14").cgColor)
        ctx.fill(rect)
        ctx.setStrokeColor(UIColor(white: 0.18, alpha: 0.5).cgColor)
        ctx.setLineWidth(1)
        let step: CGFloat = 40
        for x in stride(from: CGFloat(0), through: rect.width, by: step) {
            ctx.move(to: CGPoint(x: x, y: 0))
            ctx.addLine(to: CGPoint(x: x, y: rect.height))
        }
        for y in stride(from: CGFloat(0), through: rect.height, by: step) {
            ctx.move(to: CGPoint(x: 0, y: y))
            ctx.addLine(to: CGPoint(x: rect.width, y: y))
        }
        ctx.strokePath()
    }

    private func drawRiderChevron(ctx: CGContext, at point: CGPoint, size: CGFloat) {
        ctx.saveGState()
        ctx.translateBy(x: point.x, y: point.y)
        ctx.setFillColor(UIColor.black.withAlphaComponent(0.55).cgColor)
        ctx.fillEllipse(in: CGRect(x: -size * 0.9, y: -size * 0.9, width: size * 1.8, height: size * 1.8))

        ctx.setFillColor(HimaTheme.uiAmber.cgColor)
        ctx.move(to: CGPoint(x: 0, y: -size * 0.95))
        ctx.addLine(to: CGPoint(x: size * 0.72, y: size * 0.75))
        ctx.addLine(to: CGPoint(x: 0, y: size * 0.35))
        ctx.addLine(to: CGPoint(x: -size * 0.72, y: size * 0.75))
        ctx.closePath()
        ctx.fillPath()
        ctx.restoreGState()
    }

    private func drawSpeedLimitSign(ctx: CGContext, center: CGPoint, radius: CGFloat, limit: Int) {
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        let ringWidth = max(3.0, radius * 0.18)
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fillEllipse(in: rect)
        ctx.setStrokeColor(HimaTheme.uiAlertRed.cgColor)
        ctx.setLineWidth(ringWidth)
        ctx.strokeEllipse(in: rect.insetBy(dx: ringWidth * 0.5, dy: ringWidth * 0.5))
        let font = UIFont.monospacedDigitSystemFont(ofSize: radius * 0.88, weight: .black)
        let label = "\(limit)" as NSString
        let size = label.size(withAttributes: [.font: font])
        let textRect = CGRect(
            x: center.x - size.width * 0.5,
            y: center.y - size.height * 0.5,
            width: size.width,
            height: size.height
        )
        label.draw(in: textRect, withAttributes: [.font: font, .foregroundColor: UIColor.black])
    }

    private func drawRoundedPanel(ctx: CGContext, rect: CGRect, fill: UIColor, stroke: UIColor, radius: CGFloat) {
        let path = UIBezierPath(roundedRect: rect, cornerRadius: radius)
        ctx.setFillColor(fill.cgColor)
        ctx.addPath(path.cgPath)
        ctx.fillPath()
        ctx.setStrokeColor(stroke.cgColor)
        ctx.setLineWidth(2)
        ctx.addPath(path.cgPath)
        ctx.strokePath()
    }

    private func drawText(_ text: String, in rect: CGRect, font: UIFont, color: UIColor, align: NSTextAlignment) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = align
        paragraph.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ]
        (text as NSString).draw(in: rect, withAttributes: attrs)
    }

    private func ensurePool(width: Int, height: Int) -> CVPixelBufferPool? {
        if let existing = pool, poolWidth == width, poolHeight == height {
            return existing
        }
        let poolAttrs: [String: Any] = [
            kCVPixelBufferPoolMinimumBufferCountKey as String: 3
        ]
        let bufferAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
        ]
        var created: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary, bufferAttrs as CFDictionary, &created)
        guard status == kCVReturnSuccess, let created else { return nil }
        pool = created
        poolWidth = width
        poolHeight = height
        return created
    }

    private func makePixelBuffer(from image: UIImage, width: Int, height: Int) -> CVPixelBuffer? {
        guard let cgImage = image.cgImage else { return nil }
        var buffer: CVPixelBuffer?
        if let activePool = ensurePool(width: width, height: height) {
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, activePool, &buffer)
        }
        if buffer == nil {
            let attrs: [String: Any] = [
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
            ]
            CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &buffer)
        }
        guard let pixelBuffer = buffer else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixelBuffer
    }
}
