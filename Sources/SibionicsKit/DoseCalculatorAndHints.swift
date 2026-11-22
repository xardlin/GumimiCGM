import Foundation

public struct InsulinSuggestion: Equatable, Sendable {
    public let foodInsulinUnits: Double
    public let correctionInsulinUnits: Double
    public let activeInsulinCreditUnits: Double
    public let totalInsulinUnits: Double

    public init(
        foodInsulinUnits: Double,
        correctionInsulinUnits: Double,
        activeInsulinCreditUnits: Double,
        totalInsulinUnits: Double
    ) {
        self.foodInsulinUnits = foodInsulinUnits
        self.correctionInsulinUnits = correctionInsulinUnits
        self.activeInsulinCreditUnits = activeInsulinCreditUnits
        self.totalInsulinUnits = totalInsulinUnits
    }
}

public enum JournalDoseCalculator {
    public static func effectiveFoodCarbs(
        carbsGrams: Double?,
        proteinGrams: Double?,
        fatGrams: Double?,
        macrosEnabled: Bool
    ) -> Double? {
        let carbs = (carbsGrams ?? 0.0).isFinite ? max(carbsGrams ?? 0.0, 0.0) : 0.0
        guard macrosEnabled else {
            return carbs > 0.0 ? carbs : nil
        }
        let protein = (proteinGrams ?? 0.0).isFinite ? max(proteinGrams ?? 0.0, 0.0) : 0.0
        let fat = (fatGrams ?? 0.0).isFinite ? max(fatGrams ?? 0.0, 0.0) : 0.0
        // Warsaw FPU equivalent: (protein*4 + fat*9) / 100 kcal -> 10g equivalent carbs per 100 kcal
        let fpuCarbs = ((protein * 4.0 + fat * 9.0) / 100.0) * 10.0
        let total = carbs + fpuCarbs
        return total > 0.0 ? total : nil
    }

    public static func insulinForCarbs(
        carbsGrams: Double?,
        proteinGrams: Double? = nil,
        fatGrams: Double? = nil,
        macrosEnabled: Bool = false,
        glucoseMgdl: Double?,
        carbRatioGramsPerUnit: Double,
        isfMgdlPerUnit: Double,
        targetMgdl: Double,
        activeInsulinUnits: Double
    ) -> InsulinSuggestion? {
        guard carbRatioGramsPerUnit.isFinite, carbRatioGramsPerUnit > 0 else { return nil }
        guard let foodCarbs = effectiveFoodCarbs(
            carbsGrams: carbsGrams,
            proteinGrams: proteinGrams,
            fatGrams: fatGrams,
            macrosEnabled: macrosEnabled
        ) else { return nil }

        let food = foodCarbs / carbRatioGramsPerUnit
        guard let rawCorr = correctionUnits(
            glucoseMgdl: glucoseMgdl,
            isfMgdlPerUnit: isfMgdlPerUnit,
            targetMgdl: targetMgdl
        ) else { return nil }

        let iob = (activeInsulinUnits.isFinite && activeInsulinUnits > 0) ? activeInsulinUnits : 0.0
        let credit = min(rawCorr, iob)
        let correction = max(0.0, rawCorr - credit)
        let roundedTotal = max(0.5, ((food + correction) / 0.5).rounded() * 0.5)
        return InsulinSuggestion(
            foodInsulinUnits: food,
            correctionInsulinUnits: correction,
            activeInsulinCreditUnits: credit,
            totalInsulinUnits: roundedTotal
        )
    }

    public static func carbsCoveredByInsulin(
        insulinUnits: Double?,
        glucoseMgdl: Double?,
        carbRatioGramsPerUnit: Double,
        isfMgdlPerUnit: Double,
        targetMgdl: Double,
        activeInsulinUnits: Double
    ) -> Double? {
        guard let insulin = insulinUnits, insulin.isFinite, insulin > 0 else { return nil }
        guard carbRatioGramsPerUnit.isFinite, carbRatioGramsPerUnit > 0 else { return nil }
        guard let rawCorr = correctionUnits(
            glucoseMgdl: glucoseMgdl,
            isfMgdlPerUnit: isfMgdlPerUnit,
            targetMgdl: targetMgdl
        ) else { return nil }
        let iob = (activeInsulinUnits.isFinite && activeInsulinUnits > 0) ? activeInsulinUnits : 0.0
        let correction = max(0.0, rawCorr - min(rawCorr, iob))
        let carbs = max(0.0, insulin - correction) * carbRatioGramsPerUnit
        let rounded = (carbs / 5.0).rounded() * 5.0
        return rounded >= 5.0 ? rounded : nil
    }

