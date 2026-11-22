import SwiftUI

struct MainTabView: View {
    @EnvironmentObject var appState: AppStateViewModel
    @State private var selectedTab = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            DashboardView(switchToSensorTab: { selectedTab = 3 })
                .tabItem {
                    Label("Главная", systemImage: "waveform.path.ecg")
                }
                .tag(0)

            HistoryAndStatsView()
                .tabItem {
                    Label("История", systemImage: "chart.bar.xaxis")
                }
                .tag(1)

            JournalView()
                .tabItem {
                    Label("Дневник", systemImage: "book.closed.fill")
                }
                .tag(2)

            SensorScreen()
                .tabItem {
                    Label("Датчик", systemImage: "sensor.tag.radiowaves.forward")
                }
                .tag(3)

            SettingsAndAlarmsView()
                .tabItem {
                    Label("Настройки", systemImage: "gearshape.fill")
                }
                .tag(4)
        }
        .tint(GumimiTheme.inRange)
        .background(GumimiTheme.background.ignoresSafeArea())
    }
}
