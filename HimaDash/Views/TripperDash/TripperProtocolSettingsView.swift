import SwiftUI

struct TripperProtocolSettingsView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var ipText = ""
    @State private var controlPortText = ""
    @State private var videoPortText = ""
    @State private var targetFPS: Double = 6
    @State private var bitrateKbps: Double = 850
    @State private var resolutionPreset: DashResolutionPreset = .round480x480
    @State private var skipRSA = true
    @State private var rsaPEM = ""
    @State private var autoConnect = false
    @State private var keepAwake = true

    var body: some View {
        NavigationStack {
            Form {
                Section("Red Wi-Fi del Tablero (Himalayan 450)") {
                    TextField("IP del Tripper Dash", text: $ipText)
                        .keyboardType(.decimalPad)
                    HStack {
                        Text("Puerto Control (K1G/UDP)")
                        Spacer()
                        TextField("2002", text: $controlPortText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                    }
                    HStack {
                        Text("Puerto Video (RTP H.264)")
                        Spacer()
                        TextField("5000", text: $videoPortText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                    }
                    Toggle("Auto-conectar al detectar Wi-Fi", isOn: $autoConnect)
                    Toggle("Mantener pantalla encendida al proyectar", isOn: $keepAwake)
                }

                Section("Codificador H.264 (VideoToolbox)") {
                    Picker("Resolución TFT", selection: $resolutionPreset) {
                        ForEach(DashResolutionPreset.allCases) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }
                    VStack(alignment: .leading) {
                        Text("Cuadros por segundo: \(Int(targetFPS)) FPS")
                        Slider(value: $targetFPS, in: 3...15, step: 1)
                            .tint(HimaTheme.amber)
                    }
                    VStack(alignment: .leading) {
                        Text("Bitrate: \(Int(bitrateKbps)) kbps")
                        Slider(value: $bitrateKbps, in: 300...2500, step: 50)
                            .tint(HimaTheme.routeCyan)
                    }
                }

                Section("Handshake K1G / RSA") {
                    Toggle("Omitir cifrado RSA (modo pruebas)", isOn: $skipRSA)
                    if !skipRSA {
                        Text("Clave pública RSA (formato PEM)")
                            .font(.caption)
                            .foregroundStyle(HimaTheme.textSecondary)
                        TextEditor(text: $rsaPEM)
                            .font(.system(.caption, design: .monospaced))
                            .frame(minHeight: 110)
                    }
                    Text("Estado: \(appState.tripperManager.lastHandshakeStatus)")
                        .font(.caption)
                        .foregroundStyle(HimaTheme.textSecondary)
                }

                Section("Cómo vincular con tu Himalayan 450") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("1. Encendé el contacto de la moto.")
                        Text("2. Mantené el joystick izquierdo hacia la DERECHA 3 segundos para activar el Wi-Fi del tablero.")
                        Text("3. En iOS → Ajustes → Wi-Fi, unite a la red RE_xxxx (clave habitual: 12345678).")
                        Text("4. Volvé a HimaDash y tocá 'CONECTAR Y PROYECTAR'.")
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
                        cfg.dashIP = ipText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let cp = UInt16(controlPortText) { cfg.controlPort = cp }
                        if let vp = UInt16(videoPortText) { cfg.videoPort = vp }
                        cfg.targetFPS = Int(targetFPS)
                        cfg.bitrateKbps = Int(bitrateKbps)
                        cfg.resolutionPreset = resolutionPreset
                        cfg.skipRSAHandshake = skipRSA
                        cfg.rsaPublicKeyPEM = rsaPEM
                        cfg.autoConnect = autoConnect
                        cfg.keepScreenAwake = keepAwake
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
                ipText = cfg.dashIP
                controlPortText = String(cfg.controlPort)
                videoPortText = String(cfg.videoPort)
                targetFPS = Double(cfg.targetFPS)
                bitrateKbps = Double(cfg.bitrateKbps)
                resolutionPreset = cfg.resolutionPreset
                skipRSA = cfg.skipRSAHandshake
                rsaPEM = cfg.rsaPublicKeyPEM
                autoConnect = cfg.autoConnect
                keepAwake = cfg.keepScreenAwake
            }
        }
    }
}