    private static func correctionUnits(
        glucoseMgdl: Double?,
        isfMgdlPerUnit: Double,
        targetMgdl: Double
    ) -> Double? {
        guard let glucoseMgdl else { return 0.0 }
        guard glucoseMgdl.isFinite, glucoseMgdl > 0,
              isfMgdlPerUnit.isFinite, isfMgdlPerUnit > 0,
              targetMgdl.isFinite, targetMgdl > 0 else { return nil }
        return max(0.0, (glucoseMgdl - targetMgdl) / isfMgdlPerUnit)
    }
}

public enum StateDoseHintKind: String, Codable, Sendable {
    case carbs
    case insulin
}

public struct StateDoseHint: Equatable, Sendable {
    public let kind: StateDoseHintKind
    public let amount: Double
    public let targetMgdl: Double
    public let minutesAhead: Int?

    public init(kind: StateDoseHintKind, amount: Double, targetMgdl: Double, minutesAhead: Int? = nil) {
        self.kind = kind
        self.amount = amount
        self.targetMgdl = targetMgdl
        self.minutesAhead = minutesAhead
    }

    public func formattedRu(unit: GlucoseUnit) -> String {
        let tgt = unit.format(mgdl: targetMgdl)
        switch kind {
        case .carbs:
            if let m = minutesAhead, m > 0 {
                return "Подсказка: ~\(Int(amount)) г углеводов (ниже \(tgt) через ~\(m) мин)"
            }
            return "Подсказка: ~\(Int(amount)) г быстрых углеводов (цель \(tgt))"
        case .insulin:
            return String(format: "Подсказка: коррекция %.1f Ед (к цели %@ %@)", amount, tgt, unit.labelRu)
        }
    }
}

/// Asymmetric state-based dose hint (exact port of JugglucoNG `StateDoseHint.kt`).
/// Carbs side rounds UP to cover hypo risk; insulin side computes ONLY on current reading and rounds DOWN to 0.5U pen step.
public enum StateDoseHintCalculator {
    public static let horizonMinutesMin = 30
    public static let horizonMinutesMax = 60
    public static let horizonMinutesDefault = 45

    private static let trendWindowMs: Int64 = 30 * 60_000
    private static let trendMinSamples = 3
    private static let trendMinSpanMinutes = 10.0
    private static let fallFloorMgdlPerMin = 0.3
    private static let stagnantMgdlPerMin = -0.2
    private static let riseMinSpanMinutes = 20.0
    private static let hysteresisMgdl = 20.0
    private static let inRangeCorrectionMarginMgdl = 25.0
    private static let minCarbsGrams = 5.0
    private static let penStepUnits = 0.5

