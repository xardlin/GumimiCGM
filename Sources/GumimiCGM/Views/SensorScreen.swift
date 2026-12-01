import SwiftUI
import UIKit
import SibionicsKit

struct SensorScreen: View {
    @EnvironmentObject var appState: AppStateViewModel
    @State private var showWizard = false
    @State private var showReplaceNeedleWizard = false
    @State private var showResetConfirm = false
    @State private var showRemoveSensorDialog = false
    @State private var showBleLogs = false
    @State private var macDraft = ""

    var body: some View {
        NavigationStack {
            List {
                if let sensor = appState.activeSensor {
                    activeSensorSection(sensor)
                    resetAndExtensionSection(sensor)
                    macAddressSection(sensor)
                } else {
                    Section("Нет активного датчика") {
                        Button("Подключить датчик Sibionics (QR / BLE)") {
                            showWizard = true
                        }
                        .foregroundColor(GumimiTheme.inRange)
                    }
                }

                Section("Управление и диагностика") {
                    Toggle("Тихий аудио-поток (только GS1 CN / Наблюдатель / Siri)", isOn: $appState.backgroundKeepAliveEnabled)
                    Toggle("Dynamic Island / Экран блокировки", isOn: $appState.liveActivityEnabled)

                    if let sensor = appState.activeSensor, sensor.variant == .sibionics2 {
                        Button {
                            showReplaceNeedleWizard = true
                        } label: {
                            Label("Заменить иглу (тот же трансмиттер)", systemImage: "arrow.triangle.swap")
                                .foregroundColor(GumimiTheme.inRange)
                        }
                    }

                    Button {
                        showWizard = true
                    } label: {
                        Label("Подключить новый датчик", systemImage: "qrcode.viewfinder")
                    }

                    Picker("Режим расчёта сахара", selection: $appState.algorithmMode) {
                        ForEach(SibionicsAlgorithmMode.allCases, id: \.self) { m in
                            Text(m.titleRu).tag(m)
                        }
                    }

                    Picker("Адаптация калибровок", selection: $appState.calibrationWeightMode) {
                        ForEach(CalibrationWeightMode.allCases, id: \.self) { w in
                            Text(w.titleRu).tag(w)
                        }
                    }

                    Button {
                        appState.rebuildActiveEpochHistory()
                        appState.statusBannerMessage = "График и калибровки текущего цикла пересчитаны!"
                    } label: {
                        Label("Пересчитать график цикла", systemImage: "wand.and.stars")
                    }

                    Button {
                        showBleLogs = true
                    } label: {
                        Label("Журнал Bluetooth (RAW HEX)", systemImage: "terminal")
                    }
                }
            }
            .navigationTitle("Датчик и продление")
            .sheet(isPresented: $showWizard) {
                SibionicsSetupWizardView()
            }
            .sheet(isPresented: $showReplaceNeedleWizard) {
                SibionicsSetupWizardView(replacingSensor: appState.activeSensor)
            }
            .sheet(isPresented: $showBleLogs) {
                BleLogsSheet()
            }
            .alert("Сбросить таймер датчика?", isPresented: $showResetConfirm) {
                Button("Сбросить и продлить", role: .destructive) {
                    appState.triggerManualSensorReset()
                }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Датчик получит команду сброса внутреннего таймера и начнёт новый 14/22-дневный цикл. Вся накопленная история за прошлые недели сохранится в базе.")
            }
            .confirmationDialog(
                "Отвязать датчик и Bluetooth?",
                isPresented: $showRemoveSensorDialog,
                titleVisibility: .visible
            ) {
                Button("Отвязать датчик (сохранить историю сахаров)") {
                    appState.unbindActiveSensor(deleteReadings: false)
                }
                Button("Удалить датчик и все его показания", role: .destructive) {
                    appState.unbindActiveSensor(deleteReadings: true)
                }
                Button("Отмена", role: .cancel) {}
            }
        }
    }

