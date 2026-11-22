import Foundation

public struct RecordedForecastSnapshot: Codable, Equatable, Sendable {
    public let originTimestampMs: Int64
    public let sensorId: String
    public let originMgdl: Double
    public let std15Mgdl: Double?
    public let std30Mgdl: Double?
    public let std60Mgdl: Double?
    public let ml15Mgdl: Double?
    public let ml30Mgdl: Double?
    public let ml60Mgdl: Double?

    public init(
        originTimestampMs: Int64,
        sensorId: String,
        originMgdl: Double,
        std15Mgdl: Double? = nil,
        std30Mgdl: Double? = nil,
        std60Mgdl: Double? = nil,
        ml15Mgdl: Double? = nil,
        ml30Mgdl: Double? = nil,
        ml60Mgdl: Double? = nil
    ) {
        self.originTimestampMs = originTimestampMs
        self.sensorId = sensorId
        self.originMgdl = originMgdl
        self.std15Mgdl = std15Mgdl
        self.std30Mgdl = std30Mgdl
        self.std60Mgdl = std60Mgdl
        self.ml15Mgdl = ml15Mgdl
        self.ml30Mgdl = ml30Mgdl
        self.ml60Mgdl = ml60Mgdl
    }
}

public struct HorizonAccuracyMetrics: Equatable, Identifiable, Sendable {
    public var id: Int { horizonMinutes }
    public let horizonMinutes: Int
    public let count: Int
    public let maeMgdl: Double
    public let rmseMgdl: Double
    public let biasMgdl: Double
    public let persistenceMaeMgdl: Double
    public let clarkeABPercent: Double
}

public struct ForecastAccuracySummary: Equatable, Sendable {
    public let standardHorizons: [HorizonAccuracyMetrics]
    public let personalMlHorizons: [HorizonAccuracyMetrics]
    public let paired30Count: Int
    public let paired30StdMaeMgdl: Double?
    public let paired30MlMaeMgdl: Double?
    public let paired30PersistenceMaeMgdl: Double?

    public static let empty = ForecastAccuracySummary(
        standardHorizons: [],
        personalMlHorizons: [],
        paired30Count: 0,
        paired30StdMaeMgdl: nil,
        paired30MlMaeMgdl: nil,
        paired30PersistenceMaeMgdl: nil
    )
}

/// Evaluates recorded forecasts against actual subsequent readings on the same sensor
/// (port of JugglucoNG `PredictionAccuracy.kt` — never comparing across different sensors or >20m gaps).
public enum PredictionAccuracyTracker {
    private static let minuteMs: Int64 = 60_000
    public static let evaluatedHorizons = [15, 30, 60]

    private struct SensorSeries {
        let times: [Int64]
        let mgdl: [Double]
        let maxGapMs: Int64

        init(readings: [GlucoseReading]) {
            let sorted = readings
                .filter { $0.glucoseMgdl.isFinite && $0.glucoseMgdl > 18.0 && $0.timestampMs > 0 }
                .sorted { $0.timestampMs < $1.timestampMs }
            self.times = sorted.map(\.timestampMs)
            self.mgdl = sorted.map(\.glucoseMgdl)

            var gaps: [Int64] = []
            if times.count > 1 {
                for i in 1..<times.count {
                    let g = times[i] - times[i - 1]
                    if g > 0 { gaps.append(g) }
                }
            }
            gaps.sort()
            let cadence = gaps.isEmpty ? 5 * PredictionAccuracyTracker.minuteMs : gaps[gaps.count / 2]
            self.maxGapMs = min(max(6 * PredictionAccuracyTracker.minuteMs, Int64(Double(cadence) * 2.5)), 20 * PredictionAccuracyTracker.minuteMs)
        }

