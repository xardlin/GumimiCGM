import Foundation
import Combine
import SibionicsKit
#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif
#if canImport(UIKit)
import UIKit
#endif

@MainActor
public final class LiveActivityManager: ObservableObject {
    @Published public private(set) var isActive: Bool = false
    @Published public private(set) var lastStatusRu: String = "Выключено"

    public var onDiagnosticLog: (@MainActor (String) -> Void)?

    private var activeActivityId: String?
    private var lastPublishedStateStorage: Any?
    private var lastPublishedActivityId: String?
    private var isRequestingActivity: Bool = false
    private var lastActivityRequestDate: Date?

    private static let startedAtDefaultsPrefix = "gumimi.la.startedAt."
    private static let renewalAgeSeconds: TimeInterval = 6 * 3600

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    public init() {}

    public func updateOrStart(
        reading: GlucoseReading?,
        forecast30: GlucoseForecastPoint?,
        treatment: ActiveTreatmentSummary,
        unit: GlucoseUnit,
        lowMgdl: Double,
        highMgdl: Double,
        sensorName: String,
        recentReadings: [GlucoseReading],
        allowStartInForeground: Bool
    ) {
        Task { @MainActor [weak self] in
            await self?.updateOrStartAsync(
                reading: reading,
                forecast30: forecast30,
                treatment: treatment,
                unit: unit,
                lowMgdl: lowMgdl,
                highMgdl: highMgdl,
                sensorName: sensorName,
                recentReadings: recentReadings,
                allowStartInForeground: allowStartInForeground
            )
        }
    }

    public func updateOrStartAsync(
        reading: GlucoseReading?,
        forecast30: GlucoseForecastPoint?,
        treatment: ActiveTreatmentSummary,
        unit: GlucoseUnit,
        lowMgdl: Double,
        highMgdl: Double,
        sensorName: String,
        recentReadings: [GlucoseReading],
        allowStartInForeground: Bool
    ) async {
        #if canImport(ActivityKit) && os(iOS)
        guard #available(iOS 16.2, *) else {
            lastStatusRu = "Требуется iOS 16.2+"
            isActive = false
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            lastStatusRu = "Включите «Эфир активности» в Настройках iOS → GumimiCGM"
            isActive = false
            return
        }
        guard let r = reading else { return }

        let state = GumimiLiveActivityAttributes.ContentState(
            sgv: Int(r.glucoseMgdl.rounded()),
            mmol: (r.mmolL * 10.0).rounded() / 10.0,
            trendSymbol: r.trend.symbol,
            deltaMgdl5m: r.rateMgdlPerMin * 5.0,
            readingTimestampMs: r.timestampMs,
            forecast30Mmol: forecast30.map { (($0.valueMgdl / GlucoseUnit.mgdlPerMmol) * 10.0).rounded() / 10.0 },
            iobUnits: treatment.iobUnits,
            cobGrams: treatment.cobGrams,
            unitRaw: unit.rawValue,
            lowMgdl: lowMgdl,
            highMgdl: highMgdl,
            historyMgdl: Array(recentReadings.suffix(16)).map { Int($0.glucoseMgdl.rounded()) }
        )

        let staleDate = Date(timeIntervalSince1970: Double(r.timestampMs) / 1000.0).addingTimeInterval(15 * 60)
        let content = ActivityContent(state: state, staleDate: staleDate)

        let allActivities = Activity<GumimiLiveActivityAttributes>.activities

        // Immediately clear any ended/dismissed activities so iOS never leaves stacked stale cards on the Lock Screen
        for ended in allActivities where ended.activityState == .ended || ended.activityState == .dismissed {
            clearRecordedStartTime(for: ended.id)
            await ended.end(nil, dismissalPolicy: .immediate)
        }

        let liveCandidates = allActivities.filter {
            $0.activityState == .active || $0.activityState == .stale
        }

        let isForeground: Bool
        #if canImport(UIKit)
        isForeground = UIApplication.shared.applicationState == .active
        #else
        isForeground = false
        #endif

        let chosen: Activity<GumimiLiveActivityAttributes>?
        if let trackedId = activeActivityId, let matched = liveCandidates.first(where: { $0.id == trackedId }) {
            chosen = matched
        } else {
            chosen = liveCandidates.last
        }

