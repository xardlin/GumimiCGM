import SwiftUI
import SibionicsKit

enum QuickJournalSheetMode {
    case mealAndInsulin
    case calibrationOnly
}

struct QuickJournalSheet: View {
    @EnvironmentObject var appState: AppStateViewModel
    @Environment(\.dismiss) private var dismiss
    let mode: QuickJournalSheetMode

    @State private var carbsText = ""
    @State private var proteinText = ""
    @State private var fatText = ""
    @State private var carbSpeed: CarbSpeed = .medium
    @State private var insulinText = ""
    @State private var insulinProfile: InsulinProfile = .rapidNovoHumalog
    @State private var fingerstickText = ""
    @State private var calibrateSensor = true
    @State private var note = ""
    @State private var eventDate = Date()
    @State private var showFoodPicker = false

    private func parsedDouble(_ text: String) -> Double? {
        Double(text.replacingOccurrences(of: ",", with: "."))
    }

    private var bolusSuggestion: InsulinSuggestion? {
        JournalDoseCalculator.insulinForCarbs(
            carbsGrams: parsedDouble(carbsText),
            proteinGrams: parsedDouble(proteinText),
            fatGrams: parsedDouble(fatText),
            macrosEnabled: appState.macrosEnabledInCalculator,
            glucoseMgdl: appState.latestReading?.glucoseMgdl,
            carbRatioGramsPerUnit: appState.carbRatioGramsPerUnit,
            isfMgdlPerUnit: appState.unit.fromDisplay(appState.isfDisplayPerUnit),
            targetMgdl: appState.doseTargetMgdl,
            activeInsulinUnits: appState.activeTreatment.iobUnits
        )
    }

    private var coveredCarbsHint: Double? {
        guard (parsedDouble(carbsText) ?? 0) <= 0 else { return nil }
        return JournalDoseCalculator.carbsCoveredByInsulin(
            insulinUnits: parsedDouble(insulinText),
            glucoseMgdl: appState.latestReading?.glucoseMgdl,
            carbRatioGramsPerUnit: appState.carbRatioGramsPerUnit,
            isfMgdlPerUnit: appState.unit.fromDisplay(appState.isfDisplayPerUnit),
            targetMgdl: appState.doseTargetMgdl,
            activeInsulinUnits: appState.activeTreatment.iobUnits
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                if mode == .mealAndInsulin {
                    Section("Углеводы и инсулин") {
                        Button {
                            showFoodPicker = true
                        } label: {
                            Label("Подобрать еду по базе (\(appState.bundledFoods.count + appState.customFoods.count) продуктов)", systemImage: "carrot.fill")
                                .foregroundColor(GumimiTheme.carbsOrange)
                        }
                        TextField("Углеводы (грамм, напр. 45)", text: $carbsText)
                            .keyboardType(.decimalPad)
                        if appState.macrosEnabledInCalculator {
                            HStack {
                                TextField("Белки (г)", text: $proteinText)
                                    .keyboardType(.decimalPad)
                                TextField("Жиры (г)", text: $fatText)
                                    .keyboardType(.decimalPad)
                            }
                        }
                        Picker("Скорость углеводов", selection: $carbSpeed) {
                            ForEach(CarbSpeed.allCases, id: \.self) { s in
                                Text(s.titleRu).tag(s)
                            }
                        }
                        TextField("Инсулин (Ед, напр. 4.5)", text: $insulinText)
                            .keyboardType(.decimalPad)
                        Picker("Профиль инсулина", selection: $insulinProfile) {
                            ForEach(InsulinProfile.allCases, id: \.self) { p in
                                Text(p.titleRu).tag(p)
                            }
                        }
                    }

                    if let sug = bolusSuggestion {
                        Section("Калькулятор дозы (справочно)") {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(String(format: "На еду: %.1f Ед  •  Коррекция: %.1f Ед", sug.foodInsulinUnits, sug.correctionInsulinUnits))
                                        .font(.caption)
                                        .foregroundColor(GumimiTheme.textSecondary)
                                    if sug.activeInsulinCreditUnits > 0 {
                                        Text(String(format: "Вычтен активный инсулин (IOB): −%.1f Ед", sug.activeInsulinCreditUnits))
                                            .font(.caption2)
                                            .foregroundColor(GumimiTheme.insulinBlue)
                                    }
                                }
                                Spacer()
                                Button(String(format: "Подставить %.1f Ед", sug.totalInsulinUnits)) {
                                    insulinText = String(format: "%.1f", sug.totalInsulinUnits)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(GumimiTheme.insulinBlue)
                            }
                        }
                    } else if let grams = coveredCarbsHint {
                        Section("Оценка углеводов для дозы") {
                            Text("Введённый инсулин покрывает примерно \(Int(grams)) г углеводов (с учётом IOB и текущего сахара).")
                                .font(.caption)
                                .foregroundColor(GumimiTheme.carbsOrange)
                        }
                    }
                }

                Section("Глюкометр (кровь из пальца)") {
                    TextField("Сахар по глюкометру (\(appState.unit.labelRu))", text: $fingerstickText)
                        .keyboardType(.decimalPad)
                    Toggle("Использовать для калибровки датчика", isOn: $calibrateSensor)
                }

                Section("Время и заметка") {
                    DatePicker("Время", selection: $eventDate)
                    TextField("Комментарий (напр. ужин, прогулка)", text: $note)
                }
            }
            .navigationTitle(mode == .calibrationOnly ? "Калибровка датчика" : "Новая запись")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        appState.addJournalEntry(
                            carbsGrams: parsedDouble(carbsText),
                            proteinGrams: parsedDouble(proteinText),
                            fatGrams: parsedDouble(fatText),
                            carbSpeed: carbSpeed,
                            insulinUnits: parsedDouble(insulinText),
                            insulinProfile: insulinProfile,
                            fingerstickDisplayValue: parsedDouble(fingerstickText),
                            calibrateWithFingerstick: calibrateSensor,
                            note: note,
                            atDate: eventDate
                        )
                        dismiss()
                    }
                    .bold()
                }
            }
            .sheet(isPresented: $showFoodPicker) {
                FoodPickerSheet { c, p, f, speed, summary in
                    carbsText = String(format: "%.1f", c)
                    if p > 0 { proteinText = String(format: "%.1f", p) }
                    if f > 0 { fatText = String(format: "%.1f", f) }
                    carbSpeed = speed
                    if note.trimmingCharacters(in: .whitespaces).isEmpty {
                        note = summary
                    } else {
                        note += "; " + summary
                    }
                }
            }
        }
    }
}

