import Foundation

public struct GlucoseForecastPoint: Equatable, Identifiable, Sendable {
    public var id: Int64 { timestampMs }
    public let timestampMs: Int64
    public let valueMgdl: Double
    public let lowerMgdl: Double
    public let upperMgdl: Double
    public let confidence: Double
    public let unclampedMgdl: Double

    public init(
        timestampMs: Int64,
        valueMgdl: Double,
        lowerMgdl: Double,
        upperMgdl: Double,
        confidence: Double,
        unclampedMgdl: Double
    ) {
        self.timestampMs = timestampMs
        self.valueMgdl = valueMgdl
        self.lowerMgdl = lowerMgdl
        self.upperMgdl = upperMgdl
        self.confidence = confidence
        self.unclampedMgdl = unclampedMgdl
    }
}

public struct ActiveTreatmentSummary: Equatable, Sendable {
    public let iobUnits: Double
    public let cobGrams: Double

    public init(iobUnits: Double, cobGrams: Double) {
        self.iobUnits = iobUnits
        self.cobGrams = cobGrams
    }
}

public enum GlucoseTreatmentCurves {
    public static func linearProgress(startMs: Int64, durationMinutes: Double, atMs: Int64) -> Double {
        guard atMs > startMs else { return 0.0 }
        let elapsedMinutes = Double(atMs - startMs) / 60_000.0
        return min(max(elapsedMinutes / max(durationMinutes, 1.0), 0.0), 1.0)
    }

    public static func mealProgress(startMs: Int64, durationMinutes: Double, atMs: Int64) -> Double {
        let x = linearProgress(startMs: startMs, durationMinutes: durationMinutes, atMs: atMs)
        return x * x * (3.0 - 2.0 * x)
    }

    public static func carbAbsorptionMinutes(grams: Double, absorptionGramsPerHour: Double) -> Double {
        min(max((grams / max(absorptionGramsPerHour, 5.0)) * 60.0, 30.0), 360.0)
    }

    public static func carbRiseMgdl(
        grams: Double,
        startMs: Int64,
        baselineMs: Int64,
        atMs: Int64,
        absorptionMinutes: Double,
        carbRatioGramsPerUnit: Double,
        isfMgdlPerUnit: Double
    ) -> Double {
        guard grams > 0 else { return 0.0 }
        let totalRise = (grams / max(carbRatioGramsPerUnit, 1.0)) * isfMgdlPerUnit
        return totalRise * (
            mealProgress(startMs: startMs, durationMinutes: absorptionMinutes, atMs: atMs) -
            mealProgress(startMs: startMs, durationMinutes: absorptionMinutes, atMs: baselineMs)
        )
    }

    public static func cumulativeCurveFraction(
        curveMinutes: [Int],
        curveActivity: [Double],
        doseTimestampMs: Int64,
        atMs: Int64
    ) -> Double {
        let size = min(curveMinutes.count, curveActivity.count)
        guard size >= 2, atMs > doseTimestampMs else { return 0.0 }
        let elapsedMinutes = max(Double(atMs - doseTimestampMs) / 60_000.0, 0.0)
        let total = integrate(minutes: curveMinutes, activity: curveActivity, size: size, upToMinute: Double(curveMinutes[size - 1]))
        guard total > 0.0001 else { return 0.0 }
        return min(max(integrate(minutes: curveMinutes, activity: curveActivity, size: size, upToMinute: elapsedMinutes) / total, 0.0), 1.0)
    }

    private static func integrate(minutes: [Int], activity: [Double], size: Int, upToMinute: Double) -> Double {
        guard size >= 2, upToMinute > Double(minutes[0]) else { return 0.0 }
        var area = 0.0
        for index in 0..<(size - 1) {
            let startMin = Double(minutes[index])
            let endMin = Double(minutes[index + 1])
            if upToMinute <= startMin { break }
            let segEnd = min(upToMinute, endMin)
            let segWidth = segEnd - startMin
            if segWidth <= 0 { continue }
            let fullWidth = max(endMin - startMin, 1.0)
            let endFrac = min(max((segEnd - startMin) / fullWidth, 0.0), 1.0)
            let segEndAct = activity[index] + (activity[index + 1] - activity[index]) * endFrac
            area += ((activity[index] + segEndAct) * 0.5) * segWidth
            if upToMinute <= endMin { break }
        }
        return area
    }
}

