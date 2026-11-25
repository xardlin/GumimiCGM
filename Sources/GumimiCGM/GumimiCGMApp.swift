import SwiftUI
#if canImport(UIKit)
import UIKit

@MainActor
final class GumimiAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Eagerly instantiate AppStateViewModel + CBCentralManager so iOS CoreBluetooth
        // background relaunches (willRestoreState) work even before any SwiftUI scene mounts.
        let btIds = launchOptions?[.bluetoothCentrals] as? [String]
        let state = AppStateViewModel.shared
        state.bleManager.appendExternalLog(
            btIds != nil
                ? "App relaunched in background by CoreBluetooth: \(btIds!.joined(separator: ","))"
                : "App launched normally"
        )
        state.alarmManager.ensureKeepAliveRunning()
        return true
    }
}
#endif

@main
struct GumimiCGMApp: App {
    #if canImport(UIKit)
    @UIApplicationDelegateAdaptor(GumimiAppDelegate.self) private var appDelegate
    #endif
    @ObservedObject private var appState = AppStateViewModel.shared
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
                        appState.handleAppDidEnterBackground()
                    default:
                        break
                    }
                }
        }
    }
}