        func valueAt(_ targetMs: Int64) -> Double? {
            guard !times.isEmpty else { return nil }
            var lo = 0
            var hi = times.count - 1
            var i = -1
            while lo <= hi {
                let mid = (lo + hi) >> 1
                if times[mid] <= targetMs {
                    i = mid
                    lo = mid + 1
                } else {
                    hi = mid - 1
                }
            }
            guard i >= 0 else { return nil }
            if times[i] == targetMs { return mgdl[i] }
            guard i + 1 < times.count else { return nil }
            let t0 = times[i]
            let t1 = times[i + 1]
            guard (t1 - t0) <= maxGapMs else { return nil }
            let frac = Double(targetMs - t0) / Double(t1 - t0)
            return mgdl[i] + (mgdl[i + 1] - mgdl[i]) * frac
        }
    }

    public static func evaluate(
        snapshots: [RecordedForecastSnapshot],
        readings: [GlucoseReading]
    ) -> ForecastAccuracySummary {
        guard !snapshots.isEmpty, !readings.isEmpty else { return .empty }
        let grouped = Dictionary(grouping: readings, by: \.sensorId).mapValues { SensorSeries(readings: $0) }

        func computeMetrics(isMl: Bool) -> [HorizonAccuracyMetrics] {
            var list: [HorizonAccuracyMetrics] = []
            for h in evaluatedHorizons {
                var absErrSum = 0.0
                var sqErrSum = 0.0
                var biasSum = 0.0
                var persSum = 0.0
                var clarkeOk = 0
                var count = 0

                for snap in snapshots {
                    let predOpt: Double?
                    switch (isMl, h) {
                    case (false, 15): predOpt = snap.std15Mgdl
                    case (false, 30): predOpt = snap.std30Mgdl
                    case (false, 60): predOpt = snap.std60Mgdl
                    case (true, 15): predOpt = snap.ml15Mgdl
                    case (true, 30): predOpt = snap.ml30Mgdl
                    case (true, 60): predOpt = snap.ml60Mgdl
                    default: predOpt = nil
                    }
                    guard let pred = predOpt, pred.isFinite,
                          let series = grouped[snap.sensorId],
                          let actual = series.valueAt(snap.originTimestampMs + Int64(h) * minuteMs) else {
                        continue
                    }
                    let err = pred - actual
                    absErrSum += abs(err)
                    sqErrSum += err * err
                    biasSum += err
                    persSum += abs(snap.originMgdl - actual)
                    if abs(err) <= max(15.0, 0.20 * actual) {
                        clarkeOk += 1
                    }
                    count += 1
                }

                if count > 0 {
                    let n = Double(count)
                    list.append(
                        HorizonAccuracyMetrics(
                            horizonMinutes: h,
                            count: count,
                            maeMgdl: absErrSum / n,
                            rmseMgdl: sqrt(sqErrSum / n),
                            biasMgdl: biasSum / n,
                            persistenceMaeMgdl: persSum / n,
                            clarkeABPercent: Double(clarkeOk) / n * 100.0
                        )
                    )
                }
            }
            return list
        }

        // Paired +30m comparison on identical timestamps where both Standard & ML predicted
        var pairedCount = 0
        var pStd = 0.0
        var pMl = 0.0
        var pPers = 0.0
        for snap in snapshots {
            guard let s30 = snap.std30Mgdl, s30.isFinite,
                  let m30 = snap.ml30Mgdl, m30.isFinite,
                  let series = grouped[snap.sensorId],
                  let actual = series.valueAt(snap.originTimestampMs + 30 * minuteMs) else {
                continue
            }
            pStd += abs(s30 - actual)
            pMl += abs(m30 - actual)
            pPers += abs(snap.originMgdl - actual)
            pairedCount += 1
        }

        return ForecastAccuracySummary(
            standardHorizons: computeMetrics(isMl: false),
            personalMlHorizons: computeMetrics(isMl: true),
            paired30Count: pairedCount,
            paired30StdMaeMgdl: pairedCount > 0 ? (pStd / Double(pairedCount)) : nil,
            paired30MlMaeMgdl: pairedCount > 0 ? (pMl / Double(pairedCount)) : nil,
            paired30PersistenceMaeMgdl: pairedCount > 0 ? (pPers / Double(pairedCount)) : nil
        )
    }
}