    public static func evaluate(
        history: [GlucoseReading],
        targetHighMgdl: Double,
        doseTargetMgdl: Double,
        iobUnits: Double,
        isfMgdlPerUnit: Double,
        carbRatioGramsPerUnit: Double,
        horizonMinutes: Int = horizonMinutesDefault,
        correctInRange: Bool = false,
        nowMs: Int64,
        maxReadingAgeMs: Int64 = 15 * 60_000
    ) -> StateDoseHint? {
        let valid = history.filter { $0.timestampMs > 0 && $0.glucoseMgdl.isFinite && $0.glucoseMgdl > 5.0 }.sorted { $0.timestampMs < $1.timestampMs }
        guard let latest = valid.last else { return nil }
        guard nowMs >= latest.timestampMs, (nowMs - latest.timestampMs) <= maxReadingAgeMs else { return nil }
        guard doseTargetMgdl.isFinite, doseTargetMgdl > 0,
              isfMgdlPerUnit.isFinite, isfMgdlPerUnit > 0,
              iobUnits.isFinite, iobUnits >= 0 else { return nil }

        let currentMgdl = latest.glucoseMgdl
        if abs(currentMgdl - doseTargetMgdl) <= hysteresisMgdl { return nil }

        guard let tr = computeTrend(valid: valid, latestTs: latest.timestampMs) else { return nil }

        if tr.slopeMgdlPerMin <= -fallFloorMgdlPerMin {
            if risingOverFiveMinutes(valid: valid, latest: latest) { return nil }
            guard iobUnits > 0, carbRatioGramsPerUnit.isFinite, carbRatioGramsPerUnit > 0 else { return nil }
            let horizon = Double(min(max(horizonMinutes, horizonMinutesMin), horizonMinutesMax))
            let minutesAhead = currentMgdl <= doseTargetMgdl ? 0.0 : (doseTargetMgdl - currentMgdl) / tr.slopeMgdlPerMin
            guard minutesAhead.isFinite, minutesAhead >= 0, minutesAhead <= horizon else { return nil }
            let expectedLow = currentMgdl + tr.slopeMgdlPerMin * horizon
            let riseNeeded = doseTargetMgdl - expectedLow
            guard riseNeeded > 0 else { return nil }
            let grams = ceil((riseNeeded / isfMgdlPerUnit) * carbRatioGramsPerUnit)
            guard grams.isFinite, grams >= minCarbsGrams else { return nil }
            return StateDoseHint(kind: .carbs, amount: grams, targetMgdl: doseTargetMgdl, minutesAhead: Int(minutesAhead.rounded()))
        }

        guard targetHighMgdl.isFinite else { return nil }
        guard tr.spanMinutes >= riseMinSpanMinutes else { return nil }
        guard tr.slopeMgdlPerMin >= stagnantMgdlPerMin else { return nil }

        if currentMgdl <= targetHighMgdl {
            if !correctInRange { return nil }
            if currentMgdl <= doseTargetMgdl + inRangeCorrectionMarginMgdl { return nil }
        }

        let neededUnits = (currentMgdl - doseTargetMgdl) / isfMgdlPerUnit - iobUnits
        guard neededUnits.isFinite, neededUnits > 0 else { return nil }
        let units = floor(neededUnits / penStepUnits + 1e-4) * penStepUnits
        guard units >= penStepUnits else { return nil }
        return StateDoseHint(kind: .insulin, amount: units, targetMgdl: doseTargetMgdl, minutesAhead: nil)
    }

    private static func risingOverFiveMinutes(valid: [GlucoseReading], latest: GlucoseReading) -> Bool {
        let cutoff = latest.timestampMs - 5 * 60_000
        guard let recent5m = valid.last(where: { $0.timestampMs <= cutoff && (latest.timestampMs - $0.timestampMs) <= 10 * 60_000 }) else {
            return false
        }
        return (latest.glucoseMgdl - recent5m.glucoseMgdl) > 4.0
    }

    private static func computeTrend(valid: [GlucoseReading], latestTs: Int64) -> (slopeMgdlPerMin: Double, spanMinutes: Double)? {
        let cutoff = latestTs - trendWindowMs
        let win = valid.filter { $0.timestampMs >= cutoff && $0.timestampMs <= latestTs }
        guard win.count >= trendMinSamples, let first = win.first, let last = win.last else { return nil }
        let spanMinutes = Double(last.timestampMs - first.timestampMs) / 60_000.0
        guard spanMinutes >= trendMinSpanMinutes else { return nil }

        let xs = win.map { Double($0.timestampMs - first.timestampMs) / 60_000.0 }
        let ys = win.map { $0.glucoseMgdl }
        let ws = win.map { r -> Double in
            let ageMin = Double(latestTs - r.timestampMs) / 60_000.0
            return 0.5 + 0.5 * (1.0 - min(ageMin / 30.0, 1.0))
        }
        let sumW = ws.reduce(0, +)
        guard sumW > 0 else { return nil }
        let xMean = zip(ws, xs).reduce(0.0) { $0 + $1.0 * $1.1 } / sumW
        let yMean = zip(ws, ys).reduce(0.0) { $0 + $1.0 * $1.1 } / sumW
        var num = 0.0, den = 0.0
        for i in win.indices {
            let dx = xs[i] - xMean
            num += ws[i] * dx * (ys[i] - yMean)
            den += ws[i] * dx * dx
        }
        guard den > 1e-6 else { return nil }
        return (num / den, spanMinutes)
    }
}

