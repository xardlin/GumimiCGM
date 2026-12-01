import SwiftUI
import UIKit
import UniformTypeIdentifiers
import SibionicsKit

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .commaSeparatedText, .pdf] }
    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let d = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = d
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct SettingsAndAlarmsView: View {
    @EnvironmentObject var appState: AppStateViewModel

    private enum ImportKind {
        case jsonBackup
        case jugglucoHistory
    }

    @State private var showExporter = false
    @State private var exportContentType: UTType = .json
    @State private var exportFilename = "GumimiCGM_Backup"
    @State private var exportDoc: BackupDocument?

    @State private var showImporter = false
    @State private var importKind: ImportKind = .jsonBackup
    @State private var importerTypes: [UTType] = [.json]
    @State private var backupMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Единицы измерения и профиль") {
                    Picker("Единицы сахара", selection: $appState.unit) {
                        ForEach(GlucoseUnit.allCases, id: \.self) { u in
                            Text(u.labelRu).tag(u)
                        }
                    }
                    HStack {
                        Text("Фактор чувствительности (ISF)")
                        Spacer()
                        TextField("2.5", value: $appState.isfDisplayPerUnit, format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 70)
                        Text("\(appState.unit.labelRu)/Ед").foregroundColor(.gray)
                    }
                    HStack {
                        Text("Углеводный коэфф. (УК)")
                        Spacer()
                        TextField("10", value: $appState.carbRatioGramsPerUnit, format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 70)
                        Text("г/Ед").foregroundColor(.gray)
                    }
                    thresholdRow("Целевой сахар для доз", mgdlBinding: $appState.doseTargetMgdl)
                    Toggle("Учитывать белки и жиры (БЖУ) в расчёте дозы", isOn: $appState.macrosEnabledInCalculator)
                    Toggle("Подсказывать коррекцию в коридоре нормы", isOn: $appState.correctInRangeHints)
                }

                Section("Тревоги и оповещения") {
                    Toggle("Критически низкий сахар", isOn: $appState.alarmSettings.urgentLowEnabled)
                    thresholdRow("Порог опасного низа", mgdlBinding: $appState.alarmSettings.urgentLowMgdl)

                    Toggle("Низкий сахар", isOn: $appState.alarmSettings.lowEnabled)
                    thresholdRow("Нижний порог", mgdlBinding: $appState.alarmSettings.lowMgdl)

                    Toggle("Предупреждение по прогнозу (гипо)", isOn: $appState.alarmSettings.forecastLowEnabled)
                    Toggle("Умный фильтр пред-гипо (COB + 2 замера)", isOn: $appState.alarmSettings.useSmartForecastLowGate)

                    Toggle("Высокий сахар", isOn: $appState.alarmSettings.highEnabled)
                    thresholdRow("Верхний порог", mgdlBinding: $appState.alarmSettings.highMgdl)

                    Toggle("Быстрое падение (Δ)", isOn: $appState.alarmSettings.fastDropEnabled)
                    Toggle("Потеря сигнала датчика", isOn: $appState.alarmSettings.signalLossEnabled)
                    Toggle("Уведомление «Сигнал восстановлен»", isOn: $appState.signalRestoredAlertsEnabled)
                    Stepper("Потеря сигнала через \(appState.alarmSettings.signalLossMinutes) мин", value: $appState.alarmSettings.signalLossMinutes, in: 5...60, step: 5)
                    Stepper("Пауза «Тише» на \(appState.alarmSettings.snoozeMinutes) мин", value: $appState.alarmSettings.snoozeMinutes, in: 10...120, step: 10)
                    Toggle("Усиленный звук в фоне", isOn: $appState.alarmSettings.backgroundAudioOverride)
                    Toggle("Тихий аудио-поток в фоне (GS1 CN / Наблюдатель / Siri)", isOn: $appState.backgroundKeepAliveEnabled)
                    Text("Режим: \(appState.alarmManager.keepAliveStatusRu). Для Sibionics 2 / GS1 EU / Hematonix / GS3 держите ВЫКЛ — нативный Bluetooth сам будит приложение раз в минуту и позволяет iOS обновлять Dynamic Island и экран блокировки. Включайте только для китайского GS1 CN, Nightscout Наблюдателя или Siri на заблокированном экране (iOS запрещает обновлять Live Activity при воспроизведении фонового аудио).")
                        .font(.caption)
                        .foregroundColor(GumimiTheme.textSecondary)

                    HStack {
                        Button("Проверить звук (Низ)") {
                            appState.alarmManager.testAlarmSound(urgent: true)
                        }
                        Spacer()
                        Button("Проверить звук (Верх)") {
                            appState.alarmManager.testAlarmSound(urgent: false)
                        }
                    }
                }

                Section("Тихий режим (кино / встреча / без звука)") {
                    if appState.quietRemainingMinutes > 0 {
                        HStack {
                            Text("Активен ещё \(appState.quietRemainingMinutes) мин")
                                .bold()
                                .foregroundColor(GumimiTheme.high)
                            Spacer()
                            Button("Выключить сейчас") {
                                appState.endQuietWindow()
                            }
                            .foregroundColor(GumimiTheme.low)
                        }
                    } else {
                        HStack(spacing: 8) {
                            ForEach([30, 60, 120, 180], id: \.self) { mins in
                                Button(mins >= 60 ? "\(mins / 60) ч" : "\(mins) м") {
                                    appState.startQuietWindow(minutes: mins)
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                    Stepper(
                        "Прорыв звука при низком через \(appState.quietWindow.breakthroughMinutes) мин",
                        value: Binding(
                            get: { appState.quietWindow.breakthroughMinutes },
                            set: { appState.quietWindow = QuietWindowState(untilMs: appState.quietWindow.untilMs, breakthroughMinutes: $0) }
                        ),
                        in: 5...30,
                        step: 5
                    )
                    Text("Опасный низ (<3.1) звучит ВСЕГДА. Остальные сигналы приходят без звука на время окна.")
                        .font(.caption)
                        .foregroundColor(GumimiTheme.textSecondary)
                }

                Section("Dynamic Island и Экран блокировки (Live Activity)") {
                    Toggle("Показывать сахар в Dynamic Island и на экране блокировки", isOn: $appState.liveActivityEnabled)
                    Text("Статус: \(appState.liveActivityManager.lastStatusRu). На iPhone 14 Pro–17 Pro сахар, стрелка и дельта отображаются прямо в «островке» и на закреплённой карточке экрана блокировки.")
                        .font(.caption)
                        .foregroundColor(GumimiTheme.textSecondary)
                }

                Section("Apple Watch и Экран блокировки (Календарь)") {
                    Toggle("Транслировать сахар в «Сахар GumimiCGM»", isOn: $appState.calendarBridgeEnabled)
                    Button("Разрешить доступ к Календарю и обновить") {
                        Task {
                            let ok = await appState.calendarBridge.requestAccess()
                            if ok, let r = appState.latestReading {
                                let fc30 = appState.forecastPoints.first(where: { ($0.timestampMs - r.timestampMs) >= 29 * 60_000 })
                                appState.calendarBridge.publishReading(r, forecast30: fc30, treatment: appState.activeTreatment, hint: appState.currentDoseHint, unit: appState.unit, sensor: appState.activeSensor, force: true)
                            }
                        }
                    }
                    Text("\(appState.calendarBridge.lastStatusRu). Работает с бесплатной 7-дневной подписью: добавьте виджет Календаря на циферблат Apple Watch, экран блокировки iPhone или CarPlay.")
                        .font(.caption)
                        .foregroundColor(GumimiTheme.textSecondary)
                }

                Section("Siri, Быстрые команды iOS и Локальный API") {
                    Toggle("Локальный HTTP API (127.0.0.1:17580)", isOn: $appState.localApiEnabled)
                    Button("Копировать URL для Siri (/spoken.txt)") {
                        UIPasteboard.general.string = "http://127.0.0.1:\(LocalHttpStatusServer.defaultPort)/spoken.txt"
                        backupMessage = "URL скопирован: http://127.0.0.1:\(LocalHttpStatusServer.defaultPort)/spoken.txt"
                    }
                    Text("Совет: в приложении «Команды» на iPhone создайте команду «Какой сахар?» из 2 шагов: Получить содержимое URL (http://127.0.0.1:17580/spoken.txt) → Произнести текст. Работает с Siri бесплатно!")
                        .font(.caption)
                        .foregroundColor(GumimiTheme.textSecondary)
                }

                Section("Голосовая озвучка (TTS на русском)") {
                    Toggle("Озвучивать сахар голосом", isOn: $appState.voiceEnabled)
                    Stepper("Интервал озвучки: каждые \(appState.voiceIntervalMinutes) мин", value: $appState.voiceIntervalMinutes, in: 1...60, step: 5)
                    Toggle("Озвучивать только вне нормы", isOn: $appState.voiceOnlyOutOfRange)
                    Button("Проверить голос сейчас") {
                        let fc30 = appState.forecastPoints.first(where: { r in
                            guard let latest = appState.latestReading else { return false }
                            return (r.timestampMs - latest.timestampMs) >= 29 * 60_000
                        })
                        appState.voiceService.speakTestSample(reading: appState.latestReading, forecast30: fc30, unit: appState.unit)
                    }
                }

                Section("7-дневная подпись iPhone (Sideload)") {
                    let signedDate = Date(timeIntervalSince1970: Double(appState.sideloadSignedAtMs) / 1000.0)
                    let daysUsed = max(0.0, Date().timeIntervalSince(signedDate) / 86400.0)
                    let daysLeft = max(0.0, 7.0 - daysUsed)
                    HStack {
                        Text("Осталось до переподписи")
                        Spacer()
                        Text(String(format: "%.1f дн.", daysLeft))
                            .bold()
                            .foregroundColor(daysLeft < 1.5 ? GumimiTheme.low : GumimiTheme.inRange)
                    }
                    Button("Я обновил сертификат сегодня (сбросить 7 дней)") {
                        appState.markSideloadRenewedNow()
                    }
                    Text("На бесплатном Apple ID iOS просит обновлять подпись раз в 7 дней через SideStore (по Wi‑Fi) или Sideloadly. Если Bundle ID (com.gumimi.cgm) не менять, вся история сохранится!")
                        .font(.caption)
                        .foregroundColor(GumimiTheme.textSecondary)
                }

                Section("Nightscout (Выгрузка или Наблюдатель для семьи)") {
                    TextField("URL сервера (https://...)", text: $appState.nightscoutURL)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    SecureField("API Secret", text: $appState.nightscoutSecret)
                    Toggle("Режим Наблюдателя (читать сахар с чужого Nightscout)", isOn: $appState.nightscoutFollowerEnabled)
                        .disabled(appState.nightscoutURL.trimmingCharacters(in: .whitespaces).isEmpty)
                    if appState.nightscoutFollowerEnabled {
                        Button("Обновить из Nightscout сейчас") {
                            Task { await appState.pollNightscoutFollowerOnce() }
                        }
                    }
                }

                Section("Перенос из Android, Отчёт врачу и Бэкапы") {
                    Button {
                        importKind = .jugglucoHistory
                        importerTypes = [.commaSeparatedText, .tabSeparatedText, .plainText]
                        showImporter = true
                    } label: {
                        Label("Импорт истории из Android JugglucoNG (CSV / TSV)", systemImage: "square.and.arrow.down.on.square")
                            .foregroundColor(GumimiTheme.forecast)
                    }

                    Button("Отчёт для врача (PDF, 14 дней)") {
                        let nowMs = max(Int64(Date().timeIntervalSince1970 * 1000), appState.latestReading?.timestampMs ?? 0)
                        let fromMs = nowMs - 14 * 86_400_000
                        let st = appState.store.computeStats(fromMs: fromMs, toMs: nowMs + 60_000)
                        let agp = appState.store.computeAgpProfile(fromMs: fromMs, toMs: nowMs + 60_000)
                        let j = appState.store.fetchJournalEntries(fromMs: fromMs, toMs: nowMs + 60_000)
                        let data = PdfReportGenerator.generateReport(sensor: appState.activeSensor, stats: st, agp: agp, journal: j, unit: appState.unit, days: 14)
                        exportDoc = BackupDocument(data: data)
                        exportContentType = .pdf
                        exportFilename = "GumimiCGM_Report_14d"
                        showExporter = true
                    }

                    Button("Экспорт полной базы (JSON)") {
                        if let data = try? appState.store.exportJsonBackup() {
                            exportDoc = BackupDocument(data: data)
                            exportContentType = .json
                            exportFilename = "GumimiCGM_Backup"
                            showExporter = true
                        }
                    }

                    Button("Экспорт сахаров для врача (CSV)") {
                        exportDoc = BackupDocument(data: appState.store.exportCsvReadings())
                        exportContentType = .commaSeparatedText
                        exportFilename = "GumimiCGM_Readings"
                        showExporter = true
                    }

                    Button("Восстановить базу из JSON") {
                        importKind = .jsonBackup
                        importerTypes = [.json]
                        showImporter = true
                    }

                    if let msg = backupMessage {
                        Text(msg).font(.caption).foregroundColor(GumimiTheme.inRange)
                    }
                }

                Section("О программе и дисклеймер") {
                    Text("GumimiCGM — экспериментальное приложение на базе открытого протокола и алгоритмов JugglucoNG (GPL-3.0). Не является сертифицированным медицинским изделием. Решения о дозах инсулина проверяйте глюкометром.")
                        .font(.caption)
                        .foregroundColor(GumimiTheme.textSecondary)
                }
            }
            .navigationTitle("Настройки")
            .fileExporter(
                isPresented: $showExporter,
                document: exportDoc,
                contentType: exportContentType,
                defaultFilename: exportFilename
            ) { res in
                if case .success = res { backupMessage = "Файл сохранён: \(exportFilename)" }
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: importerTypes) { res in
                guard case .success(let url) = res,
                      url.startAccessingSecurityScopedResource(),
                      let data = try? Data(contentsOf: url) else { return }
                defer { url.stopAccessingSecurityScopedResource() }
                switch importKind {
                case .jsonBackup:
                    if let count = try? appState.store.importJsonBackup(data) {
                        appState.customFoods = appState.store.fetchCustomFoods()
                        appState.reloadChartWindow()
                        backupMessage = "Восстановлено из JSON: \(count) показаний!"
                    } else {
                        backupMessage = "Не удалось прочитать JSON резервную копию."
                    }
                case .jugglucoHistory:
                    let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                    let summary = appState.importJugglucoHistory(text: text)
                    if let err = summary.errorMessageRu {
                        backupMessage = err
                    } else {
                        backupMessage = "Импорт Juggluco: \(summary.readings.count) сахаров, \(summary.journalEntries.count) записей дневника."
                    }
                }
            }
        }
    }

    private func thresholdRow(_ label: String, mgdlBinding: Binding<Double>) -> some View {
        let displayBinding = Binding<Double>(
            get: { (appState.unit.toDisplay(mgdlBinding.wrappedValue) * 10).rounded() / 10 },
            set: { mgdlBinding.wrappedValue = appState.unit.fromDisplay($0) }
        )
        let step = appState.unit == .mmolL ? 0.1 : 5.0
        let range = appState.unit == .mmolL ? 2.2...20.0 : 40.0...360.0
        return Stepper(value: displayBinding, in: range, step: step) {
            HStack {
                Text(label)
                Spacer()
                Text("\(appState.unit.format(mgdl: mgdlBinding.wrappedValue)) \(appState.unit.labelRu)")
                    .monospacedDigit()
                    .foregroundColor(.white)
            }
        }
    }
}