public enum GlucoseForecastEngine {
    public static let slopeWindowMs: Int64 = 45 * 60 * 1000
    public static let slopeMaxSamples = 10
    public static let maxStaleAgeMs: Int64 = 10 * 60 * 1000

    public static func activeSummary(
        atMs: Int64,
        journal: [JournalEntry]
    ) -> ActiveTreatmentSummary {
        var iob = 0.0
        var cob = 0.0
        for entry in journal {
            if let units = entry.insulinUnits, units > 0, entry.insulinProfile != .basal {
                let frac = GlucoseTreatmentCurves.cumulativeCurveFraction(
                    curveMinutes: entry.insulinProfile.curveMinutes,
                    curveActivity: entry.insulinProfile.curveActivity,
                    doseTimestampMs: entry.timestampMs,
                    atMs: atMs
                )
                iob += max(0.0, units * (1.0 - frac))
            }
            if let grams = entry.carbsGrams, grams > 0 {
                let dur = GlucoseTreatmentCurves.carbAbsorptionMinutes(
                    grams: grams,
                    absorptionGramsPerHour: entry.carbSpeed.absorptionGramsPerHour
                )
                let absorbed = GlucoseTreatmentCurves.mealProgress(
                    startMs: entry.timestampMs,
                    durationMinutes: dur,
                    atMs: atMs
                )
                cob += max(0.0, grams * (1.0 - absorbed))
            }
        }
        return ActiveTreatmentSummary(iobUnits: iob, cobGrams: cob)
    }

