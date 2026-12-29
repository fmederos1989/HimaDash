import SwiftUI

struct TripperDashView: View {
    @EnvironmentObject private var appState: AppState
    @State private var showProtocolSettings = false

    private var mgr: TripperDashManager { appState.tripperManager }

    var body: some View {
        NavigationStack {
            ZStack {
                HimaTheme.bgPrimary.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 18) {
                        connectionStatusCard

                        // Realistic Himalayan 450 4" Circular TFT Bezel Simulator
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
                                    .frame(width: 310, height: 310)
                                    .shadow(color: .black.opacity(0.75), radius: 18, y: 10)

                                // Outer speed/accent halo
                                Circle()
                                    .stroke(
                                        mgr.connectionState.badgeColor.opacity(0.55),
                                        lineWidth: 3
                                    )
                                    .frame(width: 294, height: 294)

                                // Live Rendered TFT Screen
                                if let frame = appState.tripperManager.latestPreviewFrame {
                                    Image(uiImage: frame)
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                        .frame(width: 280, height: 280)
                                        .clipShape(Circle())
                                } else {
                                    VStack(spacing: 8) {
                                        ProgressView().tint(HimaTheme.amber)
                                        Text("Inicializando TFT…")
                                            .font(.caption)
                                            .foregroundStyle(HimaTheme.textSecondary)
                                    }
                                    .frame(width: 280, height: 280)
                                    .background(Color.black)
                                    .clipShape(Circle())
                                }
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
                                joystickButton(icon: "chevron.up", label: "Zoom +", event: .up)
                                HStack(spacing: 14) {
                                    joystickButton(icon: "chevron.left", label: "Modo", event: .left)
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
                                    joystickButton(icon: "chevron.right", label: "Modo", event: .right)
                                }
                                joystickButton(icon: "chevron.down", label: "Zoom −", event: .down)
                            }
                        }
                        .padding(14)
                        .himaCard(cornerRadius: 20)

                        // Live Protocol Telemetry Metrics
                        HStack(spacing: 10) {
                            metricBox(title: "FPS", value: String(format: "%.1f", appState.tripperManager.actualFPS), color: HimaTheme.routeCyan)
                            metricBox(title: "KB/S", value: "\(appState.tripperManager.bytesPerSecond / 1024)", color: HimaTheme.amber)
                            metricBox(title: "RTP PKTS", value: "\(appState.tripperManager.packetsSent)", color: HimaTheme.safeGreen)
                        }

                        // Primary Connect / Project Button
                        Button {
                            if appState.tripperManager.connectionState.isActive {
                                appState.tripperManager.disconnect()
                            } else {
                                appState.tripperManager.connectAndProject()
                            }
                        } label: {
                            Label(
                                appState.tripperManager.connectionState.isActive ? "DETENER PROYECCIÓN TFT" : "CONECTAR Y PROYECTAR",
                                systemImage: appState.tripperManager.connectionState.isActive ? "stop.circle.fill" : "antenna.radiowaves.left.and.right"
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(
                            GloveButtonStyle(
                                background: appState.tripperManager.connectionState.isActive ? HimaTheme.alertRed : HimaTheme.amber,
                                foreground: appState.tripperManager.connectionState.isActive ? .white : .black
                            )
                        )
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
        }
    }

    private var connectionStatusCard: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(appState.tripperManager.connectionState.badgeColor)
                .frame(width: 12, height: 12)
            VStack(alignment: .leading, spacing: 2) {
                Text(appState.tripperManager.connectionState.displayText)
                    .font(.subheadline.bold())
                    .foregroundStyle(HimaTheme.textPrimary)
                Text("IP \(appState.tripperManager.config.dashIP) • UDP \(appState.tripperManager.config.controlPort)/\(appState.tripperManager.config.videoPort) • Wi-Fi \(appState.tripperManager.isWiFiAvailable ? "OK" : "Off")")
                    .font(.caption)
                    .foregroundStyle(HimaTheme.textSecondary)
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
                .font(.system(size: 20, weight: .black, design: .monospaced))
                .foregroundStyle(color)
            Text(title)
                .font(.caption2.bold())
                .foregroundStyle(HimaTheme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .himaCard(cornerRadius: 14)
    }
}