public enum ForecastLowSuppression {
    public static func cobCoversLow(
        projectedMgdl: Double,
        thresholdMgdl: Double,
        cobGrams: Double,
        carbRatioGramsPerUnit: Double,
        isfMgdlPerUnit: Double
    ) -> Bool {
        guard cobGrams.isFinite, cobGrams > 0,
              carbRatioGramsPerUnit.isFinite, carbRatioGramsPerUnit > 0,
              isfMgdlPerUnit.isFinite, isfMgdlPerUnit > 0,
              projectedMgdl.isFinite, thresholdMgdl.isFinite, thresholdMgdl > 0 else {
            return false
        }
        let shortfallMgdl = max(0.0, thresholdMgdl - projectedMgdl)
        let remainingRiseMgdl = (cobGrams / carbRatioGramsPerUnit) * isfMgdlPerUnit
        return remainingRiseMgdl >= shortfallMgdl
    }
}

public final class ForecastLowConfidencePolicy {
    public enum Decision: String, Equatable, Sendable {
        case noCandidate
        case confirming
        case nearThreshold
        case imminent
        case insulinSupported
        case confirmed

        public var eligible: Bool {
            switch self {
            case .noCandidate, .confirming: return false
            case .nearThreshold, .imminent, .insulinSupported, .confirmed: return true
            }
        }
    }

    private static let minConfirmationMs: Int64 = 60_000
    private static let maxReadingGapMs: Int64 = 6 * 60_000
    private static let nearThresholdMgdl: Double = 15.0
    private static let urgentMinutes: Double = 10.0

    private var lastReadingTimeMs: Int64 = 0
    private var previousValueMgdl: Double = .nan
    private var firstCandidateTimeMs: Int64 = 0
    private var candidates: Int = 0

    public init() {}

    public func reset() {
        previousValueMgdl = .nan
        firstCandidateTimeMs = 0
        candidates = 0
    }

    public func evaluate(
        currentMgdl: Double,
        thresholdMgdl: Double,
        projectedMgdl: Double,
        rateMgdlPerMin: Double,
        readingTimeMs: Int64,
        nowMs: Int64,
        iobUnits: Double = 0.0,
        isfMgdlPerUnit: Double = 0.0
    ) -> Decision {
        guard currentMgdl.isFinite, thresholdMgdl.isFinite, thresholdMgdl > 0,
              projectedMgdl.isFinite,
              currentMgdl >= thresholdMgdl, projectedMgdl <= thresholdMgdl,
              rateMgdlPerMin <= -0.25,
              readingTimeMs > 0, nowMs >= readingTimeMs, (nowMs - readingTimeMs) <= Self.maxReadingGapMs else {
            reset()
            return .noCandidate
        }
        if readingTimeMs < lastReadingTimeMs {
            reset()
            return .noCandidate
        }
        if readingTimeMs > lastReadingTimeMs {
            if (readingTimeMs - lastReadingTimeMs) > Self.maxReadingGapMs ||
               (previousValueMgdl.isFinite && currentMgdl > previousValueMgdl) {
                reset()
            }
            lastReadingTimeMs = readingTimeMs
            previousValueMgdl = currentMgdl
            if candidates == 0 { firstCandidateTimeMs = readingTimeMs }
            candidates += 1
        }

        let distance = currentMgdl - thresholdMgdl
        if distance <= Self.nearThresholdMgdl { return .nearThreshold }
        if distance / (-rateMgdlPerMin) <= Self.urgentMinutes { return .imminent }

        let insulinEffect = iobUnits * isfMgdlPerUnit
        if iobUnits > 0, isfMgdlPerUnit > 0, insulinEffect >= max(10.0, distance * 0.5) {
            return .insulinSupported
        }

        if candidates >= 2 && (readingTimeMs - firstCandidateTimeMs) >= Self.minConfirmationMs {
            return .confirmed
        }
        return .confirming
    }
}
