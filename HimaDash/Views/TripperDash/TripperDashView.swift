import SwiftUI

struct TripperDashView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        TripperDashContentView(mgr: appState.tripperManager)
    }
}

private struct TripperDashContentView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var mgr: TripperDashManager
    @State private var showProtocolSettings = false
    @State private var ssidDraft = ""
    @State private var isDetectingSSID = false

    var body: some View {
        NavigationStack {
            ZStack {
                HimaTheme.bgPrimary.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 18) {
                        connectionStatusCard

                        if mgr.isDashInAnalogMode {
                            analogModeBanner
                        }

                        if mgr.config.dashSSID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || mgr.needsSSIDPrompt {
                            ssidQuickSetupCard
                        }

                        // Realistic Himalayan 450 4" Split-Screen Circular TFT Simulator
                        VStack(spacing: 12) {
                            ZStack {
                                // Outer metallic bezel
                                Circle()
                                    .fill(
                                        RadialGradient(
                                            colors: [Color(hex: "#2C333E"), Color(hex: "#11151B")],
                                            center: .center,
                                            startRadius: 118,
                                            endRadius: 158
                                        )
                                    )
                                    .frame(width: 314, height: 314)
                                    .shadow(color: .black.opacity(0.75), radius: 18, y: 10)

                                // Outer speed/accent halo
                                Circle()
                                    .stroke(
                                        mgr.connectionState.badgeColor.opacity(0.55),
                                        lineWidth: 3
                                    )
                                    .frame(width: 298, height: 298)

                                // Split-Screen TFT Face: Upper Map Viewport (154pt) + Real Native Bike Cluster (130pt)
                                VStack(spacing: 0) {
                                    // Upper ~54%: Projected Navigation Viewport
                                    ZStack {
                                        if let frame = appState.tripperManager.latestPreviewFrame {
                                            Image(uiImage: frame)
                                                .resizable()
                                                .aspectRatio(contentMode: .fill)
                                                .frame(width: 284, height: 154)
                                                .clipped()
                                        } else {
                                            VStack(spacing: 6) {
                                                ProgressView().tint(HimaTheme.amber)
                                                Text("Iniciando proyección 526×300…")
                                                    .font(.caption2)
                                                    .foregroundStyle(HimaTheme.textSecondary)
                                            }
                                            .frame(width: 284, height: 154)
                                            .background(Color.black)
                                        }
                                    }
                                    .frame(width: 284, height: 154)

                                    // Lower ~43%: REAL native Himalayan 450 display (fixed by the Visteon
                                    // firmware — HimaDash cannot draw here, it only feeds the K1G text + km).
                                    bikeNativeCluster
                                        .frame(width: 284, height: 130)
                                        .background(Color.black)
                                }
                                .frame(width: 284, height: 284)
                                .clipShape(Circle())
                            }

                            // Mode Switcher Pills
                            HStack(spacing: 8) {
                                ForEach(DashDisplayMode.allCases) { mode in
                                    let active = appState.tripperManager.displayMode == mode
                                    Button {
                                        appState.tripperManager.displayMode = mode
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: mode.systemImage)
                                            Text(mode.displayName)
                                        }
                                        .font(.caption.bold())
                                        .foregroundStyle(active ? .black : HimaTheme.textPrimary)
                                        .padding(.horizontal, 11)
                                        .frame(height: 34)
                                        .background(active ? HimaTheme.amber : HimaTheme.bgElevated)
                                        .clipShape(Capsule())
                                    }
                                }
                            }

                            // Compact 3D / 2D Map Style Segmented Pills
                            if mgr.displayMode == .map3D {
                                HStack(spacing: 6) {
                                    ForEach(DashMapStyle.allCases) { style in
                                        let active = mgr.config.dashMapStyle == style
                                        Button {
                                            mgr.setDashMapStyle(style)
                                        } label: {
                                            Text(style.shortName)
                                                .font(.caption2.bold())
                                                .foregroundStyle(active ? .black : HimaTheme.textSecondary)
                                                .padding(.horizontal, 12)
                                                .frame(height: 28)
                                                .background(active ? HimaTheme.routeCyan : HimaTheme.bgCard)
                                                .clipShape(Capsule())
                                                .overlay(
                                                    Capsule()
                                                        .stroke(active ? HimaTheme.routeCyan : HimaTheme.borderSubtle, lineWidth: 1)
                                                )
                                        }
                                    }
                                }
                            }
                        }

                        // Virtual Handlebar Joystick Pad
                        VStack(spacing: 10) {
                            HStack {
                                Text("JOYSTICK MANILLAR (HIMALAYAN 450)")
                                    .font(.caption.bold())
                                    .foregroundStyle(HimaTheme.textSecondary)
                                Spacer()
                                Text("Simula el comando izquierdo")
                                    .font(.caption2)
                                    .foregroundStyle(HimaTheme.textSecondary)
                            }

                            VStack(spacing: 8) {
                                joystickButton(icon: "xmark.circle", label: "Cancelar", event: .up)
                                HStack(spacing: 14) {
                                    joystickButton(icon: "minus.magnifyingglass", label: "Zoom −", event: .left)
                                    Button {
                                        appState.tripperManager.handleJoystickEvent(.click)
                                    } label: {
                                        VStack(spacing: 2) {
                                            Image(systemName: "exclamationmark.triangle.fill")
                                                .font(.system(size: 18, weight: .bold))
                                            Text("OK / ALERT")
                                                .font(.system(size: 9, weight: .black))
                                        }
                                        .foregroundStyle(.black)
                                        .frame(width: 82, height: 64)
                                        .background(HimaTheme.amber)
                                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                    }
                                    joystickButton(icon: "plus.magnifyingglass", label: "Zoom +", event: .right)
                                }
                                joystickButton(icon: "square.grid.2x2.fill", label: "Modo", event: .down)
                            }
                        }
                        .padding(14)
                        .himaCard(cornerRadius: 20)

                        // Live Protocol Telemetry Metrics
                        HStack(spacing: 8) {
                            metricBox(title: "FPS", value: String(format: "%.1f", mgr.actualFPS), color: HimaTheme.routeCyan)
                            metricBox(title: "KB/S", value: "\(mgr.bytesPerSecond / 1024)", color: HimaTheme.amber)
                            metricBox(title: "RTP TX", value: "\(mgr.packetsSent)", color: HimaTheme.safeGreen)
                            metricBox(title: "DASH RX", value: "\(mgr.packetsReceived)", color: mgr.packetsReceived > 0 ? HimaTheme.safeGreen : HimaTheme.textSecondary)
                        }

                        // Primary Connect / Project / Cancel Button
                        Button {
                            if mgr.connectionState.isActive {
                                mgr.disconnect()
                            } else {
                                mgr.connectAndProject()
                            }
                        } label: {
                            Label(
                                connectButtonTitle,
                                systemImage: connectButtonIcon
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(
                            GloveButtonStyle(
                                background: mgr.connectionState.isActive ? HimaTheme.alertRed : HimaTheme.amber,
                                foreground: mgr.connectionState.isActive ? .white : .black
                            )
                        )

                        // Compact live protocol log card
                        if !mgr.eventLog.isEmpty {
                            liveLogCard
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle("Tripper Dash")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showProtocolSettings = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .foregroundStyle(HimaTheme.amber)
                    }
                }
            }
            .sheet(isPresented: $showProtocolSettings) {
                TripperProtocolSettingsView()
            }
            .onAppear {
                if ssidDraft.isEmpty {
                    ssidDraft = mgr.config.dashSSID
                }
                mgr.refreshWiFiStatus()
            }
        }
    }

    private var connectButtonTitle: String {
        switch mgr.connectionState {
        case .handshaking: return "CANCELAR CONEXIÓN"
        case .connected, .projecting: return "DETENER PROYECCIÓN TFT"
        default: return "CONECTAR Y PROYECTAR"
        }
    }

    private var connectButtonIcon: String {
        switch mgr.connectionState {
        case .handshaking: return "xmark.circle.fill"
        case .connected, .projecting: return "stop.circle.fill"
        default: return "antenna.radiowaves.left.and.right"
        }
    }

    private var analogModeBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.black)
            Text("El tablero está en modo Analógico (sin video). Mantené ARRIBA en el joystick del manillar para cambiar a modo Digital.")
                .font(.caption.bold())
                .foregroundStyle(.black)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(HimaTheme.amber)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var ssidQuickSetupCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "wifi.exclamationmark")
                    .foregroundStyle(HimaTheme.amber)
                Text("Nombre Wi-Fi de la moto (RE_xxxx)")
                    .font(.subheadline.bold())
                    .foregroundStyle(HimaTheme.textPrimary)
            }
            Text("El handshake RSA-1024 oficial de Royal Enfield requiere el nombre exacto de la red Wi-Fi de tu moto (ej. RE_731W_240923). Guardalo una sola vez.")
                .font(.caption2)
                .foregroundStyle(HimaTheme.textSecondary)

            HStack(spacing: 8) {
                TextField("RE_xxxx_xxxxxx", text: $ssidDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(.subheadline, design: .monospaced))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(HimaTheme.bgElevated)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .foregroundStyle(HimaTheme.textPrimary)

                Button {
                    isDetectingSSID = true
                    Task {
                        if let detected = await mgr.detectCurrentWiFiSSID() {
                            ssidDraft = detected
                        }
                        isDetectingSSID = false
                    }
                } label: {
                    if isDetectingSSID {
                        ProgressView().tint(HimaTheme.amber).frame(width: 58, height: 34)
                    } else {
                        Text("Detectar")
                            .font(.caption.bold())
                            .foregroundStyle(HimaTheme.amber)
                            .frame(height: 34)
                            .padding(.horizontal, 10)
                            .background(HimaTheme.bgElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
                .disabled(isDetectingSSID)

                Button("Guardar") {
                    let cleaned = ssidDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    var cfg = mgr.config
                    cfg.dashSSID = cleaned
                    mgr.config = cfg
                    if !cleaned.isEmpty {
                        mgr.needsSSIDPrompt = false
                        mgr.appendLog("WIFI", "SSID guardado: \(cleaned)")
                    }
                }
                .font(.caption.bold())
                .foregroundStyle(.black)
                .frame(height: 34)
                .padding(.horizontal, 12)
                .background(HimaTheme.amber)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(14)
        .himaCard(cornerRadius: 16)
    }

    private var liveLogCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("PROTOCOLO EN VIVO")
                    .font(.caption2.bold())
                    .foregroundStyle(HimaTheme.textSecondary)
                Spacer()
                Button("Ver todo") { showProtocolSettings = true }
                    .font(.caption2.bold())
                    .foregroundStyle(HimaTheme.amber)
            }
            ForEach(mgr.eventLog.prefix(4)) { entry in
                HStack(alignment: .top, spacing: 6) {
                    Text(entry.tag)
                        .font(.system(size: 10, weight: .black, design: .monospaced))
                        .foregroundStyle(entry.isError ? HimaTheme.alertRed : HimaTheme.amber)
                        .frame(width: 40, alignment: .leading)
                    Text(entry.message)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(entry.isError ? HimaTheme.alertRed : HimaTheme.textPrimary)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(12)
        .himaCard(cornerRadius: 14)
    }

    private var simulatedGear: String {
        let s = appState.locationEngine.speedKmh
        if s < 2 { return "N" }
        if s < 24 { return "1" }
        if s < 44 { return "2" }
        if s < 65 { return "3" }
        if s < 88 { return "4" }
        if s < 112 { return "5" }
        return "6"
    }

    /// Mirrors the REAL lower half of the Himalayan 450 TFT. This area is drawn by the bike
    /// firmware itself; HimaDash only supplies the guidance text and the remaining distance
    /// via K1G, so the simulator shows exactly what the rider will see — nothing invented.
    private var bikeNativeCluster: some View {
        let nav = appState.navigationEngine
        let speed = appState.locationEngine.speedKmh
        let gear = simulatedGear
        let showGuidance = nav.isNavigating && !appState.tripperManager.config.hideNativeManeuverBubble
        let remainingKm = max(0, nav.remainingDistanceMeters) / 1000.0
        let fuelBars = max(1, min(5, 5 - Int(appState.recorder.distanceMeters / 1000.0 / 75.0)))
        let gold = Color(hex: "#C9A13B")

        return VStack(spacing: 4) {
            // Gold band: native guidance text + checkered flag with remaining km
            HStack(spacing: 6) {
                Text(showGuidance ? (nav.currentInstruction.isEmpty ? "Seguí la ruta" : nav.currentInstruction) : " ")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(gold)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if showGuidance {
                    Image(systemName: "flag.checkered")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                    Text(remainingKm < 10 ? String(format: "%.1f km", remainingKm) : "\(Int(remainingKm.rounded())) km")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                }
            }
            .padding(.horizontal, 34)
            .frame(height: 16)
            .overlay(Rectangle().fill(gold).frame(height: 1), alignment: .top)

            // Native zoom row (joystick ←/→ on the bike)
            HStack(spacing: 10) {
                Text("−").font(.system(size: 9, weight: .black))
                Text("ZOOM").font(.system(size: 6.5, weight: .bold))
                Text("+").font(.system(size: 9, weight: .black))
            }
            .foregroundStyle(.white.opacity(0.75))

            // Gold-bordered capsule: gear | speed km/h
            HStack(spacing: 10) {
                VStack(spacing: 0) {
                    if gear == "N" && speed < 3 {
                        Text("Side").font(.system(size: 6.5, weight: .bold)).foregroundStyle(HimaTheme.amber)
                        Text("Stand").font(.system(size: 6.5, weight: .bold)).foregroundStyle(HimaTheme.amber)
                    } else {
                        Text(gear)
                            .font(.system(size: 18, weight: .black, design: .rounded))
                            .foregroundStyle(gear == "N" ? HimaTheme.safeGreen : .white)
                    }
                }
                .frame(width: 30)
                Rectangle().fill(gold.opacity(0.6)).frame(width: 1, height: 24)
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text("\(Int(speed.rounded()))")
                        .font(.system(size: 26, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text("km/h")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(.white.opacity(0.8))
                }
                .frame(width: 70)
            }
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background(Capsule().fill(Color.black))
            .overlay(Capsule().stroke(gold, lineWidth: 1.5))

            // Row A: Odometer + telltales
            HStack(spacing: 8) {
                Text("Odóm \(Int(appState.motorcycleOdometerKm.rounded()))")
                    .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.85))
                Image(systemName: "engine.combustion")
                    .font(.system(size: 7))
                    .foregroundStyle(HimaTheme.amber.opacity(0.35))
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 7))
                    .foregroundStyle(HimaTheme.amber.opacity(0.35))
                Text("ABS")
                    .font(.system(size: 6.5, weight: .black))
                    .foregroundStyle(HimaTheme.amber.opacity(0.35))
            }

            // Row B: Centered 5-segment white fuel bar with E / F labels
            HStack(spacing: 3) {
                Text("E")
                    .font(.system(size: 6.5, weight: .black))
                    .foregroundStyle(.white.opacity(0.55))
                HStack(spacing: 2) {
                    ForEach(0..<5, id: \.self) { idx in
                        Rectangle()
                            .fill(idx < fuelBars ? Color.white : Color.white.opacity(0.16))
                            .frame(width: 9, height: 5)
                    }
                }
                Text("F")
                    .font(.system(size: 6.5, weight: .black))
                    .foregroundStyle(.white.opacity(0.55))
            }
            .padding(.bottom, 8)
        }
        .padding(.top, 2)
    }

    private var connectionStatusCard: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(mgr.connectionState.badgeColor)
                .frame(width: 12, height: 12)
            VStack(alignment: .leading, spacing: 2) {
                Text(mgr.connectionState.displayText)
                    .font(.subheadline.bold())
                    .foregroundStyle(HimaTheme.textPrimary)
                    .lineLimit(2)
                Text("TX :\(mgr.config.controlTxPort) • RX :\(mgr.config.controlRxPort) • RTP :\(mgr.config.videoPort) • Wi-Fi \(wifiStatusText)")
                    .font(.caption2)
                    .foregroundStyle(HimaTheme.textSecondary)
                Text("Auth: \(mgr.lastHandshakeStatus)\(mgr.config.dashSSID.isEmpty ? "" : " • \(mgr.config.dashSSID)")")
                    .font(.caption2)
                    .foregroundStyle(HimaTheme.textSecondary)
                if mgr.config.keepAliveWhenLocked {
                    Text("🔒 Proyección continua con pantalla bloqueada activa")
                        .font(.caption2.bold())
                        .foregroundStyle(HimaTheme.safeGreen)
                }
            }
            Spacer()
            Button("Config") {
                showProtocolSettings = true
            }
            .font(.caption.bold())
            .foregroundStyle(HimaTheme.amber)
        }
        .padding(14)
        .himaCard(cornerRadius: 16)
    }

    private var wifiStatusText: String {
        guard mgr.isWiFiAvailable else { return "Off" }
        if let ip = mgr.wifiLocalIP { return ip }
        return "OK"
    }

    private func joystickButton(icon: String, label: String, event: DashJoystickEvent) -> some View {
        Button {
            appState.tripperManager.handleJoystickEvent(event)
        } label: {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .bold))
                Text(label)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(HimaTheme.textSecondary)
            }
            .foregroundStyle(HimaTheme.textPrimary)
            .frame(width: 82, height: 50)
            .background(HimaTheme.bgElevated)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func metricBox(title: String, value: String, color: Color) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.system(size: 18, weight: .black, design: .monospaced))
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(title)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(HimaTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .himaCard(cornerRadius: 14)
    }
}
