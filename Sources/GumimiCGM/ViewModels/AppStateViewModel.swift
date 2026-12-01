import Foundation
import SwiftUI
import SibionicsKit
#if canImport(UIKit)
import UIKit
#endif
#if canImport(WidgetKit)
import WidgetKit
#endif

@MainActor
public final class AppStateViewModel: ObservableObject {
    public static let shared = AppStateViewModel()

    public let store = SQLiteStore()
    public let bleManager = SibionicsBleManager()
    public let alarmManager = NotificationAndAudioAlarmManager()
    public let calendarBridge = CalendarBridgeService()
    public let voiceService = VoiceReadingsService()
    public let localApi = LocalHttpStatusServer()
    public let liveActivityManager = LiveActivityManager()

    private let nightscout = NightscoutSyncService()
    private let simulator = DemoSensorSimulator()
    private var algorithmBridge = SibionicsAlgorithmBridge()
    private let adaptiveFilter = SibionicsAdaptiveFilter()
    private let alarmEvaluator = AlarmEvaluator()
    private let signalRestoredState = SignalRestoredState()

    @Published public var activeSensor: SensorRecord?
    @Published public var latestReading: GlucoseReading?
    @Published public var chartReadings: [GlucoseReading] = []
    @Published public var chartJournal: [JournalEntry] = []
    @Published public var forecastPoints: [GlucoseForecastPoint] = []
    @Published public var personalMlForecastPoints: [GlucoseForecastPoint] = []
    @Published public var personalMlModel: AdaptiveForecastModel?
    @Published public var forecastAccuracy: ForecastAccuracySummary = .empty
    @Published public var currentDoseHint: StateDoseHint?
    @Published public var activeTreatment: ActiveTreatmentSummary = ActiveTreatmentSummary(iobUnits: 0, cobGrams: 0)
    @Published public var bundledFoods: [FoodItem] = []
    @Published public var customFoods: [FoodItem] = []

    @Published public var chartWindowHours: Double = 6.0
    @Published public var chartPanOffsetHours: Double = 0.0
    @Published public var selectedRangePresetHours: Double? = 6.0

    private var isBootstrapped = false

    @Published public var unit: GlucoseUnit {
        didSet { UserDefaults.standard.set(unit.rawValue, forKey: "gumimi.unit") }
    }
    @Published public var algorithmMode: SibionicsAlgorithmMode {
        didSet {
            UserDefaults.standard.set(algorithmMode.rawValue, forKey: "gumimi.algMode")
            if isBootstrapped { rebuildActiveEpochHistory() }
        }
    }
    @Published public var calibrationWeightMode: CalibrationWeightMode {
        didSet {
            UserDefaults.standard.set(calibrationWeightMode.rawValue, forKey: "gumimi.calWeight")
            if isBootstrapped { rebuildActiveEpochHistory() }
        }
    }
    @Published public var alarmSettings: AlarmSettings {
        didSet {
            if let data = try? JSONEncoder().encode(alarmSettings) {
                UserDefaults.standard.set(data, forKey: "gumimi.alarms")
            }
        }
    }
    @Published public var isDemoMode: Bool {
        didSet { UserDefaults.standard.set(isDemoMode, forKey: "gumimi.demoMode") }
    }
    @Published public var nightscoutURL: String {
        didSet { UserDefaults.standard.set(nightscoutURL, forKey: "gumimi.ns.url") }
    }
    @Published public var nightscoutSecret: String {
        didSet { UserDefaults.standard.set(nightscoutSecret, forKey: "gumimi.ns.secret") }
    }
    @Published public var isfDisplayPerUnit: Double {
        didSet { UserDefaults.standard.set(isfDisplayPerUnit, forKey: "gumimi.isf") }
    }
    @Published public var carbRatioGramsPerUnit: Double {
        didSet { UserDefaults.standard.set(carbRatioGramsPerUnit, forKey: "gumimi.icr") }
    }
    @Published public var doseTargetMgdl: Double {
        didSet { UserDefaults.standard.set(doseTargetMgdl, forKey: "gumimi.doseTargetMgdl") }
    }
    @Published public var correctInRangeHints: Bool {
        didSet { UserDefaults.standard.set(correctInRangeHints, forKey: "gumimi.correctInRange") }
    }
    @Published public var macrosEnabledInCalculator: Bool {
        didSet { UserDefaults.standard.set(macrosEnabledInCalculator, forKey: "gumimi.macrosEnabled") }
    }
    @Published public var calendarBridgeEnabled: Bool {
        didSet {
            UserDefaults.standard.set(calendarBridgeEnabled, forKey: "gumimi.calendarBridge")
            if isBootstrapped && calendarBridgeEnabled {
                Task {
                    let ok = calendarBridge.hasCalendarPermission ? true : await calendarBridge.requestAccess()
                    if ok, let r = latestReading {
                        let fc30 = forecastPoints.first(where: { ($0.timestampMs - r.timestampMs) >= 29 * 60_000 })
                        calendarBridge.publishReading(
                            r,
                            forecast30: fc30,
                            treatment: activeTreatment,
                            hint: currentDoseHint,
                            unit: unit,
                            sensor: activeSensor,
                            force: true
                        )
                    }
                }
            }
        }
    }
    @Published public var voiceEnabled: Bool {
        didSet { UserDefaults.standard.set(voiceEnabled, forKey: "gumimi.voiceEnabled") }
    }
    @Published public var voiceIntervalMinutes: Int {
        didSet { UserDefaults.standard.set(voiceIntervalMinutes, forKey: "gumimi.voiceInterval") }
    }
    @Published public var voiceOnlyOutOfRange: Bool {
        didSet { UserDefaults.standard.set(voiceOnlyOutOfRange, forKey: "gumimi.voiceOutOfRange") }
    }
    @Published public var enablePersonalMlForecast: Bool {
        didSet {
            UserDefaults.standard.set(enablePersonalMlForecast, forKey: "gumimi.mlForecast")
            if isBootstrapped { reloadChartWindow() }
        }
    }
    @Published public var sideloadSignedAtMs: Int64 {
        didSet {
            UserDefaults.standard.set(sideloadSignedAtMs, forKey: "gumimi.sideloadSignedAtMs")
            alarmManager.scheduleSideloadExpiryReminders(signedAtDate: Date(timeIntervalSince1970: Double(sideloadSignedAtMs) / 1000.0))
        }
    }
    @Published public var quietWindow: QuietWindowState {
        didSet {
            UserDefaults.standard.set(quietWindow.untilMs, forKey: "gumimi.quietUntilMs")
            UserDefaults.standard.set(quietWindow.breakthroughMinutes, forKey: "gumimi.quietBreakthroughMin")
        }
    }
    @Published public var signalRestoredAlertsEnabled: Bool {
        didSet { UserDefaults.standard.set(signalRestoredAlertsEnabled, forKey: "gumimi.sigRestoredAlert") }
    }
    @Published public var localApiEnabled: Bool {
        didSet {
            UserDefaults.standard.set(localApiEnabled, forKey: "gumimi.localApi")
            if isBootstrapped {
                if localApiEnabled { localApi.start() } else { localApi.stop() }
            }
        }
    }
    @Published public var nightscoutFollowerEnabled: Bool {
        didSet {
            UserDefaults.standard.set(nightscoutFollowerEnabled, forKey: "gumimi.nsFollower")
            if isBootstrapped {
                reconfigureFollowerTimer()
                syncBackgroundKeepAlive()
            }
        }
    }
    @Published public var backgroundKeepAliveEnabled: Bool {
        didSet {
            UserDefaults.standard.set(backgroundKeepAliveEnabled, forKey: "gumimi.bgKeepAlive")
            if isBootstrapped { syncBackgroundKeepAlive() }
        }
    }
    @Published public var liveActivityEnabled: Bool {
        didSet {
            UserDefaults.standard.set(liveActivityEnabled, forKey: "gumimi.liveActivity")
            if isBootstrapped {
                if liveActivityEnabled {
                    syncLiveActivity(allowStartInForeground: true)
                } else {
                    liveActivityManager.endAll()
                }
            }
        }
    }

    @Published public var activeAlarmBanner: TriggeredAlarm?
    @Published public var resetReminderDecision: SibionicsResetPolicy.Decision?
    @Published public var snoozeRemainingSeconds: Int = 0
    @Published public var quietRemainingMinutes: Int = 0
    @Published public var statusBannerMessage: String?

    private var demoTimer: Timer?
    private var followerTimer: Timer?
    private var uiRefreshTimer: Timer?
    private var backfillSettleTimer: Timer?
    private var lastBackfillUiRefreshMs: Int64 = 0
    private var mlTrainingTask: Task<Void, Never>?
    private var backgroundWorkTask: Task<Void, Never>?
    private var lastAdaptiveTrainMs: Int64 = 0
    private var lastForecastSnapshotMs: Int64 = 0
    private var lastManualResetSentMs: Int64 = 0
    private var lastWidgetReloadMs: Int64 = 0
    private var lastWidgetGlucoseMgdl: Double = .nan
    private var lastProcessedEpochIndex: Int = -1
    private var activeLowStartedMs: Int64?
    private var activeCalibrationAnchors: [CalibrationPoint] = []
    private var isBleManuallyPaused = false

    private var isAppInBackground: Bool {
        #if canImport(UIKit)
        return UIApplication.shared.applicationState == .background
        #else
        return false
        #endif
    }

    public var isMonitoringActive: Bool {
        guard !isDemoMode else { return false }
        if nightscoutFollowerEnabled && !nightscoutURL.trimmingCharacters(in: .whitespaces).isEmpty {
            return true
        }
        return activeSensor != nil && !isBleManuallyPaused
    }

    public var shouldRunAudioKeepAlive: Bool {
        guard backgroundKeepAliveEnabled && isMonitoringActive else { return false }
        return true
    }

