import Foundation

/// Personal ML CGM forecaster (1:1 port of JugglucoNG `AdaptiveGlucoseForecast.kt`):
/// Ridge regression per 5-minute horizon (5..120m) over 8 CGM trajectory & circadian features.
public final class AdaptiveHistory: Sendable {
    public static let minuteMs: Int64 = 60_000

    public let times: [Int64]
    public let mgdl: [Double]
    public let segment: [Int]
    public let maxGapMs: Int64
    private let prefix: [Double]

    public var count: Int { times.count }

    public init(times: [Int64], mgdl: [Double], segment: [Int]) {
        precondition(times.count == mgdl.count && times.count == segment.count)
        self.times = times
        self.mgdl = mgdl
        self.segment = segment

        var gaps: [Int64] = []
        if times.count > 1 {
            gaps.reserveCapacity(times.count - 1)
            for i in 1..<times.count {
                let d = times[i] - times[i - 1]
                if d > 0 { gaps.append(d) }
            }
        }
        gaps.sort()
        let cadence = gaps.isEmpty ? 5 * AdaptiveHistory.minuteMs : gaps[gaps.count / 2]
        self.maxGapMs = max(6 * AdaptiveHistory.minuteMs, Int64(Double(cadence) * 2.5))

        var sums = [Double](repeating: 0.0, count: times.count + 1)
        for i in 0..<times.count {
            sums[i + 1] = sums[i] + mgdl[i]
        }
        self.prefix = sums
    }

    public static func fromReadings(_ readings: [GlucoseReading]) -> AdaptiveHistory {
        let sorted = readings.sorted { $0.timestampMs < $1.timestampMs }
        var keptTimes: [Int64] = []
        var keptMgdl: [Double] = []
        var keptSegments: [Int] = []
        keptTimes.reserveCapacity(sorted.count)
        keptMgdl.reserveCapacity(sorted.count)
        keptSegments.reserveCapacity(sorted.count)

        var segmentId = -1
        var lastKey: String?
        for r in sorted {
            let v = r.glucoseMgdl
            guard v.isFinite, v >= 10.0, v <= 700.0, r.timestampMs > 0 else { continue }
            if let last = keptTimes.last, last == r.timestampMs { continue }
            let key = "\(r.sensorId)|\(r.sessionEpoch)"
            if segmentId < 0 || key != lastKey {
                segmentId += 1
                lastKey = key
            }
            keptTimes.append(r.timestampMs)
            keptMgdl.append(v)
            keptSegments.append(segmentId)
        }
        return AdaptiveHistory(times: keptTimes, mgdl: keptMgdl, segment: keptSegments)
    }

    public func indexAtOrBefore(_ t: Int64) -> Int {
        var lo = 0
        var hi = times.count - 1
        var found = -1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            if times[mid] <= t {
                found = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return found
    }

    public func valueAt(_ t: Int64, segmentId: Int) -> Double {
        let i = indexAtOrBefore(t)
        guard i >= 0, segment[i] == segmentId else { return .nan }
        if times[i] == t { return mgdl[i] }
        guard i + 1 < times.count, segment[i + 1] == segmentId else { return .nan }
        let t0 = times[i]
        let t1 = times[i + 1]
        guard t1 - t0 <= maxGapMs else { return .nan }
        return mgdl[i] + (mgdl[i + 1] - mgdl[i]) * (Double(t - t0) / Double(t1 - t0))
    }

    public func continuous(fromMs: Int64, toMs: Int64, segmentId: Int) -> Bool {
        let first = indexAtOrBefore(fromMs)
        let last = indexAtOrBefore(toMs)
        guard first >= 0, last >= first else { return false }
        for i in first...last {
            if segment[i] != segmentId { return false }
            if i > first && (times[i] - times[i - 1]) > maxGapMs { return false }
        }
        return true
    }

    public func meanBetween(fromMs: Int64, toMs: Int64) -> Double {
        let hi = indexAtOrBefore(toMs)
        guard hi >= 0 else { return .nan }
        let lo = indexAtOrBefore(fromMs - 1) + 1
        guard lo <= hi else { return .nan }
        return (prefix[hi + 1] - prefix[lo]) / Double(hi + 1 - lo)
    }
}

public struct AdaptiveForecastModel: Codable, Equatable, Sendable {
    public let version: Int
    public let trainedAtMs: Int64
    public let horizons: [Int]
    public let means: [Double]
    public let scales: [Double]
    public let weights: [[Double]?]
    public let trainingRows: Int
    public let trainingDays: Double
    public let holdoutRmse: Double
    public let holdoutPersistenceRmse: Double

