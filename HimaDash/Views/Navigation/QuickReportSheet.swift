import SwiftUI
import CoreLocation

struct QuickReportSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    var overrideCoordinate: CLLocationCoordinate2D? = nil

    @State private var selectedCategory: AlertCategory = .radar
    @State private var selectedSpeed: Int? = 60
    @State private var customNote: String = ""
    @State private var capturedCoord: CLLocationCoordinate2D?
    @State private var capturedDir: Double?
    @State private var didSubmit = false

    private var speedPresets: [Int?] {
        switch selectedCategory {
        case .radar: return [nil, 45, 60, 75, 90, 110]
        case .attentionPoint: return [nil, 30, 45, 60]
        case .roadHazard: return []
        }
    }

    private var reportKinds: [CameraKind] {
        CameraKind.kinds(in: selectedCategory)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                HimaTheme.bgPrimary.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(overrideCoordinate != nil ? "Se guarda en el punto elegido en el mapa." : "Se guarda al instante en tu posición GPS actual.")
                            .font(.subheadline)
                            .foregroundStyle(HimaTheme.textSecondary)

                        Picker("Categoría", selection: $selectedCategory) {
                            ForEach(AlertCategory.allCases) { cat in
                                Text(cat.displayName).tag(cat)
                            }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: selectedCategory) { _, newCat in
                            switch newCat {
                            case .radar: selectedSpeed = 60
                            case .attentionPoint: selectedSpeed = nil
                            case .roadHazard: selectedSpeed = nil
                            }
                        }

                        // Speed limit selector (radars and attention points)
                        if !speedPresets.isEmpty {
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
                        }

                        // Glove-friendly 2-column report grid
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                            ForEach(reportKinds) { kind in
                                Button {
                                    guard !didSubmit else { return }
                                    didSubmit = true
                                    let speedToSave = (kind.category == .radar || kind == .urbanZone || kind == .schoolZone) ? selectedSpeed : nil
                                    appState.addUserReport(
                                        kind: kind,
                                        speedLimitKmh: speedToSave,
                                        notes: customNote.trimmingCharacters(in: .whitespacesAndNewlines),
                                        coordinate: capturedCoord,
                                        directionDegrees: capturedDir
                                    )
                                    dismiss()
                                } label: {
                                    VStack(spacing: 10) {
                                        Image(systemName: kind.systemImage)
                                            .font(.system(size: 28, weight: .bold))
                                            .foregroundStyle(.white)
                                            .frame(width: 54, height: 54)
                                            .background(kind.color)
                                            .clipShape(Circle())
                                        Text(kind.displayName)
                                            .font(.system(size: 14, weight: .bold))
                                            .foregroundStyle(HimaTheme.textPrimary)
                                            .multilineTextAlignment(.center)
                                            .lineLimit(2)
                                    }
                                    .padding(.horizontal, 6)
                                    .frame(maxWidth: .infinity, minHeight: 116)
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
