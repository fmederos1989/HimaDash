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

                                // Split-Screen TFT Face: Upper Map Viewport (154pt) + Golden Line (18pt) + Native Bike Cluster (112pt)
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

                                        // Upper-semicircle speed rim arc ONLY when a radar alert is nearby
                                        if let alert = appState.radarEngine.activeAlert {
                                            let isOver = alert.isOverspeeding
                                            Circle()
                                                .stroke(
                                                    isOver ? HimaTheme.alertRed : HimaTheme.safeGreen,
                                                    lineWidth: isOver ? 7 : 4.5
                                                )
                                                .frame(width: 280, height: 280)
                                                .shadow(
                                                    color: (isOver ? HimaTheme.alertRed : HimaTheme.safeGreen).opacity(0.8),
                                                    radius: isOver ? 6 : 3
                                                )
                                                .frame(width: 284, height: 154, alignment: .top)
                                                .clipped()
                                                .allowsHitTesting(false)
                                        }
                                    }
                                    .frame(width: 284, height: 154)

                                    // Authentic Himalayan 450 Golden Line Divider (shows real Open-Meteo temp + locked status!)
                                    HStack {
                                        Text(String(format: "TRIP %.1f km", appState.recorder.distanceMeters / 1000.0))
                                        Spacer()
                                        if let wx = appState.weatherService.currentWeather {
                                            Text("\(Int(wx.temperatureC.rounded()))°C")
                                                .foregroundStyle(.white.opacity(0.85))
                                            Spacer()
                                        }
                                        Text(appState.tripperManager.isBackgroundKeepAliveActive ? "BG LOCK OK" : (appState.tripperManager.connectionState == .projecting ? "TFT VIVO" : "K1G SIM"))
                                            .foregroundStyle(HimaTheme.safeGreen)
                                    }
                                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(HimaTheme.amberSoft)
                                    .padding(.horizontal, 26)
                                    .frame(width: 284, height: 18)
                                    .background(Color(hex: "#261B07"))
                                    .overlay(
                                        Rectangle()
                                            .fill(HimaTheme.amber)
                                            .frame(height: 1.5),
                                        alignment: .top
                                    )

                                    // Lower ~40%: Native Himalayan 450 Bike Telemetry (Circular Safe-Zone 4-Row Layout)
                                    bikeNativeCluster
                                        .frame(width: 284, height: 112)
                                        .background(
                                            LinearGradient(
                                                colors: [Color(hex: "#12161D"), Color(hex: "#090C10")],
                                                startPoint: .top,
                                                endPoint: .bottom
                                            )
                                        )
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

    private var simulatedGearAndRPM: (gear: String, rpmFraction: Double) {
        let s = appState.locationEngine.speedKmh
        if s < 2 { return ("N", 0.16) }
        if s < 24 { return ("1", 0.22 + (s / 24.0) * 0.52) }
        if s < 44 { return ("2", 0.30 + ((s - 24.0) / 20.0) * 0.48) }
        if s < 65 { return ("3", 0.34 + ((s - 44.0) / 21.0) * 0.46) }
        if s < 88 { return ("4", 0.38 + ((s - 65.0) / 23.0) * 0.44) }
        if s < 112 { return ("5", 0.42 + ((s - 88.0) / 24.0) * 0.42) }
        return ("6", min(0.96, 0.46 + ((s - 112.0) / 30.0) * 0.45))
    }

    private var bikeNativeCluster: some View {
        let telemetry = simulatedGearAndRPM
        let litBars = Int((telemetry.rpmFraction * 18.0).rounded())
        let fuelPct = max(12, Int((84.0 - (appState.recorder.distanceMeters / 1000.0) * 0.27).rounded()))
        let litFuel = max(1, Int(((Double(fuelPct) / 100.0) * 8.0).rounded()))
        let rangeKm = Int(((Double(fuelPct) / 100.0) * 375.0).rounded())

        return VStack(spacing: 5) {
            // Row 1: RPM tachometer bar
            HStack(spacing: 2) {
                ForEach(0..<18, id: \.self) { idx in
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(idx < litBars ? (idx >= 15 ? HimaTheme.alertRed : (idx >= 11 ? HimaTheme.amber : Color.white)) : Color.white.opacity(0.12))
                        .frame(height: 5.5)
                }
            }
            .padding(.horizontal, 30)

            // Row 2: Clock + PERF/ABS | Speed | Prominent Gear Box
            HStack(alignment: .center, spacing: 6) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(Date(), style: .time)
                        .font(.system(size: 12, weight: .black, design: .monospaced))
                        .foregroundStyle(.white)
                    HStack(spacing: 3) {
                        Text("PERF")
                            .font(.system(size: 6.5, weight: .black))
                            .foregroundStyle(HimaTheme.amber)
                            .padding(.horizontal, 3.5)
                            .padding(.vertical, 1)
                            .overlay(RoundedRectangle(cornerRadius: 3).stroke(HimaTheme.amber.opacity(0.7), lineWidth: 0.8))
                        Text("ABS")
                            .font(.system(size: 6.5, weight: .black))
                            .foregroundStyle(HimaTheme.safeGreen)
                            .padding(.horizontal, 3.5)
                            .padding(.vertical, 1)
                            .overlay(RoundedRectangle(cornerRadius: 3).stroke(HimaTheme.safeGreen.opacity(0.7), lineWidth: 0.8))
                    }
                }
                Spacer()
                VStack(spacing: -1) {
                    Text("\(Int(appState.locationEngine.speedKmh.rounded()))")
                        .font(.system(size: 34, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text("km/h")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(HimaTheme.amberSoft)
                }
                Spacer()
                VStack(spacing: 1) {
                    Text("MARCHA")
                        .font(.system(size: 5.5, weight: .black))
                        .foregroundStyle(HimaTheme.textSecondary)
                    Text(telemetry.gear)
                        .font(.system(size: 17, weight: .black, design: .rounded))
                        .foregroundStyle(telemetry.gear == "N" ? HimaTheme.safeGreen : .white)
                }
                .frame(width: 40, height: 32)
                .background(Color.white.opacity(0.06))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.white.opacity(0.28), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 7))
            }
            .padding(.horizontal, 36)

            // Row 3: Dedicated Centered Fuel Tank Gauge
            HStack(spacing: 4) {
                Image(systemName: "fuelpump.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(fuelPct <= 25 ? HimaTheme.amber : HimaTheme.textSecondary)
                Text("E")
                    .font(.system(size: 7, weight: .black))
                    .foregroundStyle(HimaTheme.textSecondary)
                HStack(spacing: 2) {
                    ForEach(0..<8, id: \.self) { idx in
                        RoundedRectangle(cornerRadius: 1)
                            .fill(idx < litFuel ? (fuelPct <= 25 ? HimaTheme.amber : HimaTheme.safeGreen) : Color.white.opacity(0.14))
                            .frame(width: 6.5, height: 6)
                    }
                }
                Text("F")
                    .font(.system(size: 7, weight: .black))
                    .foregroundStyle(HimaTheme.textSecondary)
                Text("\(fuelPct)% • \(rangeKm)km")
                    .font(.system(size: 7, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(Color.white.opacity(0.05))
            .clipShape(Capsule())

            // Row 4: Odometer
            Text("ODO \(Int(appState.motorcycleOdometerKm.rounded()).formatted()) km")
                .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                .foregroundStyle(HimaTheme.textSecondary)
        }
        .padding(.top, 6)
        .padding(.bottom, 10)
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
