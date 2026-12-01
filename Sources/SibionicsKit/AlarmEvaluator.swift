import Foundation

public enum AlarmKind: String, CaseIterable, Codable, Sendable {
    case urgentLow
    case low
    case forecastLow
    case high
    case fastDrop
    case fastRise
    case signalLoss
    case signalRestored
    case sensorResetDue
    case sideloadExpiring

    public var isUrgent: Bool {
        self == .urgentLow || self == .low || self == .forecastLow || self == .fastDrop
    }

    public var soundFileName: String {
        switch self {
        case .urgentLow, .low, .forecastLow, .fastDrop:
            return "alarm_urgent.wav"
        case .high, .fastRise:
            return "alarm_high.wav"
        case .signalLoss, .signalRestored, .sensorResetDue, .sideloadExpiring:
            return "alarm_signal.wav"
        }
    }

    public var titleRu: String {
        switch self {
        case .urgentLow: return "ОПАСНО НИЗКИЙ САХАР"
        case .low: return "Низкий сахар"
        case .forecastLow: return "Прогноз снижения сахара"
        case .high: return "Высокий сахар"
        case .fastDrop: return "Быстрое падение сахара"
        case .fastRise: return "Быстрый рост сахара"
        case .signalLoss: return "Потерян сигнал датчика"
        case .signalRestored: return "Сигнал датчика восстановлен"
        case .sensorResetDue: return "Пора сбросить таймер датчика"
        case .sideloadExpiring: return "Скоро истечёт 7-дневная подпись"
        }
    }
}

public struct TriggeredAlarm: Equatable, Sendable {
    public let kind: AlarmKind
    public let messageRu: String
    public let triggeredAtMs: Int64

    public init(kind: AlarmKind, messageRu: String, triggeredAtMs: Int64) {
        self.kind = kind
        self.messageRu = messageRu
        self.triggeredAtMs = triggeredAtMs
    }
}

public final class DeltaAlarmState {
    private struct Sample {
        let timeMs: Int64
        let valueMgdl: Double
    }

    private let falling: Bool
    private var history: [Sample] = []
    private var lastReadingTimeMs: Int64 = -1
    private var lastCheckpointMs: Int64 = -1
    private var count: Int = 0
    private var runReferenceValue: Double = .nan
    private var armed: Bool = true

    public init(falling: Bool) {
        self.falling = falling
    }

    public func reset() {
        history.removeAll()
        lastReadingTimeMs = -1
        lastCheckpointMs = -1
        count = 0
        runReferenceValue = .nan
        armed = true
    }

    public func shouldTrigger(
        enabled: Bool,
        snoozed: Bool,
        valueMgdl: Double,
        readingTimeMs: Int64,
        deltaThresholdMgdl: Double,
        deltaCount: Int,
        deltaBorderMgdl: Double,
        intervalMinutes: Int = 5
    ) -> Bool {
        guard enabled, deltaThresholdMgdl > 0, deltaCount > 0 else {
            reset()
            return false
        }
        let windowMs = Int64(max(intervalMinutes, 1)) * 60_000
        let minGapMs = max(windowMs - 90_000, 60_000)

        if valueMgdl.isFinite && readingTimeMs > lastReadingTimeMs {
            advanceRun(
                value: valueMgdl,
                timeMs: readingTimeMs,
                threshold: deltaThresholdMgdl,
                minGapMs: minGapMs,
                windowMs: windowMs
            )
            history.append(Sample(timeMs: readingTimeMs, valueMgdl: valueMgdl))
            lastReadingTimeMs = readingTimeMs
            let keepMs = windowMs + 21 * 60_000
            history.removeAll { readingTimeMs - $0.timeMs > keepMs }
        }

        if snoozed { return false }

        let pastBorder = falling ? (valueMgdl <= deltaBorderMgdl) : (valueMgdl >= deltaBorderMgdl)
        let runComplete = count >= deltaCount
        let distanceCovered = falling ? (runReferenceValue - valueMgdl) : (valueMgdl - runReferenceValue)
        let earlyTrigger = count > 0 && distanceCovered >= Double(deltaCount) * deltaThresholdMgdl

        if armed && valueMgdl.isFinite && pastBorder && (runComplete || earlyTrigger) {
            armed = false
            return true
        }
        return false
    }