    public static func simulate(
        readings: [GlucoseReading],
        journal: [JournalEntry],
        nowMs: Int64,
        horizonMinutes: Int = 60,
        stepMinutes: Int = 5,
        targetLowMgdl: Double = 3.9 * 18.0,
        targetHighMgdl: Double = 10.0 * 18.0,
        isfMgdlPerUnit: Double = 2.5 * 18.0,
        carbRatioGramsPerUnit: Double = 10.0,
        ignoreStaleGate: Bool = false
    ) -> [GlucoseForecastPoint] {
        let valid = readings.filter { $0.glucoseMgdl.isFinite && $0.glucoseMgdl > 1.8 }
        guard valid.count >= 2, let baseline = valid.last else { return [] }
        guard baseline.timestampMs > 0 else { return [] }
        if !ignoreStaleGate && (nowMs - baseline.timestampMs) > maxStaleAgeMs {
            return []
        }

        let baselineTime = baseline.timestampMs
        let steps = min(max(stepMinutes, 3), 15)
        let horizon = min(max(horizonMinutes, 30), 180)
        let targetCenter = (targetLowMgdl + targetHighMgdl) * 0.5

        func journalDeltaAt(_ timestampMs: Int64) -> Double {
            var delta = 0.0
            for entry in journal {
                if let grams = entry.carbsGrams, grams > 0 {
                    let dur = GlucoseTreatmentCurves.carbAbsorptionMinutes(
                        grams: grams,
                        absorptionGramsPerHour: entry.carbSpeed.absorptionGramsPerHour
                    )
                    delta += GlucoseTreatmentCurves.carbRiseMgdl(
                        grams: grams,
                        startMs: entry.timestampMs,
                        baselineMs: baselineTime,
                        atMs: timestampMs,
                        absorptionMinutes: dur,
                        carbRatioGramsPerUnit: carbRatioGramsPerUnit,
                        isfMgdlPerUnit: isfMgdlPerUnit
                    )
                }
                if let units = entry.insulinUnits, units > 0, entry.insulinProfile != .basal {
                    let atFrac = GlucoseTreatmentCurves.cumulativeCurveFraction(
                        curveMinutes: entry.insulinProfile.curveMinutes,
                        curveActivity: entry.insulinProfile.curveActivity,
                        doseTimestampMs: entry.timestampMs,
                        atMs: timestampMs
                    )
                    let baseFrac = GlucoseTreatmentCurves.cumulativeCurveFraction(
                        curveMinutes: entry.insulinProfile.curveMinutes,
                        curveActivity: entry.insulinProfile.curveActivity,
                        doseTimestampMs: entry.timestampMs,
                        atMs: baselineTime
                    )
                    delta -= units * isfMgdlPerUnit * (atFrac - baseFrac)
                }
            }
            return delta
        }

        let maxSlopeMgdlPerMin = 3.0 // ~0.167 mmol/L/min
        let rawSlope = residualSlopePerMin(
            readings: valid,
            baselineTimeMs: baselineTime,
            modeledDeltaAt: journalDeltaAt
        )
        let slope = min(max(rawSlope, -maxSlopeMgdlPerMin), maxSlopeMgdlPerMin)

        let lowClamp = 18.0
        let highClamp = 540.0
        var points: [GlucoseForecastPoint] = [
            GlucoseForecastPoint(
                timestampMs: baselineTime,
                valueMgdl: baseline.glucoseMgdl,
                lowerMgdl: baseline.glucoseMgdl,
                upperMgdl: baseline.glucoseMgdl,
                confidence: 1.0,
                unclampedMgdl: baseline.glucoseMgdl
            )
        ]

        var minute = steps
        while minute <= horizon {
            let ts = baselineTime + Int64(minute) * 60_000
            let mf = Double(minute)
            let trend = slope * mf * exp(-mf / 70.0)
            let settling = (targetCenter - baseline.glucoseMgdl) * (1.0 - exp(-mf / 240.0)) * 0.18
            let projected = baseline.glucoseMgdl + trend + settling + journalDeltaAt(ts)
            let progress = mf / Double(horizon)
            let confidence = min(max(0.88 - 0.62 * sqrt(progress), 0.18), 0.88)
            // Spread widens smoothly with sqrt(horizonMinutes): ~14 mg/dL (0.8 mmol) at +30m, ~20 mg/dL (1.1 mmol) at +60m
            let halfBand = 2.6 * sqrt(mf) * (1.0 + min(abs(slope) * 0.25, 0.5))
            let clamped = min(max(projected, lowClamp), highClamp)
            points.append(
                GlucoseForecastPoint(
                    timestampMs: ts,
                    valueMgdl: clamped,
                    lowerMgdl: min(max(clamped - halfBand, lowClamp), highClamp),
                    upperMgdl: min(max(clamped + halfBand, lowClamp), highClamp),
                    confidence: confidence,
                    unclampedMgdl: projected
                )
            )
            minute += steps
        }

        return points
    }

    private static func residualSlopePerMin(
        readings: [GlucoseReading],
        baselineTimeMs: Int64,
        modeledDeltaAt: (Int64) -> Double
    ) -> Double {
        let recent = Array(
            readings
                .reversed()
                .filter { $0.timestampMs <= baselineTimeMs && (baselineTimeMs - $0.timestampMs) <= slopeWindowMs }
                .prefix(slopeMaxSamples)
                .reversed()
        )
        guard recent.count >= 2 else { return 0.0 }
        let firstTime = recent[0].timestampMs
        let xs = recent.map { Double($0.timestampMs - firstTime) / 60_000.0 }
        let ys = recent.map { $0.glucoseMgdl - modeledDeltaAt($0.timestampMs) }
        let xMean = xs.reduce(0, +) / Double(xs.count)
        let yMean = ys.reduce(0, +) / Double(ys.count)
        var num = 0.0
        var den = 0.0
        for i in recent.indices {
            let dx = xs[i] - xMean
            num += dx * (ys[i] - yMean)
            den += dx * dx
        }
        return den > 0.001 ? (num / den) : 0.0
    }
}
