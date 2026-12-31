import SwiftUI
import SwiftData

struct MainTabView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var topOverlayPadding: CGFloat {
        verticalSizeClass == .compact ? 8 : 54
    }

    var body: some View {
        ZStack(alignment: .top) {
            TabView(selection: $appState.selectedTab) {
                NavigationTabView()
                    .tabItem {
                        Label("Navegar", systemImage: "location.north.fill")
                    }
                    .tag(0)

                TripperDashView()
                    .tabItem {
                        Label("Tablero", systemImage: "circle.circle.fill")
                    }
                    .tag(1)

                RoutesHistoryView()
                    .tabItem {
                        Label("Mis Rutas", systemImage: "map.fill")
                    }
                    .tag(2)

                RadarsHubView()
                    .tabItem {
                        Label("Radares", systemImage: "camera.metering.spot")
                    }
                    .tag(3)

                GarageView()
                    .tabItem {
                        Label("Mi Hima", systemImage: "wrench.and.screwdriver.fill")
                    }
                    .tag(4)
            }
            .tint(HimaTheme.amber)

            if let toast = appState.toastMessage {
                Text(toast)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(HimaTheme.amber)
                    .clipShape(Capsule())
                    .shadow(color: .black.opacity(0.45), radius: 8, y: 4)
                    .padding(.top, topOverlayPadding)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(99)
            }

            if appState.updateService.shouldShowBanner,
               !appState.navigationEngine.isNavigating,
               appState.tripperManager.connectionState != .projecting,
               !appState.isPocketModeActive,
               !appState.safetyService.isCrashCountdownActive,
               appState.toastMessage == nil,
               let update = appState.updateService.availableUpdate {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(HimaTheme.amber)
                    Text("HimaDash v\(update.version) disponible")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("Actualizar") {
                        appState.showToast(appState.updateService.openUpdateInstaller())
                    }
                    .font(.caption.bold())
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(HimaTheme.amber)
                    .clipShape(Capsule())
                    Button {
                        appState.updateService.dismissBanner()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(HimaTheme.textSecondary)
                            .frame(width: 24, height: 24)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(HimaTheme.bgElevated.opacity(0.96))
                .overlay(
                    Capsule()
                        .stroke(HimaTheme.amber.opacity(0.55), lineWidth: 1)
                )
                .clipShape(Capsule())
                .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
                .padding(.horizontal, 14)
                .padding(.top, topOverlayPadding)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(95)
            }

            // Full-screen OLED Pocket Mode (keeps GPS + Tripper Dash streaming at minimum battery!)
            if appState.isPocketModeActive {
                ZStack {
                    Color.black.ignoresSafeArea()
                    VStack(spacing: 18) {
                        Image(systemName: "moon.stars.fill")
                            .font(.system(size: 40))
                            .foregroundStyle(HimaTheme.amber.opacity(0.65))
                        Text("MODO BOLSILLO OLED")
                            .font(.headline.bold())
                            .foregroundStyle(.white.opacity(0.75))
                        Text("Tripper Dash y GPS siguen activos.\nTambién podés bloquear el iPhone.")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.5))
                            .multilineTextAlignment(.center)
                        Button("Despertar pantalla") {
                            appState.isPocketModeActive = false
                        }
                        .font(.subheadline.bold())
                        .foregroundStyle(.black)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 12)
                        .background(HimaTheme.amber)
                        .clipShape(Capsule())
                    }
                }
                .zIndex(150)
            }

            // SOS Crash Detection 30-second countdown overlay
            if appState.safetyService.isCrashCountdownActive {
                ZStack {
                    HimaTheme.alertRed.opacity(0.95).ignoresSafeArea()
                    VStack(spacing: 20) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 64))
                            .foregroundStyle(.white)
                        Text("POSIBLE CAÍDA DETECTADA")
                            .font(.title2.bold())
                            .foregroundStyle(.white)
                        Text("\(appState.safetyService.countdownSecondsRemaining)")
                            .font(.system(size: 72, weight: .black, design: .rounded))
                            .foregroundStyle(.white)
                        Text("Enviando aviso SOS por WhatsApp al contacto de emergencia…")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.9))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                        Button("ESTOY BIEN — CANCELAR") {
                            appState.safetyService.cancelCrashAlert()
                        }
                        .buttonStyle(GloveButtonStyle(background: .white, foreground: .black))
                    }
                }
                .zIndex(200)
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: appState.toastMessage)
        .onAppear {
            appState.configure(modelContext: modelContext)
            appState.syncIdleTimer(isActive: scenePhase == .active)
        }
        .onChange(of: scenePhase) { _, newPhase in
            appState.syncIdleTimer(isActive: newPhase == .active)
        }
        .sheet(isPresented: $appState.showQuickReportSheet, onDismiss: {
            appState.quickReportOverrideCoordinate = nil
        }) {
            QuickReportSheet(overrideCoordinate: appState.quickReportOverrideCoordinate)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .alert(
            "Grabación interrumpida",
            isPresented: Binding(
                get: { appState.recorder.pendingRecoveredCheckpoint != nil },
                set: { _ in }
            )
        ) {
            Button("Guardar viaje") {
                if let saved = appState.recorder.saveRecoveredCheckpoint() {
                    appState.showToast("Viaje recuperado: \(saved.name)")
                }
            }
            Button("Continuar grabando") {
                appState.recorder.resumeRecoveredCheckpoint()
                appState.locationEngine.setBackgroundTrackingEnabled(true)
                appState.showToast("Retomando grabación GPS")
            }
            Button("Descartar", role: .destructive) {
                appState.recorder.discardRecoveredCheckpoint()
            }
        } message: {
            if let cp = appState.recorder.pendingRecoveredCheckpoint {
                Text("Se encontró una rodada sin cerrar (\(GeoMath.formatDistance(cp.distanceMeters)), \(cp.points.count) puntos). ¿Qué querés hacer?")
            } else {
                Text("Se encontró una rodada sin cerrar.")
            }
        }
        .confirmationDialog(
            appState.pendingIncomingFile.map { "Abrir \($0.filename)" } ?? "Abrir archivo",
            isPresented: Binding(
                get: {
                    if case .gpx = appState.pendingIncomingFile?.kind { return true }
                    if case .csv = appState.pendingIncomingFile?.kind { return true }
                    return false
                },
                set: { if !$0 { appState.pendingIncomingFile = nil } }
            ),
            titleVisibility: .visible
        ) {
            if case .gpx(let track, let cams) = appState.pendingIncomingFile?.kind {
                if track != nil {
                    Button("Seguir ruta GPX") {
                        appState.applyIncomingFileChoice(followTrack: true, importCamerasFlag: false)
                    }
                }
                if !cams.isEmpty {
                    Button("Importar \(cams.count) radares") {
                        appState.applyIncomingFileChoice(followTrack: false, importCamerasFlag: true)
                    }
                }
                if track != nil && !cams.isEmpty {
                    Button("Ambos (ruta + radares)") {
                        appState.applyIncomingFileChoice(followTrack: true, importCamerasFlag: true)
                    }
                }
            }
            Button("Cancelar", role: .cancel) {
                appState.pendingIncomingFile = nil
            }
        }
        .alert(
            "Restaurar backup de HimaDash",
            isPresented: Binding(
                get: {
                    if case .backup = appState.pendingIncomingFile?.kind { return true }
                    return false
                },
                set: { if !$0 { appState.pendingIncomingFile = nil } }
            )
        ) {
            Button("Restaurar y combinar") {
                appState.confirmIncomingBackupRestore()
            }
            Button("Cancelar", role: .cancel) {
                appState.pendingIncomingFile = nil
            }
        } message: {
            if case .backup(let b) = appState.pendingIncomingFile?.kind {
                Text("Archivo con \(b.routes.count) rutas, \(b.cameras.count) radares, \(b.fuelLogs.count) cargas y \(b.maintenanceRecords.count) registros de mantenimiento. Se combina sin borrar lo actual.")
            } else {
                Text("Se combinarán los datos del respaldo sin borrar los actuales.")
            }
        }
    }
}