        // Renew in foreground if approaching the 8-hour iOS Live Activity cap or if the transmitter/sensor changed.
        if let current = chosen, allowStartInForeground && isForeground {
            let needsSensorRename = current.attributes.sensorName != sensorName
            let age = recordedAgeSeconds(for: current.id)
            let needsRenewal = needsSensorRename || (age != nil && age! >= Self.renewalAgeSeconds)
            if needsRenewal && !isRequestingActivity {
                if let renewed = requestNewActivity(sensorName: sensorName, content: content, state: state) {
                    for old in liveCandidates where old.id != renewed.id {
                        clearRecordedStartTime(for: old.id)
                        await old.end(nil, dismissalPolicy: .immediate)
                    }
                    onDiagnosticLog?("LA renewed in foreground (\(state.displayValue) \(state.trendSymbol))")
                    return
                }
            }
        }

        if let current = chosen {
            activeActivityId = current.id
            isActive = true
            ensureRecordedStartTime(for: current.id)
            for extra in liveCandidates where extra.id != current.id {
                clearRecordedStartTime(for: extra.id)
                await extra.end(nil, dismissalPolicy: .immediate)
            }
            // Skip redundant updates with identical state to preserve ActivityKit update budget.
            if current.id == lastPublishedActivityId,
               let prevState = lastPublishedStateStorage as? GumimiLiveActivityAttributes.ContentState,
               prevState == state,
               current.activityState == .active {
                return
            }
            await current.update(content)
            lastPublishedActivityId = current.id
            lastPublishedStateStorage = state
            let ts = Self.timeFormatter.string(from: Date())
            lastStatusRu = "Обновлено в \(ts) (\(state.displayValue) \(state.trendSymbol))"
            if !isForeground {
                onDiagnosticLog?("LA bg-updated (\(state.displayValue) \(state.trendSymbol), state=\(current.activityState))")
            }
            return
        }

        guard allowStartInForeground && isForeground else {
            isActive = false
            lastStatusRu = "Откройте приложение, чтобы запустить Dynamic Island"
            return
        }

        if let created = requestNewActivity(sensorName: sensorName, content: content, state: state) {
            onDiagnosticLog?("LA started (\(state.displayValue) \(state.trendSymbol), id=\(created.id.prefix(6)))")
        }
        #else
        lastStatusRu = "Недоступно на этой платформе"
        isActive = false
        #endif
    }

    #if canImport(ActivityKit) && os(iOS)
    @available(iOS 16.2, *)
    private func requestNewActivity(
        sensorName: String,
        content: ActivityContent<GumimiLiveActivityAttributes.ContentState>,
        state: GumimiLiveActivityAttributes.ContentState
    ) -> Activity<GumimiLiveActivityAttributes>? {
        if isRequestingActivity { return nil }
        if let lastReq = lastActivityRequestDate, Date().timeIntervalSince(lastReq) < 3.0 {
            return nil
        }
        isRequestingActivity = true
        lastActivityRequestDate = Date()
        defer { isRequestingActivity = false }

        do {
            let created = try Activity.request(
                attributes: GumimiLiveActivityAttributes(sensorName: sensorName),
                content: content,
                pushType: nil
            )
            activeActivityId = created.id
            lastPublishedActivityId = created.id
            lastPublishedStateStorage = state
            isActive = true
            recordStartTime(for: created.id)
            lastStatusRu = "Активно (\(state.displayValue) \(state.trendSymbol))"
            return created
        } catch {
            isActive = false
            lastStatusRu = "Ошибка запуска: \(error.localizedDescription)"
            onDiagnosticLog?("LA request error: \(error.localizedDescription)")
            return nil
        }
    }
    #endif

    private func recordStartTime(for id: String) {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.startedAtDefaultsPrefix + id)
    }

    private func ensureRecordedStartTime(for id: String) {
        let key = Self.startedAtDefaultsPrefix + id
        if UserDefaults.standard.double(forKey: key) <= 0 {
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: key)
        }
    }

    private func recordedAgeSeconds(for id: String) -> TimeInterval? {
        let ts = UserDefaults.standard.double(forKey: Self.startedAtDefaultsPrefix + id)
        guard ts > 0 else { return nil }
        return max(0, Date().timeIntervalSince1970 - ts)
    }

    private func clearRecordedStartTime(for id: String) {
        UserDefaults.standard.removeObject(forKey: Self.startedAtDefaultsPrefix + id)
    }

    public func endAll() {
        #if canImport(ActivityKit) && os(iOS)
        if #available(iOS 16.2, *) {
            let list = Activity<GumimiLiveActivityAttributes>.activities
            for act in list {
                clearRecordedStartTime(for: act.id)
                Task { await act.end(nil, dismissalPolicy: .immediate) }
            }
        }
        #endif
        activeActivityId = nil
        lastPublishedActivityId = nil
        lastPublishedStateStorage = nil
        isActive = false
        lastStatusRu = "Выключено"
    }
}