    public var reliable: Bool {
        if !holdoutRmse.isFinite || !holdoutPersistenceRmse.isFinite { return true }
        return holdoutRmse <= holdoutPersistenceRmse * AdaptiveGlucoseForecast.reliabilityMargin
    }

    public func encodeString() -> String {
        let hStr = horizons.map(String.init).joined(separator: ",")
        let mStr = means.map { String($0) }.joined(separator: ",")
        let sStr = scales.map { String($0) }.joined(separator: ",")
        let wStr = weights.map { arr -> String in
            guard let arr else { return "-" }
            return arr.map { String($0) }.joined(separator: ",")
        }.joined(separator: ";")
        return "\(version)|\(trainedAtMs)|\(hStr)|\(mStr)|\(sStr)|\(wStr)|\(trainingRows)|\(trainingDays)|\(holdoutRmse)|\(holdoutPersistenceRmse)"
    }

    public static func decodeString(_ encoded: String?) -> AdaptiveForecastModel? {
        guard let parts = encoded?.split(separator: "|", omittingEmptySubsequences: false), parts.count == 10 else {
            return nil
        }
        guard let ver = Int(parts[0]), ver == AdaptiveGlucoseForecast.modelVersion,
              let trainedAt = Int64(parts[1]),
              let rows = Int(parts[6]),
              let days = Double(parts[7]),
              let hRmse = Double(parts[8]),
              let pRmse = Double(parts[9]) else { return nil }

        let horizons = parts[2].split(separator: ",").compactMap { Int($0) }
        let means = parts[3].split(separator: ",").compactMap { Double($0) }
        let scales = parts[4].split(separator: ",").compactMap { Double($0) }
        let weightStrs = parts[5].split(separator: ";", omittingEmptySubsequences: false)
        let weights: [[Double]?] = weightStrs.map { tok in
            tok == "-" ? nil : tok.split(separator: ",").compactMap { Double($0) }
        }

        guard horizons.count == weights.count,
              means.count == AdaptiveGlucoseForecast.featuresCount,
              scales.count == AdaptiveGlucoseForecast.featuresCount else {
            return nil
        }
        return AdaptiveForecastModel(
            version: ver,
            trainedAtMs: trainedAt,
            horizons: horizons,
            means: means,
            scales: scales,
            weights: weights,
            trainingRows: rows,
            trainingDays: days,
            holdoutRmse: hRmse,
            holdoutPersistenceRmse: pRmse
        )
    }
}

public enum AdaptiveGlucoseForecast {
    public static let modelVersion = 1
    public static let featuresCount = 8
    public static let horizons: [Int] = (1...24).map { $0 * 5 }
    public static let defaultMinTrainingRows = 576 // 2 days on 5m grid
    public static let trainingWindowDays = 28
    public static let holdoutDays = 2
    public static let minDaysForHoldout = 4.0
    public static let reliabilityMargin = 1.02

    private static let lambda = 1.0
    private static let minuteMs: Int64 = 60_000
    private static let gridMs: Int64 = 5 * 60_000
    private static let dayMs: Int64 = 24 * 60 * 60_000