    private func advanceRun(
        value: Double,
        timeMs: Int64,
        threshold: Double,
        minGapMs: Int64,
        windowMs: Int64
    ) {
        var prev: Sample?
        for s in history.reversed() {
            if timeMs - s.timeMs >= minGapMs {
                prev = s
                break
            }
        }
        guard let p = prev else {
            breakRun()
            return
        }
        let elapsedMin = Double(timeMs - p.timeMs) / 60_000.0
        guard elapsedMin > 0.5, elapsedMin <= 15.0 else {
            breakRun()
            return
        }
        let targetMin = Double(windowMs) / 60_000.0
        let delta = ((value - p.valueMgdl) / elapsedMin) * targetMin
        let steep = falling ? (delta <= -threshold) : (delta >= threshold)

        if count == 0 {
            if steep {
                count = 1
                lastCheckpointMs = timeMs
                runReferenceValue = p.valueMgdl
            }
            return
        }

        let reversed = falling ? (delta > 0) : (delta < 0)
        if reversed {
            breakRun()
            return
        }

        if timeMs - lastCheckpointMs >= windowMs {
            if steep {
                count += 1
                lastCheckpointMs = timeMs
            } else {
                breakRun()
            }
        }
    }

    private func breakRun() {
        count = 0
        lastCheckpointMs = -1
        runReferenceValue = .nan
        armed = true
    }
}

public final class AlarmEvaluator {
    private let fastDropState = DeltaAlarmState(falling: true)
    private let fastRiseState = DeltaAlarmState(falling: false)
    private let forecastLowPolicy = ForecastLowConfidencePolicy()
    private var snoozedUntilMs: [AlarmKind: Int64] = [:]
    private var lastFiredMs: [AlarmKind: Int64] = [:]

    public init() {}

    public func resetTransientState() {
        fastDropState.reset()
        fastRiseState.reset()
        forecastLowPolicy.reset()
        lastFiredMs.removeAll()
    }

    public func exportSnoozes(nowMs: Int64) -> [String: Int64] {
        var out: [String: Int64] = [:]
        for (kind, until) in snoozedUntilMs where until > nowMs {
            out[kind.rawValue] = until
        }
        return out
    }

    public func restoreSnoozes(_ raw: [String: Int64], nowMs: Int64) {
        snoozedUntilMs.removeAll()
        for (key, until) in raw where until > nowMs {
            if let kind = AlarmKind(rawValue: key) {
                snoozedUntilMs[kind] = until
            }
        }
    }

    public func snooze(kind: AlarmKind, minutes: Int, nowMs: Int64) {
        snoozedUntilMs[kind] = nowMs + Int64(max(minutes, 1)) * 60_000
    }

    public func snoozeAll(minutes: Int, nowMs: Int64) {
        for kind in AlarmKind.allCases {
            snooze(kind: kind, minutes: minutes, nowMs: nowMs)
        }
    }

    public func clearSnooze(_ kind: AlarmKind) {
        snoozedUntilMs.removeValue(forKey: kind)
    }

    public func isSnoozed(_ kind: AlarmKind, nowMs: Int64) -> Bool {
        guard let until = snoozedUntilMs[kind] else { return false }
        return until > nowMs
    }

    public func activeSnoozeRemainingSeconds(nowMs: Int64) -> Int {
        let maxUntil = snoozedUntilMs.values.max() ?? 0
        guard maxUntil > nowMs else { return 0 }
        return Int((maxUntil - nowMs) / 1000)
    }

