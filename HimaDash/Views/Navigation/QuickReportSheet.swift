import SwiftUI
import CoreLocation

struct QuickReportSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    var overrideCoordinate: CLLocationCoordinate2D? = nil

    @State private var selectedSpeed: Int? = 60
    @State private var customNote: String = ""
    @State private var capturedCoord: CLLocationCoordinate2D?
    @State private var capturedDir: Double?
    @State private var didSubmit = false

    private let reportKinds: [CameraKind] = [
        .fixedRadar, .mobileRadar, .policeControl,
        .redLightCamera, .hazard, .speedBump
    ]

    private let speedPresets: [Int?] = [nil, 45, 60, 75, 90, 110]

    var body: some View {
        NavigationStack {
            ZStack {
                HimaTheme.bgPrimary.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text(overrideCoordinate != nil ? "Se guarda en el punto elegido en el mapa." : "Se guarda al instante en tu posición GPS actual.")
                            .font(.subheadline)
                            .foregroundStyle(HimaTheme.textSecondary)

                        // Speed limit selector (optional)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("VELOCIDAD MÁXIMA (OPCIONAL)")
                                .font(.caption.bold())
                                .foregroundStyle(HimaTheme.textSecondary)

                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(Array(speedPresets.enumerated()), id: \.offset) { _, value in
                                        let isSelected = (selectedSpeed == value)
                                        Button {
                                            selectedSpeed = value
                                        } label: {
                                            Text(value.map { "\($0)" } ?? "N/A")
                                                .font(.system(size: 15, weight: .bold))
                                                .foregroundStyle(isSelected ? .black : HimaTheme.textPrimary)
                                                .frame(minWidth: 50, minHeight: 40)
                                                .background(isSelected ? HimaTheme.amber : HimaTheme.bgElevated)
                                                .clipShape(Capsule())
                                        }
                                    }
                                }
                            }
                        }

                        // Glove-friendly 2x3 report grid
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                            ForEach(reportKinds) { kind in
                                Button {
                                    guard !didSubmit else { return }
                                    didSubmit = true
                                    appState.addUserReport(
                                        kind: kind,
                                        speedLimitKmh: kind.isEnforcedSpeedAlert ? selectedSpeed : nil,
                                        notes: customNote.trimmingCharacters(in: .whitespacesAndNewlines),
                                        coordinate: capturedCoord,
                                        directionDegrees: capturedDir
                                    )
                                    dismiss()
                                } label: {
                                    VStack(spacing: 10) {
                                        Image(systemName: kind.systemImage)
                                            .font(.system(size: 30, weight: .bold))
                                            .foregroundStyle(.white)
                                            .frame(width: 56, height: 56)
                                            .background(kind.color)
                                            .clipShape(Circle())
                                        Text(kind.displayName)
                                            .font(.system(size: 15, weight: .bold))
                                            .foregroundStyle(HimaTheme.textPrimary)
                                            .multilineTextAlignment(.center)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 120)
                                    .himaCard(cornerRadius: 18, strokeColor: kind.color.opacity(0.6))
                                }
                                .disabled(didSubmit)
                            }
                        }

                        TextField("Nota opcional (ej: mano al norte)", text: $customNote)
                            .padding(14)
                            .foregroundStyle(HimaTheme.textPrimary)
                            .himaCard(cornerRadius: 14)
                    }
                    .padding()
                }
            }
            .navigationTitle("Reportar Alerta")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                        .foregroundStyle(HimaTheme.amber)
                }
            }
            .onAppear {
                capturedCoord = overrideCoordinate ?? appState.locationEngine.currentLocation?.coordinate
                capturedDir = (overrideCoordinate == nil && appState.locationEngine.speedKmh >= 5) ? appState.locationEngine.courseDegrees : nil
            }
        }
    }
}
