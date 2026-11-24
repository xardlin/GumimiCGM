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

    private var activeActivityId: String?
    private var isRequestingActivity: Bool = false
    private var lastActivityRequestDate: Date?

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
            Task { await ended.end(nil, dismissalPolicy: .immediate) }
        }

        let liveCandidates = allActivities.filter {
            $0.activityState == .active || $0.activityState == .stale
        }

        let chosen: Activity<GumimiLiveActivityAttributes>?
        if let trackedId = activeActivityId, let matched = liveCandidates.first(where: { $0.id == trackedId }) {
            chosen = matched
        } else {
            // Keep only the newest live activity if multiple exist
            chosen = liveCandidates.last
        }

        if let current = chosen {
            activeActivityId = current.id
            isActive = true
            // Immediately dismiss every other duplicate live activity
            for extra in liveCandidates where extra.id != current.id {
                Task { await extra.end(nil, dismissalPolicy: .immediate) }
            }
            Task {
                await current.update(content)
                await MainActor.run {
                    self.lastStatusRu = "Обновлено в \(Self.timeFormatter.string(from: Date())) (\(state.displayValue) \(state.trendSymbol))"
                }
            }
            return
        }

        let isForeground: Bool
        #if canImport(UIKit)
        isForeground = UIApplication.shared.applicationState == .active
        #else
        isForeground = false
        #endif

        guard allowStartInForeground && isForeground else {
            isActive = false
            lastStatusRu = "Откройте приложение, чтобы запустить Dynamic Island"
            return
        }

        // Prevent rapid double-starts from creating duplicate banners on the Lock Screen
        if isRequestingActivity { return }
        if let lastReq = lastActivityRequestDate, Date().timeIntervalSince(lastReq) < 3.0 {
            return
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
            isActive = true
            lastStatusRu = "Активно (\(state.displayValue) \(state.trendSymbol))"
        } catch {
            isActive = false
            lastStatusRu = "Ошибка запуска: \(error.localizedDescription)"
        }
        #else
        lastStatusRu = "Недоступно на этой платформе"
        isActive = false
        #endif
    }

    public func endAll() {
        #if canImport(ActivityKit) && os(iOS)
        if #available(iOS 16.2, *) {
            let list = Activity<GumimiLiveActivityAttributes>.activities
            for act in list {
                Task { await act.end(nil, dismissalPolicy: .immediate) }
            }
        }
        #endif
        activeActivityId = nil
        isActive = false
        lastStatusRu = "Выключено"
    }
}