    public func evaluate(
        reading: GlucoseReading,
        forecast: [GlucoseForecastPoint],
        settings: AlarmSettings,
        unit: GlucoseUnit,
        nowMs: Int64,
        cobGrams: Double = 0.0,
        iobUnits: Double = 0.0,
        carbRatioGramsPerUnit: Double = 10.0,
        isfMgdlPerUnit: Double = 45.0
    ) -> [TriggeredAlarm] {
        var triggered: [TriggeredAlarm] = []
        let mgdl = reading.glucoseMgdl

        func canFire(_ kind: AlarmKind, cooldownMs: Int64 = 5 * 60_000) -> Bool {
            if isSnoozed(kind, nowMs: nowMs) { return false }
            if let last = lastFiredMs[kind], (nowMs - last) < cooldownMs { return false }
            return true
        }

        if settings.urgentLowEnabled && mgdl <= settings.urgentLowMgdl && canFire(.urgentLow, cooldownMs: 3 * 60_000) {
            lastFiredMs[.urgentLow] = nowMs
            forecastLowPolicy.reset()
            triggered.append(TriggeredAlarm(
                kind: .urgentLow,
                messageRu: "Сахар \(unit.format(mgdl: mgdl)) \(unit.labelRu) \(reading.trend.symbol) — примите быстрые углеводы!",
                triggeredAtMs: nowMs
            ))
        } else if settings.lowEnabled && mgdl <= settings.lowMgdl && canFire(.low) {
            lastFiredMs[.low] = nowMs
            forecastLowPolicy.reset()
            triggered.append(TriggeredAlarm(
                kind: .low,
                messageRu: "Сахар снизился до \(unit.format(mgdl: mgdl)) \(unit.labelRu) \(reading.trend.symbol).",
                triggeredAtMs: nowMs
            ))
        }

        if settings.forecastLowEnabled && mgdl > settings.lowMgdl && canFire(.forecastLow, cooldownMs: 10 * 60_000) {
            let leadCutoff = reading.timestampMs + Int64(settings.forecastLowLeadMinutes) * 60_000
            if let lowPt = forecast.first(where: { $0.timestampMs > reading.timestampMs && $0.timestampMs <= leadCutoff && $0.valueMgdl <= settings.lowMgdl }) {
                var allowForecastLow = true
                if settings.useSmartForecastLowGate {
                    let suppressedByCarbs = ForecastLowSuppression.cobCoversLow(
                        projectedMgdl: lowPt.valueMgdl,
                        thresholdMgdl: settings.lowMgdl,
                        cobGrams: cobGrams,
                        carbRatioGramsPerUnit: carbRatioGramsPerUnit,
                        isfMgdlPerUnit: isfMgdlPerUnit
                    )
                    if suppressedByCarbs {
                        allowForecastLow = false
                    } else {
                        let decision = forecastLowPolicy.evaluate(
                            currentMgdl: mgdl,
                            thresholdMgdl: settings.lowMgdl,
                            projectedMgdl: lowPt.valueMgdl,
                            rateMgdlPerMin: reading.rateMgdlPerMin,
                            readingTimeMs: reading.timestampMs,
                            nowMs: max(nowMs, reading.timestampMs),
                            iobUnits: iobUnits,
                            isfMgdlPerUnit: isfMgdlPerUnit
                        )
                        allowForecastLow = decision.eligible
                    }
                }
                if allowForecastLow {
                    let mins = max(1, Int((lowPt.timestampMs - reading.timestampMs) / 60_000))
                    lastFiredMs[.forecastLow] = nowMs
                    triggered.append(TriggeredAlarm(
                        kind: .forecastLow,
                        messageRu: "Через ~\(mins) мин сахар может опуститься до \(unit.format(mgdl: lowPt.valueMgdl)) \(unit.labelRu).",
                        triggeredAtMs: nowMs
                    ))
                }
            } else {
                forecastLowPolicy.reset()
            }
        } else if !settings.forecastLowEnabled {
            forecastLowPolicy.reset()
        }

        if settings.highEnabled && mgdl >= settings.highMgdl && canFire(.high, cooldownMs: 15 * 60_000) {
            lastFiredMs[.high] = nowMs
            triggered.append(TriggeredAlarm(
                kind: .high,
                messageRu: "Сахар поднялся до \(unit.format(mgdl: mgdl)) \(unit.labelRu) \(reading.trend.symbol).",
                triggeredAtMs: nowMs
            ))
        }

        let dropFired = fastDropState.shouldTrigger(
            enabled: settings.fastDropEnabled,
            snoozed: isSnoozed(.fastDrop, nowMs: nowMs),
            valueMgdl: mgdl,
            readingTimeMs: reading.timestampMs,
            deltaThresholdMgdl: settings.fastDropThresholdMgdl,
            deltaCount: settings.fastDropIntervals,
            deltaBorderMgdl: settings.fastDropBorderMgdl
        )
        if dropFired && canFire(.fastDrop) {
            lastFiredMs[.fastDrop] = nowMs
            triggered.append(TriggeredAlarm(
                kind: .fastDrop,
                messageRu: "Сахар резко снижается: \(unit.format(mgdl: mgdl)) \(unit.labelRu) \(reading.trend.symbol).",
                triggeredAtMs: nowMs
            ))
        }

        let riseFired = fastRiseState.shouldTrigger(
            enabled: settings.fastRiseEnabled,
            snoozed: isSnoozed(.fastRise, nowMs: nowMs),
            valueMgdl: mgdl,
            readingTimeMs: reading.timestampMs,
            deltaThresholdMgdl: settings.fastRiseThresholdMgdl,
            deltaCount: settings.fastRiseIntervals,
            deltaBorderMgdl: settings.fastRiseBorderMgdl
        )
        if riseFired && canFire(.fastRise, cooldownMs: 10 * 60_000) {
            lastFiredMs[.fastRise] = nowMs
            triggered.append(TriggeredAlarm(
                kind: .fastRise,
                messageRu: "Сахар быстро растёт: \(unit.format(mgdl: mgdl)) \(unit.labelRu) \(reading.trend.symbol).",
                triggeredAtMs: nowMs
            ))
        }

        return triggered
    }
}