struct JournalView: View {
    @EnvironmentObject var appState: AppStateViewModel
    @State private var showAddSheet = false
    @State private var entries: [JournalEntry] = []

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Активный инсулин (IOB)")
                                .font(.caption).foregroundColor(GumimiTheme.textSecondary)
                            Text(String(format: "%.2f Ед", appState.activeTreatment.iobUnits))
                                .font(.title3.bold()).foregroundColor(GumimiTheme.insulinBlue)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("Активные углеводы (COB)")
                                .font(.caption).foregroundColor(GumimiTheme.textSecondary)
                            Text(String(format: "%.0f г", appState.activeTreatment.cobGrams))
                                .font(.title3.bold()).foregroundColor(GumimiTheme.carbsOrange)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("История записей (7 дней)") {
                    if entries.isEmpty {
                        Text("Записей пока нет. Нажмите +, чтобы добавить еду, инсулин или замер глюкометром — это сделает прогноз точнее.")
                            .font(.caption)
                            .foregroundColor(GumimiTheme.textSecondary)
                    }
                    ForEach(entries) { e in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(formatTime(e.timestampMs))
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(GumimiTheme.textSecondary)
                                Spacer()
                                if e.isCalibration {
                                    Text("Калибровка")
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(Capsule().fill(GumimiTheme.low.opacity(0.2)))
                                        .foregroundColor(GumimiTheme.low)
                                }
                            }
                            HStack(spacing: 12) {
                                if let c = e.carbsGrams {
                                    Label("\(Int(c)) г", systemImage: "fork.knife")
                                        .foregroundColor(GumimiTheme.carbsOrange)
                                }
                                if (e.proteinGrams ?? 0) > 0 || (e.fatGrams ?? 0) > 0 {
                                    Text("Б:\(Int(e.proteinGrams ?? 0)) Ж:\(Int(e.fatGrams ?? 0))")
                                        .font(.caption)
                                        .foregroundColor(GumimiTheme.textSecondary)
                                }
                                if let u = e.insulinUnits {
                                    Label(String(format: "%.1f Ед", u), systemImage: "cross.vial.fill")
                                        .foregroundColor(GumimiTheme.insulinBlue)
                                }
                                if let fg = e.fingerstickMgdl {
                                    Label("\(appState.unit.format(mgdl: fg))", systemImage: "drop.fill")
                                        .foregroundColor(.white)
                                }
                            }
                            .font(.subheadline.weight(.semibold))
                            if !e.note.isEmpty {
                                Text(e.note).font(.caption).foregroundColor(GumimiTheme.textSecondary)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                    .onDelete { offsets in
                        for idx in offsets {
                            appState.deleteJournalEntry(id: entries[idx].id)
                        }
                        reload()
                    }
                }
            }
            .navigationTitle("Дневник")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showAddSheet = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                    }
                }
            }
            .onAppear { reload() }
            .sheet(isPresented: $showAddSheet, onDismiss: reload) {
                QuickJournalSheet(mode: .mealAndInsulin)
            }
        }
    }

    private func reload() {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000) + 3_600_000
        entries = appState.store.fetchJournalEntries(fromMs: nowMs - 7 * 86_400_000, toMs: nowMs)
    }

    private func formatTime(_ ms: Int64) -> String {
        let f = DateFormatter()
        f.dateFormat = "dd.MM HH:mm"
        return f.string(from: Date(timeIntervalSince1970: Double(ms) / 1000.0))
    }
}