    public init() {
        self.unit = GlucoseUnit(rawValue: UserDefaults.standard.string(forKey: "gumimi.unit") ?? "") ?? .mmolL
        self.algorithmMode = SibionicsAlgorithmMode(rawValue: UserDefaults.standard.string(forKey: "gumimi.algMode") ?? "") ?? .calibrated
        self.calibrationWeightMode = CalibrationWeightMode(rawValue: UserDefaults.standard.string(forKey: "gumimi.calWeight") ?? "") ?? .fresh
        if let data = UserDefaults.standard.data(forKey: "gumimi.alarms"),
           let decoded = try? JSONDecoder().decode(AlarmSettings.self, from: data) {
            self.alarmSettings = decoded
        } else {
            self.alarmSettings = AlarmSettings()
        }
        self.nightscoutURL = UserDefaults.standard.string(forKey: "gumimi.ns.url") ?? ""
        self.nightscoutSecret = UserDefaults.standard.string(forKey: "gumimi.ns.secret") ?? ""
        let savedIsf = UserDefaults.standard.double(forKey: "gumimi.isf")
        self.isfDisplayPerUnit = savedIsf > 0 ? savedIsf : 2.5
        let savedIcr = UserDefaults.standard.double(forKey: "gumimi.icr")
        self.carbRatioGramsPerUnit = savedIcr > 0 ? savedIcr : 10.0
        let savedTargetMgdl = UserDefaults.standard.double(forKey: "gumimi.doseTargetMgdl")
        self.doseTargetMgdl = savedTargetMgdl > 18.0 ? savedTargetMgdl : (5.8 * 18.0)
        self.correctInRangeHints = UserDefaults.standard.bool(forKey: "gumimi.correctInRange")
        self.macrosEnabledInCalculator = UserDefaults.standard.bool(forKey: "gumimi.macrosEnabled")
        self.calendarBridgeEnabled = (UserDefaults.standard.object(forKey: "gumimi.calendarBridge") as? Bool) ?? true
        self.voiceEnabled = UserDefaults.standard.bool(forKey: "gumimi.voiceEnabled")
        let savedVoiceInt = UserDefaults.standard.integer(forKey: "gumimi.voiceInterval")
        self.voiceIntervalMinutes = savedVoiceInt > 0 ? savedVoiceInt : 15
        self.voiceOnlyOutOfRange = UserDefaults.standard.bool(forKey: "gumimi.voiceOutOfRange")
        if let mlObj = UserDefaults.standard.object(forKey: "gumimi.mlForecast") as? Bool {
            self.enablePersonalMlForecast = mlObj
        } else {
            self.enablePersonalMlForecast = true
        }
        if let encodedModel = UserDefaults.standard.string(forKey: "gumimi.mlModelV1") {
            self.personalMlModel = AdaptiveForecastModel.decodeString(encodedModel)
        }

        let savedSign = (UserDefaults.standard.object(forKey: "gumimi.sideloadSignedAtMs") as? NSNumber)?.int64Value
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        self.sideloadSignedAtMs = savedSign ?? nowMs
        if savedSign == nil {
            UserDefaults.standard.set(nowMs, forKey: "gumimi.sideloadSignedAtMs")
        }

        let quietUntil = (UserDefaults.standard.object(forKey: "gumimi.quietUntilMs") as? NSNumber)?.int64Value ?? 0
        let quietBt = UserDefaults.standard.integer(forKey: "gumimi.quietBreakthroughMin")
        self.quietWindow = QuietWindowState(untilMs: quietUntil, breakthroughMinutes: quietBt > 0 ? quietBt : 10)
        self.signalRestoredAlertsEnabled = (UserDefaults.standard.object(forKey: "gumimi.sigRestoredAlert") as? Bool) ?? true
        self.localApiEnabled = (UserDefaults.standard.object(forKey: "gumimi.localApi") as? Bool) ?? true
        let initialFollowerEnabled = UserDefaults.standard.bool(forKey: "gumimi.nsFollower")
        self.nightscoutFollowerEnabled = initialFollowerEnabled
        self.liveActivityEnabled = (UserDefaults.standard.object(forKey: "gumimi.liveActivity") as? Bool) ?? true

        self.bundledFoods = FoodCatalog.loadBundledStaples()
        self.customFoods = store.fetchCustomFoods()

        store.purgeAllDemoData()
        let existing = store.loadActiveSensor()
        self.isDemoMode = false
        UserDefaults.standard.set(false, forKey: "gumimi.demoMode")

        if let snoozeData = UserDefaults.standard.data(forKey: "gumimi.alarmSnoozesV1"),
           let savedSnoozes = try? JSONDecoder().decode([String: Int64].self, from: snoozeData) {
            alarmEvaluator.restoreSnoozes(savedSnoozes, nowMs: nowMs)
        }

        // Native CoreBluetooth (bluetooth-central) wakes V120 sensors every 60s and allows
        // iOS Live Activity updates on the Lock Screen; continuous silent audio blocks sessionkitd updates.
        let savedBgKeepAlive = UserDefaults.standard.object(forKey: "gumimi.bgKeepAlive") as? Bool
        var resolvedBgKeepAlive = savedBgKeepAlive ?? false
        if !UserDefaults.standard.bool(forKey: "gumimi.bgKeepAliveMigratedV314") {
            UserDefaults.standard.set(true, forKey: "gumimi.bgKeepAliveMigratedV314")
            if !initialFollowerEnabled && existing?.variant.prefersChineseProtocol != true {
                resolvedBgKeepAlive = false
                UserDefaults.standard.set(false, forKey: "gumimi.bgKeepAlive")
            }
        }
        self.backgroundKeepAliveEnabled = resolvedBgKeepAlive

        wireBleCallbacks()
        wireNotificationActions()
        alarmManager.onDiagnosticLog = { [weak self] msg in
            self?.bleManager.appendExternalLog(msg)
        }
        liveActivityManager.onDiagnosticLog = { [weak self] msg in
            self?.bleManager.appendExternalLog(msg)
        }
        voiceService.onSpeechFinished = { [weak self] in
            self?.alarmManager.restoreOrDeactivateAudioSession()
        }
        bleManager.onBackgroundBurstWillEnd = { [weak self] in
            guard let self else { return }
            if self.isAppInBackground && (!self.shouldRunAudioKeepAlive || !self.alarmManager.isKeepAlivePlaying) {
                self.localApi.pauseForSuspension()
            }
        }
        alarmManager.requestPermissions()
        alarmManager.scheduleSideloadExpiryReminders(signedAtDate: Date(timeIntervalSince1970: Double(sideloadSignedAtMs) / 1000.0))

        if localApiEnabled && (!isAppInBackground || shouldRunAudioKeepAlive) {
            localApi.start()
        }
        if calendarBridgeEnabled && !calendarBridge.hasCalendarPermission && !isAppInBackground {
            Task { _ = await calendarBridge.requestAccess() }
        }

        if nightscoutFollowerEnabled && !nightscoutURL.isEmpty {
            reconfigureFollowerTimer()
        } else if let sensor = existing {
            activateLoadedSensor(sensor)
        } else {
            bleManager.disconnect()
        }

        isBootstrapped = true
        syncBackgroundKeepAlive()
        refreshTick()
        if !isAppInBackground || shouldRunAudioKeepAlive {
            startUiRefreshTimerIfNeeded()
        }
    }

    private func wireNotificationActions() {
        alarmManager.onSnoozeAction = { [weak self] in
            guard let self else { return }
            self.snoozeActiveAlarms()
            self.store.checkpointForBackground()
        }
        alarmManager.onQuickCarbsAction = { [weak self] in
            guard let self else { return }
            self.addJournalEntry(
                carbsGrams: 15.0,
                carbSpeed: .fast,
                insulinUnits: nil,
                insulinProfile: .rapidNovoHumalog,
                fingerstickDisplayValue: nil,
                calibrateWithFingerstick: false,
                note: "Быстрые углеводы с экрана блокировки",
                atDate: Date()
            )
            if self.liveActivityEnabled, let reading = self.latestReading, let sensor = self.activeSensor {
                let calc = self.computeLightweightForecast(anchorMs: reading.timestampMs)
                let fc30 = calc.forecast.first(where: { ($0.timestampMs - reading.timestampMs) >= 29 * 60_000 })
                await self.liveActivityManager.updateOrStartAsync(
                    reading: reading,
                    forecast30: fc30,
                    treatment: calc.treatment,
                    unit: self.unit,
                    lowMgdl: self.alarmSettings.lowMgdl,
                    highMgdl: self.alarmSettings.highMgdl,
                    sensorName: sensor.displayName,
                    recentReadings: calc.recent,
                    allowStartInForeground: false
                )
            }
            self.store.checkpointForBackground()
        }
    }

    private func wireBleCallbacks() {
        bleManager.onPeripheralBound = { [weak self] uuid, bleName, candMac in
            guard let self, var s = self.activeSensor else { return }
            s.blePeripheralUUID = uuid.uuidString
            if let bn = bleName, !bn.isEmpty, s.bleName.isEmpty { s.bleName = bn }
            if let cm = candMac, s.macAddress.isEmpty { s.macAddress = cm }
            self.activeSensor = s
            self.store.upsertSensor(s)
        }
        bleManager.onResetConfirmedBySensor = { [weak self] in
            guard let self else { return }
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            // Ignore echo confirmation right after triggerManualSensorReset already opened the new epoch
            if (nowMs - self.lastManualResetSentMs) < 30_000 {
                return
            }
            self.handleEpochTransition(explicitReset: true)
        }
        bleManager.onSamplesReceived = { [weak self] samples in
            self?.ingestBleSamples(samples)
        }
    }

    // MARK: - Sensor Activation & Setup

