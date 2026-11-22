import SwiftUI
import SibionicsKit

private struct ChartRangePreset: Identifiable {
    let label: String
    let hours: Double
    var id: Double { hours }
}

struct DashboardView: View {
    @EnvironmentObject var appState: AppStateViewModel
    var switchToSensorTab: () -> Void

    @State private var showQuickTreatment = false
    @State private var showQuickCalibration = false
    @State private var showNightstandMode = false
    @State private var showPredictionInspector = false

    private let rangePresets: [ChartRangePreset] = [
        ChartRangePreset(label: "3ч", hours: 3),
        ChartRangePreset(label: "6ч", hours: 6),
        ChartRangePreset(label: "12ч", hours: 12),
        ChartRangePreset(label: "24ч", hours: 24),
        ChartRangePreset(label: "7д", hours: 168),
        ChartRangePreset(label: "30д", hours: 720)
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    statusHeader
                    alarmOrMacBanner
                    resetBannerIfNeeded
                    heroCard
                    chartCard
                    quickActionsRow
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .background(GumimiTheme.background.ignoresSafeArea())
            .navigationBarHidden(true)
            .sheet(isPresented: $showQuickTreatment) {
                QuickJournalSheet(mode: .mealAndInsulin)
            }
            .sheet(isPresented: $showQuickCalibration) {
                QuickJournalSheet(mode: .calibrationOnly)
            }
            .sheet(isPresented: $showPredictionInspector) {
                PredictionInspectorView()
            }
            .fullScreenCover(isPresented: $showNightstandMode) {
                NightstandModeView()
            }
        }
    }

    private var statusHeader: some View {
        HStack(spacing: 8) {
            Button(action: switchToSensorTab) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 9, height: 9)
                    Text(appState.isDemoMode ? "Демо 硅基轻享" : (appState.nightscoutFollowerEnabled ? "Nightscout" : (appState.activeSensor?.displayName ?? "Нет датчика")))
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(GumimiTheme.card))
            }

            Spacer()

            if let sensor = appState.activeSensor {
                Text("\(GumimiTheme.formatWearDuration(fromMs: sensor.firstStartedMs)) • Ц\(sensor.sessionEpoch + 1)")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundColor(GumimiTheme.forecast)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(GumimiTheme.card))
            }

            if let bat = appState.bleManager.batteryLevel, !appState.isDemoMode && !appState.nightscoutFollowerEnabled {
                HStack(spacing: 3) {
                    Image(systemName: "battery.75")
                    Text("\(bat)%")
                }
                .font(.caption2.monospacedDigit())
                .foregroundColor(GumimiTheme.textSecondary)
            }

            Menu {
                if appState.quietRemainingMinutes > 0 {
                    Button("Отключить тихий режим (ост. \(appState.quietRemainingMinutes)м)") {
                        appState.endQuietWindow()
                    }
                }
                ForEach([30, 60, 120, 180], id: \.self) { mins in
                    Button("Тихий режим на \(mins >= 60 ? "\(mins / 60) ч" : "\(mins) мин")") {
                        appState.startQuietWindow(minutes: mins)
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: appState.quietRemainingMinutes > 0 ? "speaker.slash.circle.fill" : "speaker.wave.2.fill")
                    if appState.quietRemainingMinutes > 0 {
                        Text("\(appState.quietRemainingMinutes)м")
                            .font(.caption2.bold().monospacedDigit())
                    }
                }
                .font(.subheadline)
                .foregroundColor(appState.quietRemainingMinutes > 0 ? GumimiTheme.high : GumimiTheme.textSecondary)
                .padding(.horizontal, appState.quietRemainingMinutes > 0 ? 8 : 7)
                .padding(.vertical, 6)
                .background(Capsule().fill(GumimiTheme.card))
            }

            Button {
                showNightstandMode = true
            } label: {
                Image(systemName: "moon.stars.fill")
                    .font(.subheadline)
                    .foregroundColor(GumimiTheme.forecast)
                    .padding(7)
                    .background(Circle().fill(GumimiTheme.card))
            }
            .accessibilityLabel("Ночной режим")
        }
    }

    private var statusDotColor: Color {
        if appState.isDemoMode || appState.nightscoutFollowerEnabled { return GumimiTheme.forecast }
        if appState.bleManager.connectionState.isConnected { return GumimiTheme.inRange }
        if case .needsMacAddress = appState.bleManager.connectionState { return GumimiTheme.low }
        return GumimiTheme.high
    }

    @ViewBuilder
    private var alarmOrMacBanner: some View {
        if let alarm = appState.activeAlarmBanner {
            HStack(spacing: 10) {
                Image(systemName: "bell.and.waves.left.and.right.fill")
                    .font(.title3)
                    .foregroundColor(.white)
                VStack(alignment: .leading, spacing: 2) {
                    Text(alarm.kind.titleRu)
                        .font(.subheadline.bold())
                        .foregroundColor(.white)
                    Text(alarm.messageRu)
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.9))
                }
                Spacer()
                Button("Тише \(appState.alarmSettings.snoozeMinutes)м") {
                    appState.snoozeActiveAlarms()
                }
                .font(.caption.bold())
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Capsule().fill(Color.black.opacity(0.3)))
                .foregroundColor(.white)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 14).fill(alarm.kind.isUrgent ? GumimiTheme.low : GumimiTheme.high))
        } else if case .needsMacAddress = appState.bleManager.connectionState, !appState.isDemoMode {
            Button(action: switchToSensorTab) {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(GumimiTheme.high)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Нужен Bluetooth MAC-адрес трансмиттера")
                            .font(.subheadline.bold())
                            .foregroundColor(.white)
                        Text("Откройте вкладку «Датчик» и впишите MAC вида XX:XX:XX:XX:XX:XX (его можно скопировать 1 раз из JugglucoNG на Android).")
                            .font(.caption)
                            .foregroundColor(GumimiTheme.textSecondary)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundColor(.gray)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 14).fill(GumimiTheme.cardElevated))
            }
        }
    }

    @ViewBuilder
    private var resetBannerIfNeeded: some View {
        if let dec = appState.resetReminderDecision, dec.showReminder || dec.forced {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.title3)
                    .foregroundColor(GumimiTheme.forecast)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Пора продлить цикл датчика (4+ недель)")
                        .font(.subheadline.bold())
                        .foregroundColor(.white)
                    Text("Текущий таймер скоро закончится. Сброс запустит новый цикл без потери истории.")
                        .font(.caption)
                        .foregroundColor(GumimiTheme.textSecondary)
                }
                Spacer()
                Button("Сбросить") {
                    appState.triggerManualSensorReset()
                }
                .buttonStyle(.borderedProminent)
                .tint(GumimiTheme.forecast)
                .foregroundColor(.black)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 14).fill(GumimiTheme.cardElevated))
        }
    }

    private var heroCard: some View {
        let reading = appState.latestReading
        let gVal = reading.map { appState.unit.format(mgdl: $0.glucoseMgdl) } ?? "--"
        let heroColor = reading.map {
            GumimiTheme.glucoseColor(mgdl: $0.glucoseMgdl, lowMgdl: appState.alarmSettings.lowMgdl, highMgdl: appState.alarmSettings.highMgdl)
        } ?? .gray
        let fc30 = reading.flatMap { r in
            appState.forecastPoints.first(where: { ($0.timestampMs - r.timestampMs) >= 29 * 60_000 })
        }
        let fc60 = appState.forecastPoints.last

        return GumimiTheme.cardStyle(
            VStack(spacing: 12) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(gVal)
                                .font(.system(size: 62, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundColor(heroColor)
                            Text(reading?.trend.symbol ?? "•")
                                .font(.system(size: 40, weight: .semibold))
                                .foregroundColor(heroColor)
                        }
                        HStack(spacing: 10) {
                            Text(appState.unit.labelRu)
                                .font(.subheadline)
                                .foregroundColor(GumimiTheme.textSecondary)
                            if let r = reading {
                                Text("Δ \(appState.unit.formatDelta(mgdlDelta: r.rateMgdlPerMin * 5.0))/5м")
                                    .font(.subheadline.monospacedDigit().weight(.medium))
                                    .foregroundColor(.white.opacity(0.9))
                                Text("• \(GumimiTheme.formatAge(r.timestampMs))")
                                    .font(.caption)
                                    .foregroundColor(GumimiTheme.textSecondary)
                            }
                        }
                    }
                    Spacer()
                    if appState.snoozeRemainingSeconds > 0 {
                        VStack(spacing: 2) {
                            Image(systemName: "bell.slash.fill")
                                .foregroundColor(GumimiTheme.high)
                            Text("\(appState.snoozeRemainingSeconds / 60)м")
                                .font(.caption2.monospacedDigit())
                                .foregroundColor(GumimiTheme.high)
                        }
                        .padding(8)
                        .background(Circle().fill(GumimiTheme.cardElevated))
                    }
                }

                Divider().overlay(Color.white.opacity(0.08))

                HStack(spacing: 8) {
                    Button {
                        showPredictionInspector = true
                    } label: {
                        if let f30 = fc30, let f60 = fc60, appState.forecastPoints.count > 2 {
                            HStack(spacing: 6) {
                                Image(systemName: "sparkles")
                                    .foregroundColor(GumimiTheme.forecast)
                                Text("Прогноз 30м: \(appState.unit.format(mgdl: f30.valueMgdl)) • 60м: \(appState.unit.format(mgdl: f60.valueMgdl))")
                                    .font(.caption.weight(.medium).monospacedDigit())
                                    .foregroundColor(GumimiTheme.forecast)
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundColor(GumimiTheme.forecast.opacity(0.75))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(GumimiTheme.forecast.opacity(0.12)))
                        } else {
                            Text("Инспектор прогноза →")
                                .font(.caption)
                                .foregroundColor(GumimiTheme.forecast)
                        }
                    }
                    Spacer()
                }

                if let hint = appState.currentDoseHint {
                    HStack(spacing: 8) {
                        Image(systemName: hint.kind == .carbs ? "fork.knife.circle.fill" : "cross.vial.fill")
                            .foregroundColor(hint.kind == .carbs ? GumimiTheme.low : GumimiTheme.insulinBlue)
                        Text(hint.formattedRu(unit: appState.unit))
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.white)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill((hint.kind == .carbs ? GumimiTheme.low : GumimiTheme.insulinBlue).opacity(0.18))
                    )
                }

                HStack(spacing: 10) {
                    badgePill(
                        icon: "cross.vial.fill",
                        title: "Актив. инсулин: \(String(format: "%.1f Ед", appState.activeTreatment.iobUnits))",
                        color: GumimiTheme.insulinBlue
                    )
                    badgePill(
                        icon: "fork.knife",
                        title: "Углеводы: \(String(format: "%.0f г", appState.activeTreatment.cobGrams))",
                        color: GumimiTheme.carbsOrange
                    )
                    Spacer()
                }
            }
        )
    }

    private func badgePill(icon: String, title: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.caption2)
            Text(title).font(.caption2.weight(.semibold).monospacedDigit())
        }
        .foregroundColor(color)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Capsule().fill(color.opacity(0.14)))
    }

    private var chartCard: some View {
        GumimiTheme.cardStyle(
            VStack(spacing: 10) {
                HStack(spacing: 6) {
                    ForEach(rangePresets) { preset in
                        let selected = appState.selectedRangePresetHours == preset.hours
                        Button(preset.label) {
                            appState.setChartPreset(hours: preset.hours)
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(selected ? GumimiTheme.inRange : GumimiTheme.cardElevated))
                        .foregroundColor(selected ? .black : .white.opacity(0.85))
                    }
                    Spacer()
                }

                GlucoseCanvasChartView(
                    readings: appState.chartReadings,
                    forecast: appState.forecastPoints,
                    personalMlForecast: appState.personalMlForecastPoints,
                    journal: appState.chartJournal,
                    unit: appState.unit,
                    windowHours: appState.chartWindowHours,
                    panOffsetHours: appState.chartPanOffsetHours,
                    lowThresholdMgdl: appState.alarmSettings.lowMgdl,
                    highThresholdMgdl: appState.alarmSettings.highMgdl,
                    onZoomHoursChanged: { newHours in
                        appState.selectedRangePresetHours = nil
                        appState.chartWindowHours = newHours
                        appState.reloadChartWindow()
                    },
                    onPanByHours: { delta in
                        appState.panChart(byHours: delta)
                    },
                    onResetPan: {
                        appState.resetChartPan()
                    }
                )
            }
        )
    }

    private var quickActionsRow: some View {
        HStack(spacing: 10) {
            Button {
                showQuickTreatment = true
            } label: {
                Label("+ Еда / Инсулин", systemImage: "plus.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 14).fill(GumimiTheme.card))
                    .foregroundColor(.white)
            }

            Button {
                showQuickCalibration = true
            } label: {
                Label("Калибровка", systemImage: "drop.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 14).fill(GumimiTheme.card))
                    .foregroundColor(GumimiTheme.low)
            }
        }
    }
}
