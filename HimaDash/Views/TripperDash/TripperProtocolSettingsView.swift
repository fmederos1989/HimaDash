import SwiftUI

struct TripperProtocolSettingsView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        TripperProtocolSettingsContentView(mgr: appState.tripperManager)
    }
}

private struct TripperProtocolSettingsContentView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var mgr: TripperDashManager
    @Environment(\.dismiss) private var dismiss

    @State private var dashSSIDText = ""
    @State private var deviceHostnameText = ""
    @State private var ipText = ""
    @State private var broadcastIPText = ""
    @State private var controlTxPortText = ""
    @State private var controlRxPortText = ""
    @State private var videoPortText = ""
    @State private var transportMode: DashControlTransportMode = .auto
    @State private var targetFPS: Double = 4
    @State private var bitrateKbps: Double = 250
    @State private var resolutionPreset: DashResolutionPreset = .k1g526x300
    @State private var dashMapStyle: DashMapStyle = .waze3D
    @State private var skipRSA = false
    @State private var autoConnect = false
    @State private var autoSaveParking = true
    @State private var keepAwake = true
    @State private var keepAliveWhenLocked = true
    @State private var hideNativeBubble = false
    @State private var isDetectingSSID = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Identidad y Autenticación RSA-1024") {
                    HStack(spacing: 8) {
                        TextField("SSID de la moto (ej. RE_731W_240923)", text: $dashSSIDText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(.body, design: .monospaced))
                        Button {
                            isDetectingSSID = true
                            Task {
                                if let detected = await appState.tripperManager.detectCurrentWiFiSSID() {
                                    dashSSIDText = detected
                                }
                                isDetectingSSID = false
                            }
                        } label: {
                            if isDetectingSSID {
                                ProgressView().tint(HimaTheme.amber)
                            } else {
                                Text("Detectar")
                                    .font(.caption.bold())
                                    .foregroundStyle(HimaTheme.amber)
                            }
                        }
                        .disabled(isDetectingSSID)
                    }
                    HStack {
                        Text("Nombre en tablero")
                        Spacer()
                        TextField("HimaDash", text: $deviceHostnameText)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 140)
                    }
                    Toggle("Omitir handshake RSA (solo pruebas)", isOn: $skipRSA)
                    Text("El Tripper Dash envía dinámicamente su clave pública RSA-1024 por UDP :2002. HimaDash cifra automáticamente `SSID + clave AES-256` y la devuelve; no necesitás pegar claves PEM.")
                        .font(.caption2)
                        .foregroundStyle(HimaTheme.textSecondary)
                    Text("Estado: \(appState.tripperManager.lastHandshakeStatus) • RX: \(appState.tripperManager.packetsReceived) pkts")
                        .font(.caption)
                        .foregroundStyle(HimaTheme.textSecondary)
                }

                Section("Red Wi-Fi del Tablero (K1G Real)") {
                    HStack {
                        Text("IP del tablero")
                        Spacer()
                        TextField("192.168.1.1", text: $ipText)
                            .keyboardType(.numbersAndPunctuation)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 130)
                    }
                    HStack {
                        Text("IP Broadcast")
                        Spacer()
                        TextField("192.168.1.255", text: $broadcastIPText)
                            .keyboardType(.numbersAndPunctuation)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 130)
                    }
                    Picker("Transporte control", selection: $transportMode) {
                        ForEach(DashControlTransportMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    HStack {
                        Text("Puerto TX Control (App → Moto)")
                        Spacer()
                        TextField("2000", text: $controlTxPortText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 80)
                    }
                    HStack {
                        Text("Puerto RX Control (Moto → App)")
                        Spacer()
                        TextField("2002", text: $controlRxPortText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 80)
                    }
                    HStack {
                        Text("Puerto Video (RTP H.264)")
                        Spacer()
                        TextField("5000", text: $videoPortText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 80)
                    }
                    Toggle("Auto-conectar al detectar Wi-Fi de la moto", isOn: $autoConnect)
                    Text("Verifica el SSID RE_* o la subred 192.168.1.x para no intentar conectarse al Wi-Fi de tu casa.")
                        .font(.caption2)
                        .foregroundStyle(HimaTheme.textSecondary)
                    Toggle("Guardar dónde estacioné al desconectar", isOn: $autoSaveParking)
                        .tint(HimaTheme.safeGreen)
                    Toggle("Mantener vivo con pantalla bloqueada 🔒", isOn: $keepAliveWhenLocked)
                        .tint(HimaTheme.safeGreen)
                    Toggle("Mantener pantalla encendida (tipo Waze)", isOn: $keepAwake)
                        .tint(HimaTheme.amber)
                    Text("Evita que el iPhone se apague solo mientras usás HimaDash. Siempre podés bloquearlo manualmente con el botón lateral.")
                        .font(.caption2)
                        .foregroundStyle(HimaTheme.textSecondary)
                    Toggle("Ocultar burbuja nativa (desactiva joystick)", isOn: $hideNativeBubble)
                        .tint(HimaTheme.amber)
                    Text("Desactivado (recomendado): habilita el joystick del manillar (izq/der zoom, abajo cambiar modo, arriba cancelar ruta) sin la rotonda fantasma. Activarlo oculta la burbuja blanca pero el tablero deja de enviar botones.")
                        .font(.caption2)
                        .foregroundStyle(HimaTheme.textSecondary)
                    Text("En iOS sideloaded sin entitlement de multicast, el modo Automático prueba Broadcast (192.168.1.255:2000) y cambia solo a Unicast (192.168.1.1:2000) si iOS lo bloquea.")
                        .font(.caption2)
                        .foregroundStyle(HimaTheme.textSecondary)
                }

                Section("Codificador H.264 (Baseline 4.1)") {
                    Picker("Resolución TFT", selection: $resolutionPreset) {
                        ForEach(DashResolutionPreset.allCases) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }
                    Picker("Estilo de mapa TFT", selection: $dashMapStyle) {
                        ForEach(DashMapStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }

                    HStack(spacing: 8) {
                        presetChip(title: "RE 4 FPS", fps: 4, bitrate: 250)
                        presetChip(title: "Fluido 6", fps: 6, bitrate: 350)
                        presetChip(title: "Alto 8", fps: 8, bitrate: 420)
                    }

                    VStack(alignment: .leading) {
                        Text("Cuadros por segundo: \(Int(targetFPS)) FPS")
                        Slider(value: $targetFPS, in: 2...12, step: 1)
                            .tint(HimaTheme.amber)
                    }
                    VStack(alignment: .leading) {
                        Text("Bitrate: \(Int(bitrateKbps)) kbps")
                        Slider(value: $bitrateKbps, in: 180...1000, step: 20)
                            .tint(HimaTheme.routeCyan)
                    }
                    Text("El decodificador H.264 por software del Tripper Dash (Visteon K1G) exige Baseline 4.1, IDR con SPS+PPS empaquetados y rinde mejor entre 4 FPS (250 kbps) y 6 FPS (350 kbps). Subir de 8 FPS puede congelar la pantalla o bloquear el joystick.")
                        .font(.caption2)
                        .foregroundStyle(HimaTheme.textSecondary)
                }

                Section("Cómo vincular con tu Himalayan 450") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. Encendé el contacto y verificá que el tablero esté en modo Digital (ARRIBA en el joystick si está en Analógico).")
                        Text("2. Cerrá por completo la app oficial de Royal Enfield para que libere los puertos UDP 2000/2002.")
                        Text("3. Activá el Wi-Fi del tablero (joystick a la DERECHA 3 s) y unite a RE_xxxx en Ajustes → Wi-Fi (clave habitual: 12345678).")
                        Text("4. Escribí el nombre exacto de tu red RE_xxxx arriba (ej. RE_731W_240923).")
                        Text("5. Volvé a HimaDash, tocá 'CONECTAR Y PROYECTAR' y aceptá el permiso de Red Local si iOS lo pide.")
                    }
                    .font(.caption)
                    .foregroundStyle(HimaTheme.textSecondary)
                }

                Section {
                    if appState.tripperManager.eventLog.isEmpty {
                        Text("Sin eventos aún.")
                            .font(.caption)
                            .foregroundStyle(HimaTheme.textSecondary)
                    } else {
                        ForEach(appState.tripperManager.eventLog) { entry in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(entry.tag)
                                        .font(.caption2.bold())
                                        .foregroundStyle(entry.isError ? HimaTheme.alertRed : HimaTheme.amber)
                                    Spacer()
                                    Text(entry.timestamp, style: .time)
                                        .font(.caption2)
                                        .foregroundStyle(HimaTheme.textSecondary)
                                }
                                Text(entry.message)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(HimaTheme.textPrimary)
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("Log de Protocolo")
                        Spacer()
                        Button("Limpiar") { appState.tripperManager.clearLog() }
                            .font(.caption2)
                            .foregroundStyle(HimaTheme.amber)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(HimaTheme.bgPrimary)
            .navigationTitle("Ajustes Tripper Dash")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                        .foregroundStyle(HimaTheme.textSecondary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        var cfg = appState.tripperManager.config
                        cfg.dashSSID = dashSSIDText.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleanHost = deviceHostnameText.trimmingCharacters(in: .whitespacesAndNewlines)
                        cfg.deviceHostname = cleanHost.isEmpty ? "HimaDash" : cleanHost
                        let cleanIP = ipText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !cleanIP.isEmpty { cfg.dashIP = cleanIP }
                        let cleanBroadcast = broadcastIPText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !cleanBroadcast.isEmpty { cfg.broadcastIP = cleanBroadcast }
                        if let txp = UInt16(controlTxPortText.trimmingCharacters(in: .whitespacesAndNewlines)), txp > 0 { cfg.controlTxPort = txp }
                        if let rxp = UInt16(controlRxPortText.trimmingCharacters(in: .whitespacesAndNewlines)), rxp > 0 { cfg.controlRxPort = rxp }
                        if let vp = UInt16(videoPortText.trimmingCharacters(in: .whitespacesAndNewlines)), vp > 0 { cfg.videoPort = vp }
                        cfg.transportMode = transportMode
                        cfg.targetFPS = Int(targetFPS)
                        cfg.bitrateKbps = Int(bitrateKbps)
                        cfg.resolutionPreset = resolutionPreset
                        cfg.dashMapStyle = dashMapStyle
                        cfg.skipRSAHandshake = skipRSA
                        cfg.autoConnect = autoConnect
                        cfg.autoSaveParkingOnDisconnect = autoSaveParking
                        cfg.keepScreenAwake = keepAwake
                        cfg.keepAliveWhenLocked = keepAliveWhenLocked
                        cfg.hideNativeManeuverBubble = hideNativeBubble
                        appState.tripperManager.config = cfg
                        appState.tripperManager.applyUpdatedConfig()
                        dismiss()
                    }
                    .fontWeight(.bold)
                    .foregroundStyle(HimaTheme.amber)
                }
            }
            .onAppear {
                let cfg = appState.tripperManager.config
                dashSSIDText = cfg.dashSSID
                deviceHostnameText = cfg.deviceHostname
                ipText = cfg.dashIP
                broadcastIPText = cfg.broadcastIP
                controlTxPortText = String(cfg.controlTxPort)
                controlRxPortText = String(cfg.controlRxPort)
                videoPortText = String(cfg.videoPort)
                transportMode = cfg.transportMode
                targetFPS = Double(cfg.targetFPS)
                bitrateKbps = Double(cfg.bitrateKbps)
                resolutionPreset = cfg.resolutionPreset
                dashMapStyle = cfg.dashMapStyle
                skipRSA = cfg.skipRSAHandshake
                autoConnect = cfg.autoConnect
                autoSaveParking = cfg.autoSaveParkingOnDisconnect
                keepAwake = cfg.keepScreenAwake
                keepAliveWhenLocked = cfg.keepAliveWhenLocked
                hideNativeBubble = cfg.hideNativeManeuverBubble
            }
        }
    }

    private func presetChip(title: String, fps: Int, bitrate: Int) -> some View {
        let active = Int(targetFPS) == fps && Int(bitrateKbps) == bitrate
        return Button {
            targetFPS = Double(fps)
            bitrateKbps = Double(bitrate)
        } label: {
            Text(title)
                .font(.caption.bold())
                .foregroundStyle(active ? .black : HimaTheme.textPrimary)
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(active ? HimaTheme.amber : HimaTheme.bgElevated)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
