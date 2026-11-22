import SwiftUI
import SibionicsKit

struct PredictionInspectorView: View {
    @EnvironmentObject var appState: AppStateViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let hint = appState.currentDoseHint {
                    Section("Умная подсказка состояния") {
                        Label(hint.formattedRu(unit: appState.unit), systemImage: hint.kind == .carbs ? "fork.knife" : "cross.vial.fill")
                            .font(.subheadline.bold())
                            .foregroundColor(hint.kind == .carbs ? GumimiTheme.low : GumimiTheme.insulinBlue)
                        Text("Логика JugglucoNG: углеводы округляются вверх с запасом от гипогликемии, а коррекция инсулином считается строго от текущего сахара (не от пика) с вычетом всего активного инсулина (IOB).")
                            .font(.caption)
                            .foregroundColor(GumimiTheme.textSecondary)
                    }
                }

                Section("1. Стандартный прогноз (тренд + еда/инсулин)") {
                    if appState.forecastPoints.count > 1, let origin = appState.latestReading {
                        ForEach([15, 30, 45, 60], id: \.self) { mins in
                            if let pt = appState.forecastPoints.first(where: { ($0.timestampMs - origin.timestampMs) >= Int64(mins - 1) * 60_000 }) {
                                HStack {
                                    Text("Через \(mins) мин")
                                    Spacer()
                                    Text("\(appState.unit.format(mgdl: pt.valueMgdl)) \(appState.unit.labelRu)")
                                        .bold()
                                        .monospacedDigit()
                                        .foregroundColor(GumimiTheme.forecast)
                                    Text("(\(appState.unit.format(mgdl: pt.lowerMgdl))–\(appState.unit.format(mgdl: pt.upperMgdl)))")
                                        .font(.caption.monospacedDigit())
                                        .foregroundColor(GumimiTheme.textSecondary)
                                }
                            }
                        }
                    } else {
                        Text("Нужно минимум 2 свежих измерения датчика.")
                            .font(.caption)
                            .foregroundColor(GumimiTheme.textSecondary)
                    }
                }

                Section("2. Персональный ИИ-прогноз (Ridge ML по вашей истории)") {
                    Toggle("Показывать пунктир ИИ-прогноза на графике", isOn: $appState.enablePersonalMlForecast)

                    if let m = appState.personalMlModel {
                        HStack {
                            Text("Статус модели")
                            Spacer()
                            Text(m.reliable ? "Активна (прошла holdout-тест)" : "Слабее инерции — отключена")
                                .font(.caption.bold())
                                .foregroundColor(m.reliable ? GumimiTheme.inRange : GumimiTheme.high)
                        }
                        HStack {
                            Text("Обучающих точек / дней")
                            Spacer()
                            Text("\(m.trainingRows) • \(String(format: "%.1f дн.", m.trainingDays))")
                                .monospacedDigit()
                                .foregroundColor(GumimiTheme.textSecondary)
                        }
                        if m.holdoutRmse.isFinite && m.holdoutPersistenceRmse.isFinite {
                            HStack {
                                Text("Ошибка 30м (ИИ vs Без изменений)")
                                Spacer()
                                Text(String(format: "%.1f vs %.1f мг/дл", m.holdoutRmse, m.holdoutPersistenceRmse))
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(m.reliable ? GumimiTheme.inRange : GumimiTheme.high)
                            }
                        }
                        if !appState.personalMlForecastPoints.isEmpty, let origin = appState.latestReading {
                            ForEach([15, 30, 60], id: \.self) { mins in
                                if let pt = appState.personalMlForecastPoints.first(where: { ($0.timestampMs - origin.timestampMs) >= Int64(mins - 1) * 60_000 }) {
                                    HStack {
                                        Text("ИИ через \(mins) мин")
                                        Spacer()
                                        Text("\(appState.unit.format(mgdl: pt.valueMgdl)) \(appState.unit.labelRu)")
                                            .bold()
                                            .monospacedDigit()
                                            .foregroundColor(Color.purple.opacity(0.9))
                                    }
                                }
                            }
                        }
                    } else {
                        Text("Модель ещё не обучена: для обучения Ridge-регрессии по 8 признакам нужно минимум ~2 суток (576 пятиминутных окон) непрерывной истории.")
                            .font(.caption)
                            .foregroundColor(GumimiTheme.textSecondary)
                    }

                    Button("Обучить ИИ-модель сейчас") {
                        appState.retrainPersonalForecastIfNeeded(force: true)
                    }
                }

                Section("3. Фактическая точность прогнозов (14 дней)") {
                    if appState.forecastAccuracy.standardHorizons.isEmpty && appState.forecastAccuracy.personalMlHorizons.isEmpty {
                        Text("Статистика точности (MAE / RMSE / Clarke A+B%) накопится автоматически по мере поступления реальных замеров.")
                            .font(.caption)
                            .foregroundColor(GumimiTheme.textSecondary)
                    } else {
                        ForEach(appState.forecastAccuracy.standardHorizons) { m in
                            HStack {
                                Text("Стандарт +\(m.horizonMinutes)м (\(m.count))")
                                    .font(.caption.weight(.medium))
                                Spacer()
                                Text(String(format: "MAE %.1f • A+B %.0f%%", appState.unit.toDisplay(m.maeMgdl), m.clarkeABPercent))
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(GumimiTheme.forecast)
                            }
                        }
                        ForEach(appState.forecastAccuracy.personalMlHorizons) { m in
                            HStack {
                                Text("ИИ +\(m.horizonMinutes)м (\(m.count))")
                                    .font(.caption.weight(.medium))
                                Spacer()
                                Text(String(format: "MAE %.1f • A+B %.0f%%", appState.unit.toDisplay(m.maeMgdl), m.clarkeABPercent))
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(Color.purple.opacity(0.9))
                            }
                        }
                        if appState.forecastAccuracy.paired30Count > 0,
                           let sMae = appState.forecastAccuracy.paired30StdMaeMgdl,
                           let mMae = appState.forecastAccuracy.paired30MlMaeMgdl {
                            Text(String(format: "Парное сравнение +30м (%d): Стандарт %.1f vs ИИ %.1f %@",
                                        appState.forecastAccuracy.paired30Count,
                                        appState.unit.toDisplay(sMae),
                                        appState.unit.toDisplay(mMae),
                                        appState.unit.labelRu))
                                .font(.caption2)
                                .foregroundColor(GumimiTheme.textSecondary)
                        }
                    }
                }
            }
            .navigationTitle("Инспектор прогноза")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Готово") { dismiss() }
                }
            }
            .onAppear {
                appState.recomputeAccuracySummary()
            }
        }
    }
}