    public func pairNewSensor(
        variant: SibionicsVariant,
        probeQrOrCode: String,
        transmitterQrOrBleName: String,
        macAddress: String,
        blePeripheralUUID: UUID?
    ) {
        stopDemoTimer()
        followerTimer?.invalidate()
        followerTimer = nil
        backfillSettleTimer?.invalidate()
        backfillSettleTimer = nil
        nightscoutFollowerEnabled = false
        isDemoMode = false
        store.purgeAllDemoData()
        bleManager.disconnect()
        latestReading = nil
        chartReadings = []
        let identity = SibionicsQrDecoder.buildIdentity(
            probeQrOrCode: probeQrOrCode,
            transmitterQrOrBleName: transmitterQrOrBleName,
            variant: variant
        )
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        // Always assign a distinct sensorId across BOTH sensors and historical readings
        // (even after unbind with preserved history) so previous needles' readings & snapshots are never overwritten.
        var resolvedSensorId = identity.sensorId
        let existingIds = store.allKnownSensorIds()
        if existingIds.contains(resolvedSensorId) {
            resolvedSensorId = "\(identity.sensorId)#\(nowMs / 1000)"
        }
        store.deleteSnapshot(sensorId: resolvedSensorId, epoch: 0)
        alarmEvaluator.resetTransientState()
        activeLowStartedMs = nil

        let cleanMac = SibionicsProtocol.normalizeMacAddress(macAddress) ?? ""
        let sensor = SensorRecord(
            sensorId: resolvedSensorId,
            variant: variant,
            displayName: identity.displayName,
            bleName: identity.bleName,
            blePeripheralUUID: blePeripheralUUID?.uuidString ?? "",
            macAddress: cleanMac,
            shortCode: identity.shortCode,
            probeCode: identity.probeCode,
            sensitivity: identity.sensitivity,
            calibrationOffsetMmol: 0.0,
            firstStartedMs: nowMs,
            epochStartedMs: nowMs,
            sessionEpoch: 0,
            lastIndex: 0,
            autoResetDays: variant == .sibionics2 ? SibionicsResetPolicy.enabledDays : SibionicsResetPolicy.disabledDays,
            isActive: true
        )
        store.upsertSensor(sensor, deactivateOthers: true)
        activateLoadedSensor(sensor)
        statusBannerMessage = "Запущен новый сенсор (\(identity.sensitivitySourceRu)). История прошлых игл сохранена."
    }

    public func updateSensorMacAddress(_ mac: String) {
        guard var s = activeSensor else { return }
        s.macAddress = SibionicsProtocol.normalizeMacAddress(mac) ?? mac.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        activeSensor = s
        store.upsertSensor(s)
        if !isDemoMode {
            let nextCursor = lastProcessedEpochIndex >= 0
                ? (lastProcessedEpochIndex + 1)
                : (s.lastIndex > 0 ? s.lastIndex + 1 : 0)
            bleManager.connect(to: s, cursorIndex: nextCursor)
        }
    }

    public func updateAutoReset(enabled: Bool, days: Int? = nil) {
        guard var s = activeSensor else { return }
        let savedPref = UserDefaults.standard.integer(forKey: "gumimi.autoResetDaysPref")
        let fallbackDays = savedPref > 0 ? savedPref : (s.variant == .sibionics2 ? 22 : 14)
        let currentOrPref = SibionicsResetPolicy.isEnabled(days: s.autoResetDays) ? s.autoResetDays : fallbackDays
        let chosenDays = min(max(days ?? currentOrPref, 1), 22)
        if enabled {
            UserDefaults.standard.set(chosenDays, forKey: "gumimi.autoResetDaysPref")
            s.autoResetDays = chosenDays
        } else {
            s.autoResetDays = SibionicsResetPolicy.disabledDays
        }
        activeSensor = s
        store.upsertSensor(s)
        evaluateResetStatus()
    }

    public func disconnectSensorBluetooth() {
        isBleManuallyPaused = true
        backfillSettleTimer?.invalidate()
        backfillSettleTimer = nil
        bleManager.disconnect()
        alarmManager.rescheduleSignalLossDeadManSwitch(
            enabled: false,
            timeoutMinutes: alarmSettings.signalLossMinutes,
            silent: true
        )
        syncBackgroundKeepAlive()
        statusBannerMessage = "Bluetooth отключён — трансмиттер свободен для другого телефона."
    }

    public func reconnectActiveSensorBluetooth() {
        guard let s = activeSensor else { return }
        isBleManuallyPaused = false
        let nextCursor = lastProcessedEpochIndex >= 0 ? (lastProcessedEpochIndex + 1) : (s.lastIndex > 0 ? s.lastIndex + 1 : 0)
        bleManager.connect(to: s, cursorIndex: nextCursor)
        syncBackgroundKeepAlive()
        statusBannerMessage = "Подключение к \(s.displayName) возобновлено."
    }

    public func unbindActiveSensor(deleteReadings: Bool) {
        guard let s = activeSensor else { return }
        isBleManuallyPaused = false
        backfillSettleTimer?.invalidate()
        backfillSettleTimer = nil
        bleManager.disconnect()
        alarmManager.rescheduleSignalLossDeadManSwitch(
            enabled: false,
            timeoutMinutes: alarmSettings.signalLossMinutes,
            silent: true
        )
        if deleteReadings {
            store.deleteSensor(sensorId: s.sensorId)
            latestReading = nil
            chartReadings = []
            forecastPoints = []
            personalMlForecastPoints = []
        } else {
            store.deleteSensorRecordOnly(sensorId: s.sensorId)
        }
        activeSensor = nil
        resetReminderDecision = nil
        activeCalibrationAnchors.removeAll()
        reloadChartWindow()
        syncBackgroundKeepAlive()
        liveActivityManager.endAll()
        statusBannerMessage = deleteReadings
            ? "Датчик \(s.displayName) и его показания удалены, Bluetooth отвязан."
            : "Датчик \(s.displayName) отвязан от Bluetooth (история сохранена)."
    }

    private func activateLoadedSensor(_ sensor: SensorRecord) {
        isBleManuallyPaused = false
        activeSensor = sensor
        activeCalibrationAnchors.removeAll()
        // Always force-reset C99 engine before restoring this specific sensor's snapshot
        // so switching to a new needle with identical sensitivity never inherits stale filter state.
        algorithmBridge.configure(variant: sensor.variant, sensitivity: sensor.sensitivity, forceReset: true)
        algorithmBridge.calibrationOffsetMmol = sensor.calibrationOffsetMmol
        adaptiveFilter.reset()
        lastProcessedEpochIndex = store.maxMinuteIndex(sensorId: sensor.sensorId, sessionEpoch: sensor.sessionEpoch) ?? -1
        if let snap = store.loadSnapshot(sensorId: sensor.sensorId, epoch: sensor.sessionEpoch) {
            algorithmBridge.restoreData(snap)
        }
        if let ownLatest = store.fetchLatestReading(sensorId: sensor.sensorId) {
            latestReading = ownLatest
            signalRestoredState.seed(sensorId: sensor.sensorId, lastReadingMs: ownLatest.timestampMs)
        } else {
            latestReading = nil
            signalRestoredState.seed(sensorId: sensor.sensorId, lastReadingMs: 0)
        }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let hasCalibrations = store.fetchJournalEntries(
            fromMs: max(0, sensor.epochStartedMs),
            toMs: nowMs + 3_600_000
        ).contains { $0.isCalibration && ($0.fingerstickMgdl ?? 0) > 18.0 }
        if hasCalibrations {
            rebuildActiveEpochHistory()
        } else if !isAppInBackground {
            reloadChartWindow()
        }
        if !isDemoMode {
            let nextCursor = lastProcessedEpochIndex >= 0
                ? (lastProcessedEpochIndex + 1)
                : (sensor.lastIndex > 0 ? sensor.lastIndex + 1 : 0)
            bleManager.connect(to: sensor, cursorIndex: nextCursor)
        }
        syncBackgroundKeepAlive()
    }

    // MARK: - BLE Sample Processing & 4+ Week Reset Epoch Transition

