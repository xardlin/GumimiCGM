import SwiftUI
#if canImport(UIKit)
import UIKit

@MainActor
final class GumimiAppDelegate: NSObject, UIApplicationDelegate {
    private static func appStateLabel(_ state: UIApplication.State) -> String {
        switch state {
        case .active: return "active"
        case .inactive: return "inactive"
        case .background: return "background"
        @unknown default: return "unknown"
        }
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Eagerly instantiate AppStateViewModel + CBCentralManager so iOS CoreBluetooth
        // background relaunches (willRestoreState) work even before any SwiftUI scene mounts.
        let btIds = launchOptions?[.bluetoothCentrals] as? [String]
        let state = AppStateViewModel.shared
        let stateStr = Self.appStateLabel(application.applicationState)
        state.alarmManager.clearAppTerminatedAlert()
        state.bleManager.appendExternalLog(
            btIds != nil
                ? "App relaunched in background by CoreBluetooth [\(stateStr)]: \(btIds!.joined(separator: ","))"
                : "App launched [\(stateStr)] (keepAliveOptIn=\(state.backgroundKeepAliveEnabled))"
        )
        if state.shouldRunAudioKeepAlive {
            state.alarmManager.ensureKeepAliveRunning()
        }
        return true
    }

    func application(_ application: UIApplication, didDiscardSceneSessions sceneSessions: Set<UISceneSession>) {
        AppStateViewModel.shared.bleManager.appendExternalLog(
            "Scene session(s) discarded [\(Self.appStateLabel(application.applicationState))] count=\(sceneSessions.count)"
        )
    }

    func applicationWillTerminate(_ application: UIApplication) {
        let state = AppStateViewModel.shared
        state.bleManager.appendExternalLog("App will terminate [\(Self.appStateLabel(application.applicationState))]")
        if state.isMonitoringActive && state.alarmSettings.signalLossEnabled {
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            let quiet = state.quietWindow.isActive(nowMs: nowMs) || state.snoozeRemainingSeconds > 0
            state.alarmManager.scheduleAppTerminatedAlertSync(silent: quiet) {
                state.store.checkpointForBackground()
            }
        } else {
            state.store.checkpointForBackground()
        }
    }

    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {
        AppStateViewModel.shared.bleManager.appendExternalLog(
            "Memory warning [\(Self.appStateLabel(application.applicationState))]"
        )
    }

    func applicationProtectedDataWillBecomeUnavailable(_ application: UIApplication) {
        AppStateViewModel.shared.bleManager.appendExternalLog("Device locked (protected data unavailable)")
    }

    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        AppStateViewModel.shared.bleManager.appendExternalLog("Device unlocked (protected data available)")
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
