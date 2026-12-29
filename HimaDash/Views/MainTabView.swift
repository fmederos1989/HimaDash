import SwiftUI
import SwiftData

struct MainTabView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.modelContext) private var modelContext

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
                    .padding(.top, 54)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(99)
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: appState.toastMessage)
        .onAppear {
            appState.configure(modelContext: modelContext)
        }
        .sheet(isPresented: $appState.showQuickReportSheet) {
            QuickReportSheet()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }
}