    public static func features(history: AdaptiveHistory, t: Int64, timeZone: TimeZone = .current) -> [Double]? {
        let i = history.indexAtOrBefore(t)
        guard i >= 0 else { return nil }
        let seg = history.segment[i]
        let v0 = history.valueAt(t, segmentId: seg)
        let v5 = history.valueAt(t - 5 * minuteMs, segmentId: seg)
        let v15 = history.valueAt(t - 15 * minuteMs, segmentId: seg)
        let v30 = history.valueAt(t - 30 * minuteMs, segmentId: seg)
        let v60 = history.valueAt(t - 60 * minuteMs, segmentId: seg)
        let mean24 = history.meanBetween(fromMs: t - dayMs, toMs: t)
        guard v0.isFinite, v5.isFinite, v15.isFinite, v30.isFinite, v60.isFinite, mean24.isFinite else { return nil }
        guard history.continuous(fromMs: t - 60 * minuteMs, toMs: t, segmentId: seg) else { return nil }

        let offsetMs = Int64(timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(t) / 1000.0))) * 1000
        let localMod = (((t + offsetMs) % dayMs) + dayMs) % dayMs
        let tod = 2.0 * Double.pi * (Double(localMod) / Double(dayMs))
        return [
            v0 - v5,
            v0 - v15,
            v0 - v30,
            v0 - v60,
            v0 - mean24,
            v0,
            sin(tod),
            cos(tod),
        ]
    }

    public static func fit(
        history: AdaptiveHistory,
        nowMs: Int64,
        timeZone: TimeZone = .current,
        minTrainingRows: Int = defaultMinTrainingRows
    ) -> AdaptiveForecastModel? {
        guard history.count > 0 else { return nil }
        let first = max(history.times[0] + 60 * minuteMs, nowMs - Int64(trainingWindowDays) * dayMs)
        let mod = ((first % gridMs) + gridMs) % gridMs
        var t = first - mod + gridMs
        let last = nowMs - Int64(horizons[0]) * minuteMs

        var rowTimes: [Int64] = []
        var rowFeatures: [[Double]] = []
        var targetsByHorizon = [[Double]](repeating: [], count: horizons.count)

        while t <= last {
            if let f = features(history: history, t: t, timeZone: timeZone) {
                let seg = history.segment[history.indexAtOrBefore(t)]
                let level = f[5]
                rowTimes.append(t)
                rowFeatures.append(f)
                for k in horizons.indices {
                    let targetTs = t + Int64(horizons[k]) * minuteMs
                    let y = targetTs > nowMs ? Double.nan : (history.valueAt(targetTs, segmentId: seg) - level)
                    targetsByHorizon[k].append(y)
                }
            }
            t += gridMs
        }

        let k30 = horizons.firstIndex(of: 30) ?? 5
        let valid30 = targetsByHorizon[k30].filter(\.isFinite).count
        guard valid30 >= minTrainingRows, let firstTime = rowTimes.first else { return nil }
        let spanDays = Double(nowMs - firstTime) / Double(dayMs)

        var holdoutRmse = Double.nan
        var holdoutPersistenceRmse = Double.nan
        if spanDays >= minDaysForHoldout {
            let cut = nowMs - Int64(holdoutDays) * dayMs
            let maxHorizonMs = Int64(horizons.last ?? 120) * minuteMs
            let trainMask = rowTimes.map { $0 + maxHorizonMs <= cut }
            let earlyMin = max(minTrainingRows / 2, 120)
            if let early = solve(times: rowTimes, features: rowFeatures, targets: targetsByHorizon, mask: trainMask, minRows: earlyMin) {
                var sse = 0.0
                var ssePersist = 0.0
                var n = 0
                for r in rowTimes.indices where rowTimes[r] >= cut {
                    let target = targetsByHorizon[k30][r]
                    guard target.isFinite, let pred = early.predictDelta(rowFeatures[r], k30) else { continue }
                    sse += (pred - target) * (pred - target)
                    ssePersist += target * target
                    n += 1
                }
                if n >= 60 {
                    holdoutRmse = sqrt(sse / Double(n))
                    holdoutPersistenceRmse = sqrt(ssePersist / Double(n))
                }
            }
        }

        let allMask = [Bool](repeating: true, count: rowTimes.count)
        guard let full = solve(times: rowTimes, features: rowFeatures, targets: targetsByHorizon, mask: allMask, minRows: minTrainingRows) else {
            return nil
        }
        return AdaptiveForecastModel(
            version: modelVersion,
            trainedAtMs: nowMs,
            horizons: horizons,
            means: full.means,
            scales: full.scales,
            weights: full.weights,
            trainingRows: valid30,
            trainingDays: spanDays,
            holdoutRmse: holdoutRmse,
            holdoutPersistenceRmse: holdoutPersistenceRmse
        )
    }

    public static func forecastPoints(
        model: AdaptiveForecastModel,
        history: AdaptiveHistory,
        originReading: GlucoseReading,
        maxHorizonMinutes: Int = 60,
        timeZone: TimeZone = .current
    ) -> [GlucoseForecastPoint] {
        guard let f = features(history: history, t: originReading.timestampMs, timeZone: timeZone) else { return [] }
        let fitted = Fitted(means: model.means, scales: model.scales, weights: model.weights)
        let origin = originReading.glucoseMgdl

        var out: [GlucoseForecastPoint] = [
            GlucoseForecastPoint(
                timestampMs: originReading.timestampMs,
                valueMgdl: origin,
                lowerMgdl: origin,
                upperMgdl: origin,
                confidence: 1.0,
                unclampedMgdl: origin
            )
        ]

        for k in model.horizons.indices {
            let mins = model.horizons[k]
            if mins > maxHorizonMinutes { break }
            guard let delta = fitted.predictDelta(f, k) else { continue }
            let raw = origin + delta
            let clamped = min(max(raw, 18.0), 540.0)
            let halfBand = 2.4 * sqrt(Double(mins))
            let conf = min(max(0.90 - 0.55 * sqrt(Double(mins) / 120.0), 0.22), 0.90)
            out.append(
                GlucoseForecastPoint(
                    timestampMs: originReading.timestampMs + Int64(mins) * minuteMs,
                    valueMgdl: clamped,
                    lowerMgdl: min(max(clamped - halfBand, 18.0), 540.0),
                    upperMgdl: min(max(clamped + halfBand, 18.0), 540.0),
                    confidence: conf,
                    unclampedMgdl: raw
                )
            )
        }
        return out
    }

    public static func gaussianSolve(_ a: [[Double]], _ b: [Double]) -> [Double] {
        let n = b.count
        var m = [[Double]](repeating: [Double](repeating: 0.0, count: n + 1), count: n)
        for i in 0..<n {
            for j in 0..<n { m[i][j] = a[i][j] }
            m[i][n] = b[i]
        }

        for col in 0..<n {
            var pivot = col
            var maxVal = abs(m[col][col])
            for r in (col + 1)..<n where abs(m[r][col]) > maxVal {
                maxVal = abs(m[r][col])
                pivot = r
            }
            if pivot != col { m.swapAt(col, pivot) }
            let p = m[col][col]
            if abs(p) < 1e-12 { continue }
            for r in (col + 1)..<n {
                let factor = m[r][col] / p
                for c in col...n {
                    m[r][c] -= factor * m[col][c]
                }
            }
        }

        var x = [Double](repeating: 0.0, count: n)
        for r in stride(from: n - 1, through: 0, by: -1) {
            var s = m[r][n]
            for c in (r + 1)..<n {
                s -= m[r][c] * x[c]
            }
            x[r] = abs(m[r][r]) < 1e-12 ? 0.0 : (s / m[r][r])
        }
        return x
    }

    private struct Fitted {
        let means: [Double]
        let scales: [Double]
        let weights: [[Double]?]

        func predictDelta(_ f: [Double], _ k: Int) -> Double? {
            guard k >= 0, k < weights.count, let w = weights[k] else { return nil }
            var y = w[0]
            for c in 0..<AdaptiveGlucoseForecast.featuresCount {
                y += w[c + 1] * (f[c] - means[c]) / scales[c]
            }
            return y
        }
    }

    private static func solve(
        times: [Int64],
        features: [[Double]],
        targets: [[Double]],
        mask: [Bool],
        minRows: Int
    ) -> Fitted? {
        let used = times.indices.filter { mask[$0] }
        guard !used.isEmpty else { return nil }
        var means = [Double](repeating: 0.0, count: featuresCount)
        var scales = [Double](repeating: 1.0, count: featuresCount)

        for c in 0..<featuresCount {
            let m = used.reduce(0.0) { $0 + features[$1][c] } / Double(used.count)
            let varSum = used.reduce(0.0) { acc, r in let d = features[r][c] - m; return acc + d * d } / Double(used.count)
            let sd = sqrt(varSum)
            means[c] = m
            scales[c] = sd > 1e-9 ? sd : 1.0
        }

        var weights = [[Double]?](repeating: nil, count: horizons.count)
        for k in horizons.indices {
            let tCol = targets[k]
            let ok = used.filter { tCol[$0].isFinite }
            guard ok.count >= minRows else { continue }
            let yMean = ok.reduce(0.0) { $0 + tCol[$1] } / Double(ok.count)

            var a = [[Double]](repeating: [Double](repeating: 0.0, count: featuresCount), count: featuresCount)
            var b = [Double](repeating: 0.0, count: featuresCount)
            var x = [Double](repeating: 0.0, count: featuresCount)

            for r in ok {
                for c in 0..<featuresCount {
                    x[c] = (features[r][c] - means[c]) / scales[c]
                }
                let y = tCol[r] - yMean
                for i in 0..<featuresCount {
                    b[i] += x[i] * y
                    for j in 0..<featuresCount {
                        a[i][j] += x[i] * x[j]
                    }
                }
            }
            for i in 0..<featuresCount { a[i][i] += lambda }
            let coef = gaussianSolve(a, b)
            weights[k] = [yMean] + coef
        }

        guard weights.contains(where: { $0 != nil }) else { return nil }
        return Fitted(means: means, scales: scales, weights: weights)
    }
}
