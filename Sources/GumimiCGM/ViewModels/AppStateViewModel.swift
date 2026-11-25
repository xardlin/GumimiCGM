import Foundation
import SwiftUI
import SibionicsKit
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
    private var lastAdaptiveTrainMs: Int64 = 0
    private var lastForecastSnapshotMs: Int64 = 0
    private var lastManualResetSentMs: Int64 = 0
    private var activeLowStartedMs: Int64?
    private var activeCalibrationAnchors: [CalibrationPoint] = []
    private var isBleManuallyPaused = false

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
        self.nightscoutFollowerEnabled = UserDefaults.standard.bool(forKey: "gumimi.nsFollower")
        self.backgroundKeepAliveEnabled = (UserDefaults.standard.object(forKey: "gumimi.bgKeepAlive") as? Bool) ?? true
        self.liveActivityEnabled = (UserDefaults.standard.object(forKey: "gumimi.liveActivity") as? Bool) ?? true

        self.bundledFoods = FoodCatalog.loadBundledStaples()
        self.customFoods = store.fetchCustomFoods()

        store.purgeAllDemoData()
        let existing = store.loadActiveSensor()
        self.isDemoMode = false
        UserDefaults.standard.set(false, forKey: "gumimi.demoMode")

        wireBleCallbacks()
        wireNotificationActions()
        alarmManager.onDiagnosticLog = { [weak self] msg in
            self?.bleManager.appendExternalLog(msg)
        }
        alarmManager.requestPermissions()
        alarmManager.scheduleSideloadExpiryReminders(signedAtDate: Date(timeIntervalSince1970: Double(sideloadSignedAtMs) / 1000.0))

        if localApiEnabled {
            localApi.start()
        }
        if calendarBridgeEnabled && !calendarBridge.hasCalendarPermission {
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
        uiRefreshTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshTick()
            }
        }
    }

    private func wireNotificationActions() {
        alarmManager.onSnoozeAction = { [weak self] in
            self?.snoozeActiveAlarms()
        }
        alarmManager.onQuickCarbsAction = { [weak self] in
            self?.addJournalEntry(
                carbsGrams: 15.0,
                carbSpeed: .fast,
                insulinUnits: nil,
                insulinProfile: .rapidNovoHumalog,
                fingerstickDisplayValue: nil,
                calibrateWithFingerstick: false,
                note: "Быстрые углеводы с экрана блокировки",
                atDate: Date()
            )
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
        nightscoutFollowerEnabled = false
        isDemoMode = false
        store.purgeAllDemoData()
        latestReading = nil
        chartReadings = []
        let identity = SibionicsQrDecoder.buildIdentity(
            probeQrOrCode: probeQrOrCode,
            transmitterQrOrBleName: transmitterQrOrBleName,
            variant: variant
        )
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let cleanMac = SibionicsProtocol.normalizeMacAddress(macAddress) ?? ""
        let sensor = SensorRecord(
            sensorId: identity.sensorId,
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
    }

    public func updateSensorMacAddress(_ mac: String) {
        guard var s = activeSensor else { return }
        s.macAddress = SibionicsProtocol.normalizeMacAddress(mac) ?? mac.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        activeSensor = s
        store.upsertSensor(s)
        if !isDemoMode {
            bleManager.connect(to: s, cursorIndex: s.lastIndex + 1)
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
        bleManager.connect(to: s, cursorIndex: s.lastIndex == 0 ? 0 : s.lastIndex + 1)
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
        algorithmBridge.configure(variant: sensor.variant, sensitivity: sensor.sensitivity)
        algorithmBridge.calibrationOffsetMmol = sensor.calibrationOffsetMmol
        adaptiveFilter.reset()
        if let snap = store.loadSnapshot(sensorId: sensor.sensorId, epoch: sensor.sessionEpoch) {
            algorithmBridge.restoreData(snap)
        }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let hasCalibrations = store.fetchJournalEntries(
            fromMs: max(0, sensor.epochStartedMs - 86_400_000),
            toMs: nowMs + 3_600_000
        ).contains { $0.isCalibration && ($0.fingerstickMgdl ?? 0) > 18.0 }
        if hasCalibrations {
            rebuildActiveEpochHistory()
        } else {
            reloadChartWindow()
        }
        if !isDemoMode {
            bleManager.connect(to: sensor, cursorIndex: sensor.lastIndex == 0 ? 0 : sensor.lastIndex + 1)
        }
        syncBackgroundKeepAlive()
    }

    // MARK: - BLE Sample Processing & 4+ Week Reset Epoch Transition

    private func ingestBleSamples(_ samples: [BlePacketSample]) {
        if backgroundKeepAliveEnabled && !isBleManuallyPaused {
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
            knownCursor: sensor.lastIndex + 1,
            lastSeenMs: latestReading?.timestampMs ?? sensor.epochStartedMs,
            isRehydrating: false,
            nowMs: nowMs
        ) {
            sensor.sessionEpoch += 1
            sensor.epochStartedMs = restartedStart
            sensor.lastIndex = 0
            activeSensor = sensor
            activeCalibrationAnchors.removeAll()
            algorithmBridge.resetForNewEpoch()
            adaptiveFilter.reset()
            store.upsertSensor(sensor)
        }

        let sorted = samples.sorted { $0.index < $1.index }
        let freshSamples = sensor.lastIndex > 0
            ? sorted.filter { $0.index > sensor.lastIndex }
            : sorted
        guard !freshSamples.isEmpty else {
            return
        }
        if let firstTimed = freshSamples.first(where: { $0.index >= 0 && $0.eventTimeMs >= 946_684_800_000 }) {
            let impliedStart = SibionicsSessionPolicy.impliedStartMs(index: firstTimed.index, eventMs: firstTimed.eventTimeMs)
            if impliedStart >= 946_684_800_000 && impliedStart <= nowMs + 300_000 && impliedStart < sensor.epochStartedMs - 60_000 {
                sensor.epochStartedMs = impliedStart
                if sensor.sessionEpoch == 0 || impliedStart < sensor.firstStartedMs {
                    sensor.firstStartedMs = impliedStart
                }
            }
        }

        let calAnchors = activeCalibrationAnchors
        var processed: [GlucoseReading] = []
        var prevReading = latestReading
        let hadOutOfOrderBackfill = freshSamples.first.map { $0.index <= sensor.lastIndex } ?? false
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
            let rate: Double
            if let prev = prevReading, sampleTs > prev.timestampMs {
                let dtMin = max(1.0, Double(sampleTs - prev.timestampMs) / 60_000.0)
                rate = (mgdl - prev.glucoseMgdl) / dtMin
            } else {
                rate = 0.0
            }
            let trend = sample.trend == .notDetermined ? TrendArrow.fromRate(mgdlPerMin: rate) : sample.trend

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
            if prevReading == nil || rec.timestampMs >= (prevReading?.timestampMs ?? 0) {
                prevReading = rec
            }
            processed.append(rec)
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
            if (nowMs - lastBackfillUiRefreshMs) >= 2_000 {
                lastBackfillUiRefreshMs = nowMs
                if let snap = algorithmBridge.snapshotData() {
                    store.saveSnapshot(snap, sensorId: sensor.sensorId, epoch: sensor.sessionEpoch)
                }
                if let newest = processed.last {
                    latestReading = newest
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
                    self.reloadChartWindow()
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
        bleManager.updateCursor(sensor.lastIndex + 1)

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
            reloadChartWindow()
            return
        }
        let calEntries = store.fetchJournalEntries(
            fromMs: max(0, (epochRows.first?.timestampMs ?? sensor.epochStartedMs) - 86_400_000),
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
        s.postponedUntilMs = 0
        s.lastReminderMs = 0
        activeSensor = s
        activeCalibrationAnchors.removeAll()
        algorithmBridge.resetForNewEpoch()
        adaptiveFilter.reset()
        store.upsertSensor(s)
        if !isDemoMode {
            bleManager.updateCursor(1)
        }
        resetReminderDecision = nil
        if explicitReset {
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
        if let tail = store.fetchReadings(fromMs: liveAnchorMs - 4 * 3_600_000, toMs: liveAnchorMs + 60_000).last {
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
        reloadChartWindow(endDate: Date(timeIntervalSince1970: Double(reading.timestampMs) / 1000.0))

        retrainPersonalForecastIfNeeded(force: false)
        maybeRecordForecastSnapshot(reading: reading)

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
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

        if !nightscoutURL.isEmpty && !isDemoMode && !nightscoutFollowerEnabled {
            let url = nightscoutURL
            let sec = nightscoutSecret
            Task { await nightscout.uploadReading(reading, baseURL: url, apiSecret: sec) }
        }

        let fc30 = forecastPoints.first(where: { ($0.timestampMs - reading.timestampMs) >= 29 * 60_000 })
        if calendarBridgeEnabled {
            calendarBridge.publishReading(
                reading,
                forecast30: fc30,
                treatment: activeTreatment,
                hint: currentDoseHint,
                unit: unit,
                sensor: sensor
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
                forecast: forecastPoints,
                settings: alarmSettings,
                unit: unit,
                nowMs: nowMs,
                cobGrams: activeTreatment.cobGrams,
                iobUnits: activeTreatment.iobUnits,
                carbRatioGramsPerUnit: carbRatioGramsPerUnit,
                isfMgdlPerUnit: isfMgdl
            )
            if let first = fired.first {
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
    }

    private func maybeRecordForecastSnapshot(reading: GlucoseReading) {
        guard (reading.timestampMs - lastForecastSnapshotMs) >= 5 * 60_000 else { return }
        guard forecastPoints.count > 2 else { return }
        lastForecastSnapshotMs = reading.timestampMs

        func pick(_ pts: [GlucoseForecastPoint], mins: Int) -> Double? {
            pts.first(where: { ($0.timestampMs - reading.timestampMs) >= Int64(mins - 1) * 60_000 })?.valueMgdl
        }
        let snap = RecordedForecastSnapshot(
            originTimestampMs: reading.timestampMs,
            sensorId: reading.sensorId,
            originMgdl: reading.glucoseMgdl,
            std15Mgdl: pick(forecastPoints, mins: 15),
            std30Mgdl: pick(forecastPoints, mins: 30),
            std60Mgdl: pick(forecastPoints, mins: 60),
            ml15Mgdl: pick(personalMlForecastPoints, mins: 15),
            ml30Mgdl: pick(personalMlForecastPoints, mins: 30),
            ml60Mgdl: pick(personalMlForecastPoints, mins: 60)
        )
        store.saveForecastSnapshots([snap])
    }

    private func recomputeForecastAndTreatment(nowMs: Int64) {
        let recentCutoff = nowMs - 2 * 3_600_000
        let recent = chartReadings.filter { $0.timestampMs >= recentCutoff }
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
            localApi.ensureListening()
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
            #if canImport(WidgetKit)
            WidgetCenter.shared.reloadAllTimelines()
            #endif
        }

        if liveActivityEnabled {
            syncLiveActivity(allowStartInForeground: true)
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
        alarmManager.stopAudio()
        activeAlarmBanner = nil
        snoozeRemainingSeconds = alarmSettings.snoozeMinutes * 60
    }

    public func markSideloadRenewedNow() {
        sideloadSignedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
    }

    private func syncBackgroundKeepAlive() {
        let shouldRun = backgroundKeepAliveEnabled && !isDemoMode && !nightscoutFollowerEnabled && activeSensor != nil && !isBleManuallyPaused
        alarmManager.setBackgroundKeepAlive(enabled: shouldRun)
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
        alarmManager.ensureKeepAliveRunning()
        bleManager.appendExternalLog("Scene -> background (keepAlivePlaying=\(alarmManager.isKeepAlivePlaying))")
        store.checkpointForBackground()
        if !backgroundKeepAliveEnabled || !alarmManager.isKeepAlivePlaying {
            localApi.pauseForSuspension()
        }
    }

    public func handleAppDidBecomeActive() {
        bleManager.appendExternalLog("Scene -> active")
        if localApiEnabled { localApi.ensureListening() }
        reloadChartWindow()
        refreshTick()
        if !isDemoMode && !nightscoutFollowerEnabled && activeSensor != nil && !isBleManuallyPaused {
            bleManager.ensureHealthyConnection()
        }
        syncBackgroundKeepAlive()
        if liveActivityEnabled {
            syncLiveActivity(allowStartInForeground: true)
        }
    }

    private func refreshTick() {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        snoozeRemainingSeconds = alarmEvaluator.activeSnoozeRemainingSeconds(nowMs: nowMs)
        quietRemainingMinutes = quietWindow.remainingMinutes(nowMs: nowMs)
        if localApiEnabled { localApi.ensureListening() }
        if !isDemoMode && !nightscoutFollowerEnabled && activeSensor != nil && !isBleManuallyPaused {
            bleManager.ensureHealthyConnection()
            if backgroundKeepAliveEnabled {
                alarmManager.ensureKeepAliveRunning()
            }
        }
    }
}
