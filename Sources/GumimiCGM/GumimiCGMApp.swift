import SwiftUI

@main
struct GumimiCGMApp: App {
    @StateObject private var appState = AppStateViewModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(appState)
                .preferredColorScheme(.dark)
                .onChange(of: scenePhase) { phase in
                    switch phase {
                    case .active:
                        appState.handleAppDidBecomeActive()
                    case .background:
                        appState.alarmManager.ensureKeepAliveRunning()
                    default:
                        break
                    }
                }
        }
    }
}