    private func activeSensorSection(_ s: SensorRecord) -> some View {
        Section("Активный датчик") {
            HStack {
                Text("Модель")
                Spacer()
                Text(s.variant.shortLabelRu).foregroundColor(GumimiTheme.textSecondary)
            }
            HStack {
                Text("Статус связи")
                Spacer()
                Text(appState.isDemoMode ? "Демо-симулятор" : appState.bleManager.connectionState.labelRu)
                    .foregroundColor(appState.bleManager.connectionState.isConnected || appState.isDemoMode ? GumimiTheme.inRange : GumimiTheme.high)
            }
            HStack {
                Text("Трансмиттер / Имя")
                Spacer()
                Text(s.displayName).foregroundColor(.white)
            }
            HStack {
                Text("Чувствительность")
                Spacer()
                Text(String(format: "%.2f", s.sensitivity)).monospacedDigit().foregroundColor(GumimiTheme.textSecondary)
            }
            if let bat = appState.bleManager.batteryLevel {
                HStack {
                    Text("Батарея трансмиттера")
                    Spacer()
                    Text("\(bat)%").monospacedDigit().foregroundColor(bat > 20 ? GumimiTheme.inRange : GumimiTheme.low)
                }
            }
            if s.variant == .sibionics2 {
                Button {
                    showReplaceNeedleWizard = true
                } label: {
                    Label("Заменить иглу (оставить трансмиттер \(s.displayName))", systemImage: "arrow.triangle.swap")
                        .foregroundColor(GumimiTheme.inRange)
                }
            }
            if appState.bleManager.connectionState == .idle {
                Button {
                    appState.reconnectActiveSensorBluetooth()
                } label: {
                    Label("Подключить по Bluetooth", systemImage: "dot.radiowaves.left.and.right")
                }
            } else {
                Button {
                    appState.disconnectSensorBluetooth()
                } label: {
                    Label("Отключить Bluetooth (освободить датчик)", systemImage: "antenna.radiowaves.left.and.right.slash")
                        .foregroundColor(GumimiTheme.high)
                }
            }
            Button(role: .destructive) {
                showRemoveSensorDialog = true
            } label: {
                Label("Отвязать / Удалить датчик", systemImage: "trash")
            }
        }
    }

    private func resetAndExtensionSection(_ s: SensorRecord) -> some View {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let cycleDays = max(0.0, Double(nowMs - s.epochStartedMs) / 86_400_000.0)
        let maxCycleDays = Double(
            SibionicsResetPolicy.isEnabled(days: s.autoResetDays)
                ? s.autoResetDays
                : (s.variant == .sibionics2 ? 22 : 14)
        )

        return Section("Продление на 4+ недели (Сброс)") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Текущий цикл #\(s.sessionEpoch + 1)")
                        .font(.subheadline.bold())
                    Spacer()
                    Text(String(format: "%.1f из %.0f дн.", cycleDays, maxCycleDays))
                        .font(.caption.monospacedDigit())
                        .foregroundColor(GumimiTheme.forecast)
                }
                ProgressView(value: min(1.0, cycleDays / maxCycleDays))
                    .tint(cycleDays > maxCycleDays - 2 ? GumimiTheme.high : GumimiTheme.inRange)

                Text("Всего на теле: \(GumimiTheme.formatWearDuration(fromMs: s.firstStartedMs)) • индекс: \(s.lastIndex)")
                    .font(.caption)
                    .foregroundColor(GumimiTheme.textSecondary)
            }
            .padding(.vertical, 4)

            Toggle(
                "Умный авто-сброс (при ровном сахаре)",
                isOn: Binding(
                    get: { SibionicsResetPolicy.isEnabled(days: s.autoResetDays) },
                    set: { appState.updateAutoReset(enabled: $0) }
                )
            )

            if SibionicsResetPolicy.isEnabled(days: s.autoResetDays) {
                Stepper(
                    "Авто-сброс на: \(s.autoResetDays)-й день",
                    value: Binding(
                        get: { min(max(s.autoResetDays, 1), 22) },
                        set: { appState.updateAutoReset(enabled: true, days: $0) }
                    ),
                    in: 1...22
                )
            }

            Button {
                showResetConfirm = true
            } label: {
                Label("Сбросить таймер датчика сейчас", systemImage: "arrow.triangle.2.circlepath.circle.fill")
                    .font(.headline)
                    .foregroundColor(GumimiTheme.forecast)
            }

            if let banner = appState.statusBannerMessage {
                Text(banner).font(.caption).foregroundColor(GumimiTheme.inRange)
            }
        }
    }

    private func macAddressSection(_ s: SensorRecord) -> some View {
        Section("Bluetooth MAC трансмиттера (для авторизации)") {
            HStack {
                TextField("XX:XX:XX:XX:XX:XX", text: $macDraft)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.characters)
                    .onAppear { macDraft = s.macAddress }
                    .onChange(of: s.macAddress) { newVal in macDraft = newVal }
                Button("Применить") {
                    appState.updateSensorMacAddress(macDraft)
                }
                .disabled(macDraft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text("Если iPhone не видит MAC сам, впишите его один раз для вашего многоразового 发射器 (можно посмотреть в карточке датчика в JugglucoNG на Android).")
                .font(.caption)
                .foregroundColor(GumimiTheme.textSecondary)
        }
    }
}

struct BleLogsSheet: View {
    @EnvironmentObject var appState: AppStateViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(appState.bleManager.logs.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundColor(.white)
                }
            }
            .navigationTitle("BLE Лог (\(appState.bleManager.logs.count))")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Копировать") {
                        UIPasteboard.general.string = appState.bleManager.logs.joined(separator: "\n")
                    }
                }
            }
        }
    }
}
