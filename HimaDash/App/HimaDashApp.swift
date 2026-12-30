import SwiftUI
import SwiftData

@main
struct HimaDashApp: App {
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(appState)
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    appState.handleIncomingFile(url)
                }
        }
        .modelContainer(for: [RideRoute.self, SpeedCamera.self, FavoritePlace.self, MaintenanceItem.self, MaintenanceRecord.self, FuelLogEntry.self])
    }
}