    private func ingestBleSamples(_ samples: [BlePacketSample]) {
        if shouldRunAudioKeepAlive {
            alarmManager.ensureKeepAliveRunning()
        }
        guard var sensor = activeSensor, !samples.isEmpty else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        let sessionSamples = samples.map {
            SibionicsSessionPolicy.SessionSample(index: $0.index, eventMs: $0.eventTimeMs, live: $0.isLive)
        }
        if let restartedStart = SibionicsSessionPolicy.restartedSessionStartMs(
            samples: sessionSamples,
            knownStartMs: sensor.epochStartedMs,
            knownCursor: max(lastProcessedEpochIndex, sensor.lastIndex) + 1,
            lastSeenMs: latestReading?.timestampMs ?? sensor.epochStartedMs,
            isRehydrating: false,
            nowMs: nowMs
        ) {
            sensor.sessionEpoch += 1
            sensor.epochStartedMs = restartedStart
            sensor.lastIndex = 0
            sensor.calibrationOffsetMmol = 0.0
            lastProcessedEpochIndex = -1
            activeSensor = sensor
            activeCalibrationAnchors.removeAll()
            alarmEvaluator.resetTransientState()
            store.deleteSnapshot(sensorId: sensor.sensorId, epoch: sensor.sessionEpoch)
            algorithmBridge.calibrationOffsetMmol = 0.0
            algorithmBridge.resetForNewEpoch()
            adaptiveFilter.reset()
            store.upsertSensor(sensor)
        }

        let sorted = samples
            .filter { $0.rawMmol.isFinite && $0.rawMmol > 0.1 }
            .sorted { $0.index < $1.index }
        let minProcessed = max(lastProcessedEpochIndex, sensor.lastIndex > 0 ? sensor.lastIndex : -1)
        let freshSamples = sorted.filter { $0.index > minProcessed }
        guard !freshSamples.isEmpty else {
            return
        }
        if sensor.sessionEpoch == 0 && lastProcessedEpochIndex < 0,
           let firstTimed = freshSamples.first(where: { $0.index >= 0 && $0.eventTimeMs >= 946_684_800_000 }) {
            let impliedStart = SibionicsSessionPolicy.impliedStartMs(index: firstTimed.index, eventMs: firstTimed.eventTimeMs)
            let earliestAllowedMs = nowMs - 30 * 86_400_000
            if impliedStart >= max(946_684_800_000, earliestAllowedMs)
                && impliedStart <= nowMs + 300_000
                && impliedStart < sensor.epochStartedMs - 60_000 {
                sensor.epochStartedMs = impliedStart
                if impliedStart < sensor.firstStartedMs {
                    sensor.firstStartedMs = impliedStart
                }
            }
        }

        let calAnchors = activeCalibrationAnchors
        var processed: [GlucoseReading] = []
        let firstSampleTs = freshSamples.first.map { $0.eventTimeMs > 0 ? $0.eventTimeMs : nowMs } ?? nowMs
        var recentRateWindow: [(timestampMs: Int64, glucoseMgdl: Double)] = store
            .fetchReadings(fromMs: firstSampleTs - 16 * 60_000, toMs: firstSampleTs)
            .filter { $0.sensorId == sensor.sensorId && $0.sessionEpoch == sensor.sessionEpoch }
            .suffix(15)
            .map { ($0.timestampMs, $0.glucoseMgdl) }
        if recentRateWindow.isEmpty, let prev = latestReading,
           prev.sensorId == sensor.sensorId && prev.sessionEpoch == sensor.sessionEpoch {
            recentRateWindow.append((prev.timestampMs, prev.glucoseMgdl))
        }
        let hadOutOfOrderBackfill = lastProcessedEpochIndex >= 0
            && (freshSamples.first.map { $0.index <= lastProcessedEpochIndex } ?? false)
        let hasLiveSample = freshSamples.contains(where: \.isLive)

        for sample in freshSamples {
            let sampleTs = sample.eventTimeMs > 0 ? sample.eventTimeMs : nowMs
            let mode: SibionicsAlgorithmFeedMode = sample.isLive ? .live : .replay
            let stockMmol = algorithmBridge.processMinuteSample(
                rawMmol: sample.rawMmol,
                temperatureC: sample.temperatureC,
                index: sample.index,
                mode: mode,
                applyUserCalibration: false
            )

            var outputMmol = stockMmol
            var lowerMgdl: Double?
            var upperMgdl: Double?

            if algorithmMode == .adaptiveSmooth {
                let obs = algorithmBridge.latestSensorObservation()
                let obsMmol = (obs?.calibratedMmol ?? 0) > 1.0 && (obs?.calibratedMmol ?? 0) < 40.0 ? obs!.calibratedMmol : stockMmol
                let filt = adaptiveFilter.update(
                    observationMmol: obsMmol,
                    minuteIndex: sample.index,
                    temperatureC: sample.temperatureC,
                    impedance: sample.impedance,
                    qualityFlags: obs?.qualityFlags ?? 0
                )
                outputMmol = filt.mmol
                lowerMgdl = filt.lowerMmol * GlucoseUnit.mgdlPerMmol
                upperMgdl = filt.upperMmol * GlucoseUnit.mgdlPerMmol
            }

            if algorithmMode != .stockExact {
                if !calAnchors.isEmpty {
                    let comp = CalibrationMath.saneWeightedOls(
                        targetSensorMmol: outputMmol,
                        targetTimestampMs: sampleTs,
                        points: calAnchors,
                        weightMode: calibrationWeightMode
                    )
                    outputMmol = comp.predictionMmol
                    if let l = lowerMgdl { lowerMgdl = max(18.0, l + comp.offsetMmol * GlucoseUnit.mgdlPerMmol) }
                    if let u = upperMgdl { upperMgdl = min(720.0, u + comp.offsetMmol * GlucoseUnit.mgdlPerMmol) }
                } else {
                    outputMmol = min(max(outputMmol + sensor.calibrationOffsetMmol, 1.0), 40.0)
                    if let l = lowerMgdl { lowerMgdl = max(18.0, l + sensor.calibrationOffsetMmol * GlucoseUnit.mgdlPerMmol) }
                    if let u = upperMgdl { upperMgdl = min(720.0, u + sensor.calibrationOffsetMmol * GlucoseUnit.mgdlPerMmol) }
                }
            }

            let mgdl = (outputMmol * GlucoseUnit.mgdlPerMmol * 10.0).rounded() / 10.0
            let hasPriorWindow = recentRateWindow.contains { $0.timestampMs < sampleTs && (sampleTs - $0.timestampMs) <= 15 * 60_000 }
            let rate = TrendArrow.smoothedRateMgdlPerMin(
                currentMgdl: mgdl,
                currentTimestampMs: sampleTs,
                recentPoints: recentRateWindow
            )
            let trend = hasPriorWindow
                ? TrendArrow.fromRate(mgdlPerMin: rate)
                : (sample.trend == .notDetermined ? .notDetermined : sample.trend)

            let rec = GlucoseReading(
                sensorId: sensor.sensorId,
                sessionEpoch: sensor.sessionEpoch,
                minuteIndex: sample.index,
                timestampMs: sampleTs,
                glucoseMgdl: mgdl,
                rawMgdl: sample.rawMmol * GlucoseUnit.mgdlPerMmol,
                temperatureC: sample.temperatureC,
                impedance: sample.impedance,
                lowerUncertaintyMgdl: lowerMgdl,
                upperUncertaintyMgdl: upperMgdl,
                trend: trend,
                rateMgdlPerMin: rate,
                isBackfill: !sample.isLive
            )
            recentRateWindow.append((sampleTs, mgdl))
            if recentRateWindow.count > 16 {
                recentRateWindow.removeFirst(recentRateWindow.count - 16)
            }
            processed.append(rec)
            lastProcessedEpochIndex = max(lastProcessedEpochIndex, sample.index)
            sensor.lastIndex = max(sensor.lastIndex, sample.index)
        }

        store.saveReadings(processed)
        if hadOutOfOrderBackfill && hasLiveSample {
            backfillSettleTimer?.invalidate()
            backfillSettleTimer = nil
            activeSensor = sensor
            rebuildActiveEpochHistory()
            sensor = activeSensor ?? sensor
        } else if !hasLiveSample {
            store.upsertSensor(sensor)
            activeSensor = sensor
            if let newest = processed.last {
                latestReading = newest
            }
            if (nowMs - lastBackfillUiRefreshMs) >= 2_000 {
                lastBackfillUiRefreshMs = nowMs
                if let snap = algorithmBridge.snapshotData() {
                    store.saveSnapshot(snap, sensorId: sensor.sensorId, epoch: sensor.sessionEpoch)
                }
                if let newest = processed.last, !isAppInBackground {
                    reloadChartWindow(endDate: Date(timeIntervalSince1970: Double(newest.timestampMs) / 1000.0))
                }
                evaluateResetStatus()
            }
            backfillSettleTimer?.invalidate()
            backfillSettleTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let currentSensor = self.activeSensor else { return }
                    if let snap = self.algorithmBridge.snapshotData() {
                        self.store.saveSnapshot(snap, sensorId: currentSensor.sensorId, epoch: currentSensor.sessionEpoch)
                    }
                    if !self.isAppInBackground {
                        self.reloadChartWindow()
                    } else if let latest = self.latestReading {
                        self.updateBackgroundLightweightOutputs(reading: latest, sensor: currentSensor, urgentReload: false)
                    }
                    self.evaluateResetStatus()
                }
            }
        } else {
            backfillSettleTimer?.invalidate()
            backfillSettleTimer = nil
            if let snap = algorithmBridge.snapshotData() {
                store.saveSnapshot(snap, sensorId: sensor.sensorId, epoch: sensor.sessionEpoch)
            }
            store.upsertSensor(sensor)
            activeSensor = sensor
        }
        bleManager.updateCursor(max(lastProcessedEpochIndex, sensor.lastIndex) + 1)

        if hasLiveSample, let newest = processed.last {
            let refreshed = latestReading?.id == newest.id ? (latestReading ?? newest) : newest
            handleNewLatestReading(refreshed, sensor: sensor, suppressAlerts: newest.isBackfill)
        }
    }

    public func rebuildActiveEpochHistory() {
        guard var sensor = activeSensor else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let epochRows = store.fetchEpochReadings(sensorId: sensor.sensorId, sessionEpoch: sensor.sessionEpoch)
        guard !epochRows.isEmpty else {
            if !isAppInBackground { reloadChartWindow() }
            return
        }
        // Only apply calibrations logged at or after this epoch/needle started so previous-needle
        // fingersticks never contaminate a newly inserted needle.
        let calEntries = store.fetchJournalEntries(
            fromMs: max(0, sensor.epochStartedMs),
            toMs: nowMs + 3_600_000
        )
        let rebuilt = SibionicsSampleRebuilder.rebuildEpoch(
            sensor: sensor,
            epochReadings: epochRows,
            journalCalibrations: calEntries,
            algorithmMode: algorithmMode,
            weightMode: calibrationWeightMode
        )
        activeCalibrationAnchors = rebuilt.calibrationAnchors
        if !rebuilt.readings.isEmpty {
            store.saveReadings(rebuilt.readings)
            sensor.calibrationOffsetMmol = rebuilt.latestCalibrationOffsetMmol
            algorithmBridge.calibrationOffsetMmol = rebuilt.latestCalibrationOffsetMmol
            if let snap = rebuilt.snapshotData {
                store.saveSnapshot(snap, sensorId: sensor.sensorId, epoch: sensor.sessionEpoch)
                _ = algorithmBridge.restoreData(snap)
            }
            activeSensor = sensor
            store.upsertSensor(sensor)
        }
        reloadChartWindow()
    }

    public func triggerManualSensorReset() {
        guard activeSensor != nil else { return }
        if isDemoMode {
            handleEpochTransition(explicitReset: true)
            statusBannerMessage = "Демо-сброс выполнен: запущен новый 22-дневный цикл, вся история сохранена!"
            return
        }
        if bleManager.sendResetCommand() {
            lastManualResetSentMs = Int64(Date().timeIntervalSince1970 * 1000)
            handleEpochTransition(explicitReset: true)
            statusBannerMessage = "Команда сброса отправлена датчику! Начинается новый цикл ношения."
        } else {
            statusBannerMessage = "Не удалось отправить сброс: дождитесь подключения к датчику."
        }
    }

    public func postponeResetReminder() {
        guard var s = activeSensor else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        s.postponedUntilMs = nowMs + SibionicsResetPolicy.postponeMs
        activeSensor = s
        store.upsertSensor(s)
        resetReminderDecision = nil
    }

    private func handleEpochTransition(explicitReset: Bool) {
        guard var s = activeSensor else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        s.sessionEpoch += 1
        s.epochStartedMs = nowMs
        s.lastIndex = 0
        s.calibrationOffsetMmol = 0.0
        s.postponedUntilMs = 0
        s.lastReminderMs = 0
        lastProcessedEpochIndex = -1
        activeSensor = s
        activeCalibrationAnchors.removeAll()
        alarmEvaluator.resetTransientState()
        store.deleteSnapshot(sensorId: s.sensorId, epoch: s.sessionEpoch)
        algorithmBridge.calibrationOffsetMmol = 0.0
        algorithmBridge.resetForNewEpoch()
        adaptiveFilter.reset()
        store.upsertSensor(s)
        if !isDemoMode {
            bleManager.updateCursor(0)
        }
        resetReminderDecision = nil
        if explicitReset && !isAppInBackground {
            reloadChartWindow()
        }
    }

    // MARK: - Demo Simulator Controls

    public func startDemoMode() {
        bleManager.disconnect()
        followerTimer?.invalidate()
        followerTimer = nil
        nightscoutFollowerEnabled = false
        isDemoMode = true
        stopDemoTimer()
        activeCalibrationAnchors.removeAll()

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let demoId = "DEMO:SIBI:P225"
        store.clearDemoReadings(prefix: "DEMO:")
        let seeded = simulator.seedInitialDemoHistory(sensorId: demoId, nowMs: nowMs)
        store.upsertSensor(seeded.sensor, deactivateOthers: true)
        store.saveReadings(seeded.readings)
        for j in seeded.journal { store.upsertJournalEntry(j) }

        activeSensor = seeded.sensor
        algorithmBridge.configure(variant: .sibionics2, sensitivity: 1.20)
        adaptiveFilter.reset()
        reloadChartWindow()
        if let last = seeded.readings.last {
            handleNewLatestReading(last, sensor: seeded.sensor, suppressAlerts: true)
        }

        demoTimer = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.stepDemoMinute(minutesAhead: 1)
            }
        }
    }

    public func generateExtendedDemoHistoryAndTrainMl() {
        guard isDemoMode, var sensor = activeSensor else { return }
        let nowMs = max(Int64(Date().timeIntervalSince1970 * 1000), latestReading?.timestampMs ?? 0)
        let totalMinutes = 5 * 24 * 60 + 12 * 60 // 5.5 days
        let denseStartMinute = totalMinutes - 24 * 60
        let startMs = nowMs - Int64(totalMinutes) * 60_000

        store.clearDemoReadings(prefix: "DEMO:")
        var historical: [GlucoseReading] = []
        historical.reserveCapacity(denseStartMinute / 5 + 1445)

        var prevMgdl = 112.0
        var minuteCursor = 1
        while minuteCursor <= totalMinutes {
            let step = minuteCursor < denseStartMinute ? 5 : 1
            let phaseMin = Double(minuteCursor)
            let waveMmol = 6.3 + 2.0 * sin(phaseMin * 0.017) + 1.0 * cos(phaseMin * 0.043) + 0.55 * sin(phaseMin * 0.0044)
            let clampedMmol = min(max(waveMmol, 3.6), 14.5)
            let mgdl = (clampedMmol * GlucoseUnit.mgdlPerMmol * 10.0).rounded() / 10.0
            let rate = (mgdl - prevMgdl) / Double(step)
            prevMgdl = mgdl
            historical.append(
                GlucoseReading(
                    sensorId: sensor.sensorId,
                    sessionEpoch: sensor.sessionEpoch,
                    minuteIndex: minuteCursor,
                    timestampMs: startMs + Int64(minuteCursor) * 60_000,
                    glucoseMgdl: mgdl,
                    rawMgdl: clampedMmol * GlucoseUnit.mgdlPerMmol,
                    temperatureC: 33.4 + 0.25 * sin(phaseMin * 0.02),
                    trend: TrendArrow.fromRate(mgdlPerMin: rate),
                    rateMgdlPerMin: rate,
                    isBackfill: minuteCursor < totalMinutes
                )
            )
            minuteCursor += step
        }
        sensor.lastIndex = historical.last?.minuteIndex ?? totalMinutes
        store.saveReadings(historical)
        store.upsertSensor(sensor)
        activeSensor = sensor
        rebuildActiveEpochHistory()

        // Seed synthetic forecast snapshots over the penultimate 24h so Accuracy Tracker shows live stats right away
        var sampleSnaps: [RecordedForecastSnapshot] = []
        let dense = Array(historical.suffix(1440))
        for offset in stride(from: 60, to: max(60, dense.count - 70), by: 15) {
            let sub = Array(dense[max(0, offset - 60)...offset])
            guard let orig = sub.last else { continue }
            let fc = GlucoseForecastEngine.simulate(readings: sub, journal: [], nowMs: orig.timestampMs, horizonMinutes: 60, stepMinutes: 15, ignoreStaleGate: true)
            let s15 = fc.first(where: { $0.timestampMs >= orig.timestampMs + 14 * 60_000 })?.valueMgdl
            let s30 = fc.first(where: { $0.timestampMs >= orig.timestampMs + 29 * 60_000 })?.valueMgdl
            let s60 = fc.first(where: { $0.timestampMs >= orig.timestampMs + 59 * 60_000 })?.valueMgdl
            sampleSnaps.append(
                RecordedForecastSnapshot(
                    originTimestampMs: orig.timestampMs,
                    sensorId: sensor.sensorId,
                    originMgdl: orig.glucoseMgdl,
                    std15Mgdl: s15,
                    std30Mgdl: s30,
                    std60Mgdl: s60
                )
            )
        }
        store.saveForecastSnapshots(sampleSnaps)
        recomputeAccuracySummary()
        retrainPersonalForecastIfNeeded(force: true)
        statusBannerMessage = "Добавлено 5,5 дней демо-данных; ИИ-модель и метрики точности готовы!"
    }

    public func switchToLiveBleMode() {
        stopDemoTimer()
        followerTimer?.invalidate()
        followerTimer = nil
        nightscoutFollowerEnabled = false
        isDemoMode = false
        store.purgeAllDemoData()
        latestReading = nil
        chartReadings = []
        if let real = store.loadAllSensors().first(where: { !$0.sensorId.hasPrefix("DEMO:") && $0.sensorId != "NS:FOLLOWER" }) {
            var copy = real
            copy.isActive = true
            store.upsertSensor(copy, deactivateOthers: true)
            activateLoadedSensor(copy)
        } else {
            activeSensor = nil
            latestReading = nil
            reloadChartWindow()
        }
    }

    public func stepDemoMinute(minutesAhead: Int = 1) {
        guard isDemoMode, var sensor = activeSensor else { return }
        let baseNow = max(Int64(Date().timeIntervalSince1970 * 1000), (latestReading?.timestampMs ?? 0) + 60_000)
        var lastGenerated: GlucoseReading?
        for step in 0..<max(1, minutesAhead) {
            let ts = baseNow + Int64(step) * 60_000
            let nextR = simulator.nextSample(
                bridge: algorithmBridge,
                sensor: sensor,
                timestampMs: ts,
                prevMgdl: lastGenerated?.glucoseMgdl ?? latestReading?.glucoseMgdl
            )
            sensor.lastIndex = nextR.minuteIndex
            store.saveReadings([nextR])
            lastGenerated = nextR
        }
        activeSensor = sensor
        store.upsertSensor(sensor)
        if let newest = lastGenerated {
            handleNewLatestReading(newest, sensor: sensor)
        }
    }

    public func simulateDemoHypo() {
        simulator.triggerHypoNextTicks()
        stepDemoMinute(minutesAhead: 1)
    }

    private func stopDemoTimer() {
        demoTimer?.invalidate()
        demoTimer = nil
    }

    // MARK: - Journal & Calibration

    public func addJournalEntry(
        carbsGrams: Double?,
        proteinGrams: Double? = nil,
        fatGrams: Double? = nil,
        carbSpeed: CarbSpeed,
        insulinUnits: Double?,
        insulinProfile: InsulinProfile,
        fingerstickDisplayValue: Double?,
        calibrateWithFingerstick: Bool,
        note: String,
        atDate: Date = Date()
    ) {
        let fgMgdl = fingerstickDisplayValue.map { unit.fromDisplay($0) }
        let entry = JournalEntry(
            timestampMs: Int64(atDate.timeIntervalSince1970 * 1000),
            carbsGrams: (carbsGrams ?? 0) > 0 ? carbsGrams : nil,
            proteinGrams: (proteinGrams ?? 0) > 0 ? proteinGrams : nil,
            fatGrams: (fatGrams ?? 0) > 0 ? fatGrams : nil,
            carbSpeed: carbSpeed,
            insulinUnits: (insulinUnits ?? 0) > 0 ? insulinUnits : nil,
            insulinProfile: insulinProfile,
            fingerstickMgdl: (fgMgdl ?? 0) > 10 ? fgMgdl : nil,
            isCalibration: calibrateWithFingerstick && (fgMgdl ?? 0) > 10,
            note: note
        )
        store.upsertJournalEntry(entry)

        if entry.isCalibration, algorithmMode != .stockExact {
            rebuildActiveEpochHistory()
        } else {
            reloadChartWindow()
        }
    }

    public func deleteJournalEntry(id: UUID) {
        store.deleteJournalEntry(id: id)
        rebuildActiveEpochHistory()
    }

    // MARK: - Chart Window, Pan, Foods, History Import, Quiet Window & Alarms

    public func setChartPreset(hours: Double) {
        selectedRangePresetHours = hours
        chartWindowHours = hours
        chartPanOffsetHours = 0.0
        reloadChartWindow()
    }

    public func panChart(byHours delta: Double) {
        chartPanOffsetHours = min(0.0, max(-720.0, chartPanOffsetHours + delta))
        reloadChartWindow()
    }

    public func resetChartPan() {
        chartPanOffsetHours = 0.0
        reloadChartWindow()
    }

    public func reloadChartWindow(endDate: Date? = nil) {
        let liveAnchorMs = endDate.map { Int64($0.timeIntervalSince1970 * 1000) }
            ?? max(Int64(Date().timeIntervalSince1970 * 1000), latestReading?.timestampMs ?? 0)
        if let active = activeSensor {
            latestReading = store.fetchLatestReading(sensorId: active.sensorId)
        } else if let tail = store.fetchReadings(fromMs: liveAnchorMs - 4 * 3_600_000, toMs: liveAnchorMs + 60_000).last {
            latestReading = tail
        }
        let viewEndMs = liveAnchorMs + Int64(chartPanOffsetHours * 3_600_000)
        let fromMs = viewEndMs - Int64(chartWindowHours * 3_600_000)
        chartReadings = store.fetchReadings(fromMs: fromMs, toMs: viewEndMs + 60_000, maxRenderPoints: 380)
        chartJournal = store.fetchJournalEntries(fromMs: fromMs - 4 * 3_600_000, toMs: liveAnchorMs + 60_000)
        recomputeForecastAndTreatment(nowMs: liveAnchorMs)
    }

    public func addCustomFood(nameRu: String, carbs100: Double, protein100: Double, fat100: Double, kcal100: Double) {
        let trimmed = nameRu.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, carbs100 >= 0 else { return }
        let key = "custom:\(UUID().uuidString.prefix(8))"
        let item = FoodItem(
            key: key,
            nameRu: trimmed,
            carbsPer100g: carbs100,
            proteinPer100g: max(0, protein100),
            fatPer100g: max(0, fat100),
            kcalPer100g: max(0, kcal100),
            isCustom: true
        )
        store.upsertCustomFood(item)
        customFoods = store.fetchCustomFoods()
    }

    public func deleteCustomFood(key: String) {
        store.deleteCustomFood(key: key)
        customFoods = store.fetchCustomFoods()
    }

    @discardableResult
    public func importJugglucoHistory(text: String) -> ImportedHistorySummary {
        let res = JugglucoHistoryImporter.parse(text)
        if !res.readings.isEmpty {
            store.saveReadings(res.readings)
        }
        if !res.journalEntries.isEmpty {
            for j in res.journalEntries { store.upsertJournalEntry(j) }
        }
        if !res.readings.isEmpty {
            if activeSensor == nil, let firstSid = res.discoveredSensorIds.first {
                let firstTs = res.readings.first?.timestampMs ?? Int64(Date().timeIntervalSince1970 * 1000)
                let importedSensor = SensorRecord(
                    sensorId: firstSid,
                    variant: .sibionics2,
                    displayName: firstSid,
                    firstStartedMs: firstTs,
                    epochStartedMs: firstTs,
                    lastIndex: res.readings.last?.minuteIndex ?? 1,
                    isActive: true
                )
                store.upsertSensor(importedSensor, deactivateOthers: true)
                activeSensor = importedSensor
            }
            reloadChartWindow()
            recomputeAccuracySummary()
            retrainPersonalForecastIfNeeded(force: true)
            statusBannerMessage = "Импортировано \(res.readings.count) показаний (сенсоров: \(res.discoveredSensorIds.count))."
        }
        return res
    }

    public func recomputeAccuracySummary() {
        let nowMs = max(Int64(Date().timeIntervalSince1970 * 1000), latestReading?.timestampMs ?? 0)
        let fromMs = nowMs - 14 * 86_400_000
        let snaps = store.fetchForecastSnapshots(fromMs: fromMs, toMs: nowMs + 60_000)
        let reads = store.fetchReadings(fromMs: fromMs, toMs: nowMs + 60_000)
        forecastAccuracy = PredictionAccuracyTracker.evaluate(snapshots: snaps, readings: reads)
    }

    public func startQuietWindow(minutes: Int) {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        quietWindow = QuietWindowState.started(nowMs: nowMs, durationMinutes: minutes, breakthroughMinutes: quietWindow.breakthroughMinutes)
        alarmManager.stopAudio()
        refreshTick()
    }

    public func endQuietWindow() {
        quietWindow = QuietWindowState(untilMs: 0, breakthroughMinutes: quietWindow.breakthroughMinutes)
        refreshTick()
    }

    public func reconfigureFollowerTimer() {
        followerTimer?.invalidate()
        followerTimer = nil
        guard nightscoutFollowerEnabled, !nightscoutURL.trimmingCharacters(in: .whitespaces).isEmpty else {
            if activeSensor?.sensorId == "NS:FOLLOWER" {
                let saved = store.loadActiveSensor()
                activeSensor = saved
                if let saved {
                    activateLoadedSensor(saved)
                } else if isDemoMode {
                    startDemoMode()
                } else {
                    reloadChartWindow()
                }
            }
            return
        }
        stopDemoTimer()
        bleManager.disconnect()
        isDemoMode = false
        Task { await pollNightscoutFollowerOnce() }
        followerTimer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.pollNightscoutFollowerOnce()
            }
        }
    }

    public func pollNightscoutFollowerOnce() async {
        guard nightscoutFollowerEnabled, !nightscoutURL.isEmpty else { return }
        let entries = await nightscout.fetchRecentEntries(baseURL: nightscoutURL, apiSecret: nightscoutSecret, count: 72)
        guard nightscoutFollowerEnabled, !entries.isEmpty else { return }
        store.saveReadings(entries)
        let followerSensor = SensorRecord(
            sensorId: "NS:FOLLOWER",
            variant: .sibionics2,
            displayName: "Nightscout Наблюдатель",
            firstStartedMs: entries.first?.timestampMs ?? Int64(Date().timeIntervalSince1970 * 1000),
            epochStartedMs: entries.first?.timestampMs ?? Int64(Date().timeIntervalSince1970 * 1000),
            lastIndex: entries.last?.minuteIndex ?? 1,
            autoResetDays: SibionicsResetPolicy.disabledDays,
            isActive: true
        )
        activeSensor = followerSensor
        if let newest = entries.last, latestReading?.timestampMs != newest.timestampMs {
            handleNewLatestReading(newest, sensor: followerSensor, suppressAlerts: false)
        } else {
            reloadChartWindow()
        }
    }

    public func retrainPersonalForecastIfNeeded(force: Bool = false) {
        let nowMs = max(Int64(Date().timeIntervalSince1970 * 1000), latestReading?.timestampMs ?? 0)
        if !force {
            if let existing = personalMlModel, (nowMs - existing.trainedAtMs) < 12 * 3_600_000 { return }
            if (nowMs - lastAdaptiveTrainMs) < 3_600_000 { return }
        }
        lastAdaptiveTrainMs = nowMs
        let historyRows = store.fetchReadings(fromMs: nowMs - Int64(AdaptiveGlucoseForecast.trainingWindowDays) * 86_400_000, toMs: nowMs + 60_000)
        guard !historyRows.isEmpty else { return }

        mlTrainingTask?.cancel()
        mlTrainingTask = Task.detached(priority: .utility) { [weak self] in
            let hist = AdaptiveHistory.fromReadings(historyRows)
            let fitted = AdaptiveGlucoseForecast.fit(history: hist, nowMs: nowMs)
            guard !Task.isCancelled, let fitted else { return }
            await MainActor.run {
                guard let self else { return }
                self.personalMlModel = fitted
                UserDefaults.standard.set(fitted.encodeString(), forKey: "gumimi.mlModelV1")
                self.recomputeForecastAndTreatment(nowMs: nowMs)
            }
        }
    }

    private func handleNewLatestReading(_ reading: GlucoseReading, sensor: SensorRecord, suppressAlerts: Bool = false) {
        let recoveredFromGap = signalRestoredAlertsEnabled && !isDemoMode && !suppressAlerts &&
            signalRestoredState.onNewReading(sensorId: sensor.sensorId, readingTimestampMs: reading.timestampMs, signalLossMinutes: alarmSettings.signalLossMinutes)

        latestReading = reading
        let inBg = isAppInBackground
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        let recentForCalc: [GlucoseReading]
        let fcPointsForAlert: [GlucoseForecastPoint]
        let treatmentForCalc: ActiveTreatmentSummary
        let hintForCalc: StateDoseHint?

        if inBg {
            // Lightweight background path: avoid rebuilding 380-point SwiftUI chart arrays & ML series
            // so iOS background wakes finish in milliseconds and never hit watchdog limits.
            let calc = computeLightweightForecast(anchorMs: reading.timestampMs)
            recentForCalc = calc.recent
            fcPointsForAlert = calc.forecast
            treatmentForCalc = calc.treatment
            hintForCalc = calc.hint
        } else {
            reloadChartWindow(endDate: Date(timeIntervalSince1970: Double(reading.timestampMs) / 1000.0))
            recentForCalc = chartReadings.filter { $0.timestampMs >= reading.timestampMs - 2 * 3_600_000 }
            fcPointsForAlert = forecastPoints
            treatmentForCalc = activeTreatment
            hintForCalc = currentDoseHint
        }

        if !inBg {
            retrainPersonalForecastIfNeeded(force: false)
        }
        maybeRecordForecastSnapshot(reading: reading, forecast: fcPointsForAlert)

        let quietActive = quietWindow.isActive(nowMs: nowMs)
        alarmManager.rescheduleSignalLossDeadManSwitch(
            enabled: alarmSettings.signalLossEnabled && !isDemoMode && !nightscoutFollowerEnabled,
            timeoutMinutes: alarmSettings.signalLossMinutes,
            silent: quietActive
        )

        if recoveredFromGap {
            let playSigAudio = quietWindow.shouldPlaySound(kind: .signalRestored, nowMs: nowMs)
            alarmManager.fireSignalRestoredNotification(
                messageRu: "Текущий сахар: \(unit.format(mgdl: reading.glucoseMgdl)) \(unit.labelRu) \(reading.trend.symbol)",
                playAudio: playSigAudio
            )
        }

        let fc30 = fcPointsForAlert.first(where: { ($0.timestampMs - reading.timestampMs) >= 29 * 60_000 })
        var firedAlarm: TriggeredAlarm?

        evaluateResetStatus()

        if !suppressAlerts {
            if reading.glucoseMgdl <= alarmSettings.lowMgdl {
                if activeLowStartedMs == nil { activeLowStartedMs = nowMs }
            } else if reading.glucoseMgdl > alarmSettings.lowMgdl + 9.0 {
                activeLowStartedMs = nil
            }

            let isfMgdl = unit.fromDisplay(isfDisplayPerUnit)
            let fired = alarmEvaluator.evaluate(
                reading: reading,
                forecast: fcPointsForAlert,
                settings: alarmSettings,
                unit: unit,
                nowMs: nowMs,
                cobGrams: treatmentForCalc.cobGrams,
                iobUnits: treatmentForCalc.iobUnits,
                carbRatioGramsPerUnit: carbRatioGramsPerUnit,
                isfMgdlPerUnit: isfMgdl
            )
            if let first = fired.first {
                firedAlarm = first
                activeAlarmBanner = first
                let playAudio = quietWindow.shouldPlaySound(
                    kind: first.kind,
                    nowMs: nowMs,
                    activeLowSinceMs: activeLowStartedMs
                )
                alarmManager.fireAlarm(
                    first,
                    backgroundAudioOverride: alarmSettings.backgroundAudioOverride,
                    playAudio: playAudio
                )
                if voiceEnabled && playAudio && first.kind.isUrgent {
                    voiceService.speakAlarm(first)
                }
            }
        }

        if calendarBridgeEnabled {
            calendarBridge.publishReading(
                reading,
                forecast30: fc30,
                treatment: treatmentForCalc,
                hint: hintForCalc,
                unit: unit,
                sensor: sensor,
                force: firedAlarm != nil
            )
        }

        if voiceEnabled && !quietActive {
            voiceService.speakReadingIfDue(
                reading,
                forecast30: fc30,
                unit: unit,
                enabled: voiceEnabled,
                intervalMinutes: voiceIntervalMinutes,
                onlyOutOfRange: voiceOnlyOutOfRange,
                lowMgdl: alarmSettings.lowMgdl,
                highMgdl: alarmSettings.highMgdl
            )
        }

        if inBg {
            updateBackgroundLightweightOutputs(
                reading: reading,
                sensor: sensor,
                precomputed: (recentForCalc, fcPointsForAlert, treatmentForCalc, hintForCalc),
                urgentReload: firedAlarm != nil
            )
        } else if !nightscoutURL.isEmpty && !isDemoMode && !nightscoutFollowerEnabled {
            let url = nightscoutURL
            let sec = nightscoutSecret
            Task { await nightscout.uploadReading(reading, baseURL: url, apiSecret: sec) }
        }
    }

    private func computeLightweightForecast(anchorMs: Int64) -> (
        recent: [GlucoseReading],
        forecast: [GlucoseForecastPoint],
        treatment: ActiveTreatmentSummary,
        hint: StateDoseHint?
    ) {
        let rawRecent = store.fetchReadings(fromMs: anchorMs - 2 * 3_600_000, toMs: anchorMs + 60_000)
        let recent = activeSensor.map { s in rawRecent.filter { $0.sensorId == s.sensorId } } ?? rawRecent
        let recentJournal = store.fetchJournalEntries(fromMs: anchorMs - 6 * 3_600_000, toMs: anchorMs + 60_000)
        let isfMgdl = unit.fromDisplay(isfDisplayPerUnit)
        let treatment = GlucoseForecastEngine.activeSummary(atMs: anchorMs, journal: recentJournal)
        let fc = GlucoseForecastEngine.simulate(
            readings: recent,
            journal: recentJournal,
            nowMs: anchorMs,
            horizonMinutes: 60,
            stepMinutes: 5,
            targetLowMgdl: alarmSettings.lowMgdl,
            targetHighMgdl: alarmSettings.highMgdl,
            isfMgdlPerUnit: isfMgdl,
            carbRatioGramsPerUnit: carbRatioGramsPerUnit,
            ignoreStaleGate: isDemoMode
        )
        let hint = StateDoseHintCalculator.evaluate(
            history: recent,
            targetHighMgdl: alarmSettings.highMgdl,
            doseTargetMgdl: doseTargetMgdl,
            iobUnits: treatment.iobUnits,
            isfMgdlPerUnit: isfMgdl,
            carbRatioGramsPerUnit: carbRatioGramsPerUnit,
            horizonMinutes: StateDoseHintCalculator.horizonMinutesDefault,
            correctInRange: correctInRangeHints,
            nowMs: anchorMs,
            maxReadingAgeMs: isDemoMode ? 24 * 3_600_000 : 15 * 60_000
        )
        return (recent, fc, treatment, hint)
    }

    private func shouldReloadWidgetsNow(reading: GlucoseReading?, urgent: Bool, minIntervalMs: Int64) -> Bool {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        if urgent { return true }
        if lastWidgetReloadMs == 0 || (nowMs - lastWidgetReloadMs) >= minIntervalMs {
            return true
        }
        if let r = reading, lastWidgetGlucoseMgdl.isFinite, abs(r.glucoseMgdl - lastWidgetGlucoseMgdl) >= 27.0 {
            return true
        }
        return false
    }

    private func markWidgetReloaded(reading: GlucoseReading?) {
        lastWidgetReloadMs = Int64(Date().timeIntervalSince1970 * 1000)
        if let r = reading {
            lastWidgetGlucoseMgdl = r.glucoseMgdl
        }
    }

    private func updateBackgroundLightweightOutputs(
        reading: GlucoseReading,
        sensor: SensorRecord,
        precomputed: (recent: [GlucoseReading], forecast: [GlucoseForecastPoint], treatment: ActiveTreatmentSummary, hint: StateDoseHint?)? = nil,
        urgentReload: Bool
    ) {
        let calc = precomputed ?? computeLightweightForecast(anchorMs: reading.timestampMs)
        let fc30 = calc.forecast.first(where: { ($0.timestampMs - reading.timestampMs) >= 29 * 60_000 })

        let reloadWidgets = localApiEnabled && shouldReloadWidgetsNow(reading: reading, urgent: urgentReload, minIntervalMs: 15 * 60_000)
        if localApiEnabled {
            localApi.updatePayload(
                reading: reading,
                forecast30: fc30,
                treatment: calc.treatment,
                hint: calc.hint,
                unit: unit,
                lowMgdl: alarmSettings.lowMgdl,
                highMgdl: alarmSettings.highMgdl,
                sensorName: sensor.displayName,
                recentReadings: Array(calc.recent.suffix(24))
            )
            if reloadWidgets {
                localApi.ensureListening()
                markWidgetReloaded(reading: reading)
                #if canImport(WidgetKit)
                WidgetCenter.shared.reloadAllTimelines()
                #endif
            }
        }

        let shouldUploadNs = !nightscoutURL.isEmpty && !isDemoMode && !nightscoutFollowerEnabled
        let nsUrl = nightscoutURL
        let nsSec = nightscoutSecret
        let doLiveActivity = liveActivityEnabled
        let currentUnit = unit
        let lowMgdl = alarmSettings.lowMgdl
        let highMgdl = alarmSettings.highMgdl

        bleManager.holdBackgroundExecutionBurst(duration: reloadWidgets ? 6.0 : 5.0)
        backgroundWorkTask?.cancel()
        backgroundWorkTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if doLiveActivity {
                await self.liveActivityManager.updateOrStartAsync(
                    reading: reading,
                    forecast30: fc30,
                    treatment: calc.treatment,
                    unit: currentUnit,
                    lowMgdl: lowMgdl,
                    highMgdl: highMgdl,
                    sensorName: sensor.displayName,
                    recentReadings: calc.recent,
                    allowStartInForeground: false
                )
            }
            if shouldUploadNs {
                await self.nightscout.uploadReading(reading, baseURL: nsUrl, apiSecret: nsSec, timeoutInterval: 4.5)
            }
            // Give WidgetKit extension ~3s to fetch 127.0.0.1:17580/sgv.json only on throttled widget reloads,
            // otherwise release the background task promptly so iOS suspends cleanly.
            self.bleManager.finishBackgroundExecutionBurstSoon(delaySeconds: reloadWidgets ? 3.5 : 0.5)
        }
    }

    private func maybeRecordForecastSnapshot(reading: GlucoseReading, forecast: [GlucoseForecastPoint]? = nil) {
        let activeFc = forecast ?? forecastPoints
        guard (reading.timestampMs - lastForecastSnapshotMs) >= 5 * 60_000 else { return }
        guard activeFc.count > 2 else { return }
        lastForecastSnapshotMs = reading.timestampMs

        func pick(_ pts: [GlucoseForecastPoint], mins: Int) -> Double? {
            pts.first(where: { ($0.timestampMs - reading.timestampMs) >= Int64(mins - 1) * 60_000 })?.valueMgdl
        }
        let snap = RecordedForecastSnapshot(
            originTimestampMs: reading.timestampMs,
            sensorId: reading.sensorId,
            originMgdl: reading.glucoseMgdl,
            std15Mgdl: pick(activeFc, mins: 15),
            std30Mgdl: pick(activeFc, mins: 30),
            std60Mgdl: pick(activeFc, mins: 60),
            ml15Mgdl: pick(personalMlForecastPoints, mins: 15),
            ml30Mgdl: pick(personalMlForecastPoints, mins: 30),
            ml60Mgdl: pick(personalMlForecastPoints, mins: 60)
        )
        store.saveForecastSnapshots([snap])
    }

    private func recomputeForecastAndTreatment(nowMs: Int64) {
        let recentCutoff = nowMs - 2 * 3_600_000
        let rawRecent = chartReadings.filter { $0.timestampMs >= recentCutoff }
        let recent = activeSensor.map { s in rawRecent.filter { $0.sensorId == s.sensorId } } ?? rawRecent
        let isfMgdl = unit.fromDisplay(isfDisplayPerUnit)
        activeTreatment = GlucoseForecastEngine.activeSummary(atMs: nowMs, journal: chartJournal)
        forecastPoints = GlucoseForecastEngine.simulate(
            readings: recent,
            journal: chartJournal,
            nowMs: nowMs,
            horizonMinutes: 60,
            stepMinutes: 5,
            targetLowMgdl: alarmSettings.lowMgdl,
            targetHighMgdl: alarmSettings.highMgdl,
            isfMgdlPerUnit: isfMgdl,
            carbRatioGramsPerUnit: carbRatioGramsPerUnit,
            ignoreStaleGate: isDemoMode
        )

        currentDoseHint = StateDoseHintCalculator.evaluate(
            history: recent,
            targetHighMgdl: alarmSettings.highMgdl,
            doseTargetMgdl: doseTargetMgdl,
            iobUnits: activeTreatment.iobUnits,
            isfMgdlPerUnit: isfMgdl,
            carbRatioGramsPerUnit: carbRatioGramsPerUnit,
            horizonMinutes: StateDoseHintCalculator.horizonMinutesDefault,
            correctInRange: correctInRangeHints,
            nowMs: nowMs,
            maxReadingAgeMs: isDemoMode ? 24 * 3_600_000 : 15 * 60_000
        )

        if enablePersonalMlForecast, let mlModel = personalMlModel, mlModel.reliable, let origin = latestReading {
            let dayRows = store.fetchReadings(fromMs: origin.timestampMs - 26 * 3_600_000, toMs: origin.timestampMs + 60_000)
            let hist = AdaptiveHistory.fromReadings(dayRows)
            personalMlForecastPoints = AdaptiveGlucoseForecast.forecastPoints(model: mlModel, history: hist, originReading: origin, maxHorizonMinutes: 60)
        } else {
            personalMlForecastPoints = []
        }

        if localApiEnabled {
            if !isAppInBackground || shouldRunAudioKeepAlive {
                localApi.ensureListening()
            }
            let fc30 = latestReading.flatMap { latest in
                forecastPoints.first(where: { ($0.timestampMs - latest.timestampMs) >= 29 * 60_000 })
            }
            localApi.updatePayload(
                reading: latestReading,
                forecast30: fc30,
                treatment: activeTreatment,
                hint: currentDoseHint,
                unit: unit,
                lowMgdl: alarmSettings.lowMgdl,
                highMgdl: alarmSettings.highMgdl,
                sensorName: activeSensor?.displayName ?? "GumimiCGM",
                recentReadings: Array(recent.suffix(24))
            )
            if shouldReloadWidgetsNow(reading: latestReading, urgent: false, minIntervalMs: isAppInBackground ? 15 * 60_000 : 3 * 60_000) {
                markWidgetReloaded(reading: latestReading)
                #if canImport(WidgetKit)
                WidgetCenter.shared.reloadAllTimelines()
                #endif
            }
        }

        if liveActivityEnabled {
            syncLiveActivity(allowStartInForeground: !isAppInBackground)
        }
    }

    private func evaluateResetStatus() {
        guard let sensor = activeSensor, let reading = latestReading else {
            resetReminderDecision = nil
            return
        }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let decision = SibionicsResetPolicy.evaluate(
            nowMs: nowMs,
            startTimeMs: sensor.epochStartedMs,
            autoResetDays: sensor.autoResetDays,
            postponedUntilMs: sensor.postponedUntilMs,
            lastReminderAtMs: sensor.lastReminderMs,
            glucoseMgdl: reading.glucoseMgdl,
            rateMgdlPerMin: reading.rateMgdlPerMin,
            variant: sensor.variant
        )
        resetReminderDecision = decision
        if decision.resetNow && SibionicsResetPolicy.isEnabled(days: sensor.autoResetDays) && !isDemoMode {
            if bleManager.sendResetCommand() {
                lastManualResetSentMs = nowMs
                handleEpochTransition(explicitReset: true)
            }
        } else if decision.showReminder {
            var copy = sensor
            copy.lastReminderMs = nowMs
            activeSensor = copy
            store.upsertSensor(copy)
            alarmManager.fireAlarm(
                TriggeredAlarm(
                    kind: .sensorResetDue,
                    messageRu: "Текущий цикл датчика подходит к концу. Нажмите «Сбросить таймер» на вкладке «Датчик».",
                    triggeredAtMs: nowMs
                ),
                backgroundAudioOverride: false,
                playAudio: quietWindow.shouldPlaySound(kind: .sensorResetDue, nowMs: nowMs)
            )
        }
    }

    public func snoozeActiveAlarms() {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        alarmEvaluator.snoozeAll(minutes: alarmSettings.snoozeMinutes, nowMs: nowMs)
        if let encoded = try? JSONEncoder().encode(alarmEvaluator.exportSnoozes(nowMs: nowMs)) {
            UserDefaults.standard.set(encoded, forKey: "gumimi.alarmSnoozesV1")
        }
        alarmManager.stopAudio()
        activeAlarmBanner = nil
        snoozeRemainingSeconds = alarmSettings.snoozeMinutes * 60
    }

    public func markSideloadRenewedNow() {
        sideloadSignedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
    }

    private func syncBackgroundKeepAlive() {
        alarmManager.setBackgroundKeepAlive(enabled: shouldRunAudioKeepAlive)
        if shouldRunAudioKeepAlive {
            startUiRefreshTimerIfNeeded()
        } else if isAppInBackground {
            stopUiRefreshTimer()
        }
    }

    private func startUiRefreshTimerIfNeeded() {
        guard uiRefreshTimer == nil else { return }
        uiRefreshTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshTick()
            }
        }
    }

    private func stopUiRefreshTimer() {
        uiRefreshTimer?.invalidate()
        uiRefreshTimer = nil
    }

    private func syncLiveActivity(allowStartInForeground: Bool) {
        guard liveActivityEnabled, let reading = latestReading else {
            if !liveActivityEnabled { liveActivityManager.endAll() }
            return
        }
        let fc30 = forecastPoints.first(where: { ($0.timestampMs - reading.timestampMs) >= 29 * 60_000 })
        let recentCutoff = reading.timestampMs - 2 * 3_600_000
        let recent = chartReadings.filter { $0.timestampMs >= recentCutoff }
        liveActivityManager.updateOrStart(
            reading: reading,
            forecast30: fc30,
            treatment: activeTreatment,
            unit: unit,
            lowMgdl: alarmSettings.lowMgdl,
            highMgdl: alarmSettings.highMgdl,
            sensorName: activeSensor?.displayName ?? "GumimiCGM",
            recentReadings: recent,
            allowStartInForeground: allowStartInForeground
        )
    }

    public func handleAppDidEnterBackground() {
        if shouldRunAudioKeepAlive {
            alarmManager.ensureKeepAliveRunning()
        }
        bleManager.appendExternalLog(
            "Scene -> background (audioKeepAlive=\(shouldRunAudioKeepAlive), playing=\(alarmManager.isKeepAlivePlaying))"
        )
        store.checkpointForBackground()
        if !shouldRunAudioKeepAlive || !alarmManager.isKeepAlivePlaying {
            stopUiRefreshTimer()
            localApi.pauseForSuspension()
        }
    }

    public func handleAppDidBecomeActive() {
        alarmManager.clearAppTerminatedAlert()
        bleManager.appendExternalLog("Scene -> active")
        startUiRefreshTimerIfNeeded()
        if localApiEnabled { localApi.ensureListening() }
        reloadChartWindow()
        refreshTick()
        if !isDemoMode && !nightscoutFollowerEnabled && activeSensor != nil && !isBleManuallyPaused {
            bleManager.ensureHealthyConnection()
        }
        syncBackgroundKeepAlive()
        if localApiEnabled && shouldReloadWidgetsNow(reading: latestReading, urgent: false, minIntervalMs: 60_000) {
            markWidgetReloaded(reading: latestReading)
            #if canImport(WidgetKit)
            WidgetCenter.shared.reloadAllTimelines()
            #endif
        }
        if liveActivityEnabled {
            syncLiveActivity(allowStartInForeground: true)
        }
    }

    private func refreshTick() {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let nextSnooze = alarmEvaluator.activeSnoozeRemainingSeconds(nowMs: nowMs)
        if snoozeRemainingSeconds != nextSnooze {
            snoozeRemainingSeconds = nextSnooze
        }
        let nextQuiet = quietWindow.remainingMinutes(nowMs: nowMs)
        if quietRemainingMinutes != nextQuiet {
            quietRemainingMinutes = nextQuiet
        }
        if localApiEnabled && (!isAppInBackground || shouldRunAudioKeepAlive) {
            localApi.ensureListening()
        }
        if !isDemoMode && !nightscoutFollowerEnabled && activeSensor != nil && !isBleManuallyPaused {
            bleManager.ensureHealthyConnection()
        }
        if shouldRunAudioKeepAlive {
            alarmManager.ensureKeepAliveRunning()
        }
    }
}
