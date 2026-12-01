import Foundation

public enum CalibrationWeightMode: String, CaseIterable, Codable, Sendable {
    case fresh = "fresh"
    case balanced = "balanced"
    case stable = "stable"

    public var titleRu: String {
        switch self {
        case .fresh: return "Свежие (быстрая адаптация)"
        case .balanced: return "Сбалансированный"
        case .stable: return "Стабильный (плавный)"
        }
    }
}

public struct CalibrationPoint: Equatable, Sendable {
    public let sensorMmol: Double
    public let referenceMmol: Double
    public let timestampMs: Int64
    public let isEnabled: Bool

    public init(sensorMmol: Double, referenceMmol: Double, timestampMs: Int64, isEnabled: Bool = true) {
        self.sensorMmol = sensorMmol
        self.referenceMmol = referenceMmol
        self.timestampMs = timestampMs
        self.isEnabled = isEnabled
    }
}

public struct CalibrationComputation: Equatable, Sendable {
    public let predictionMmol: Double
    public let slope: Double?
    public let intercept: Double?
    public let offsetMmol: Double
    public let confidence: Double
}

public enum CalibrationMath {
    private static let hourMs = 3_600_000.0
    public static let referenceBlendWindowMs: Int64 = 30 * 60_000

    public static func resolvePoints(
        allPoints: [CalibrationPoint],
        atTimestampMs targetMs: Int64,
        lockPastHistory: Bool = true
    ) -> [CalibrationPoint] {
        let enabled = allPoints.filter { $0.isEnabled && $0.sensorMmol.isFinite && $0.referenceMmol.isFinite && $0.sensorMmol > 0.5 && $0.referenceMmol > 0.5 }
        guard lockPastHistory else { return enabled }
        return enabled.filter { $0.timestampMs <= targetMs }
    }

    public static func saneWeightedOls(
        targetSensorMmol: Double,
        targetTimestampMs: Int64,
        points: [CalibrationPoint],
        weightMode: CalibrationWeightMode = .fresh
    ) -> CalibrationComputation {
        let valid = points.filter {
            $0.isEnabled && $0.sensorMmol.isFinite && $0.referenceMmol.isFinite &&
            $0.sensorMmol > 0.5 && $0.referenceMmol > 0.5
        }
        guard !valid.isEmpty else {
            return CalibrationComputation(predictionMmol: targetSensorMmol, slope: nil, intercept: nil, offsetMmol: 0.0, confidence: 0.0)
        }

        let newestTimestamp = valid.map(\.timestampMs).max() ?? targetTimestampMs
        let weights: [Double] = valid.map { p in
            var w = temporalWeight(
                pointTimestampMs: p.timestampMs,
                targetTimestampMs: targetTimestampMs,
                pastHalfLifeHours: 18.0,
                futureHalfLifeHours: 6.0,
                weightMode: weightMode
            )
            if p.timestampMs == newestTimestamp {
                w *= 1.25
            }
            return w
        }

        let model = weightedLinearModel(points: valid, weights: weights, slopeMin: 0.65, slopeMax: 1.35)
        let fallback = targetSensorMmol + weightedOffset(points: valid, weights: weights)
        let regression = model.map { $0.slope * targetSensorMmol + $0.intercept } ?? fallback

        let nearest = valid.min { a, b in
            let da = abs(a.sensorMmol - targetSensorMmol) + abs(Double(a.timestampMs - targetTimestampMs)) / hourMs
            let db = abs(b.sensorMmol - targetSensorMmol) + abs(Double(b.timestampMs - targetTimestampMs)) / hourMs
            return da < db
        }

        if let nearest {
            let dx = abs(nearest.sensorMmol - targetSensorMmol)
            let dtHours = abs(Double(nearest.timestampMs - targetTimestampMs)) / hourMs
            let snap = (1.0 / (1.0 + dx * 2.5)) * (1.0 / (1.0 + dtHours / 8.0)) * 0.25
            let anchor = targetSensorMmol + (nearest.referenceMmol - nearest.sensorMmol)
            let blended = min(max(regression * (1.0 - snap) + anchor * snap, 1.0), 40.0)
            let wSum = max(weights.reduce(0, +), 1e-6)
            let wMax = weights.max() ?? 0.0
            let confidence = min(max(wMax / wSum, 0.15), 1.0)
            return CalibrationComputation(
                predictionMmol: blended,
                slope: model?.slope,
                intercept: model?.intercept,
                offsetMmol: blended - targetSensorMmol,
                confidence: confidence
            )
        }

        let clamped = min(max(regression, 1.0), 40.0)
        return CalibrationComputation(
            predictionMmol: clamped,
            slope: model?.slope,
            intercept: model?.intercept,
            offsetMmol: clamped - targetSensorMmol,
            confidence: 0.5
        )
    }

    /// Eases each newly introduced fingerstick correction smoothly over the preceding 30 minutes
    /// so historical charts never show an unnatural vertical cliff at a calibration timestamp.
    public static func blendReferenceShiftsBackward(
        _ readings: inout [GlucoseReading],
        shifts: [(index: Int, shiftMgdl: Double)],
        windowMs: Int64 = CalibrationMath.referenceBlendWindowMs
    ) {
        guard !shifts.isEmpty, windowMs > 0 else { return }
        for (at, shiftMgdl) in shifts {
            guard at >= 0, at < readings.count, shiftMgdl.isFinite else { continue }
            let stickMs = readings[at].timestampMs
            var idx = at - 1
            while idx >= 0 {
                let beforeMs = stickMs - readings[idx].timestampMs
                if beforeMs >= windowMs { break }
                if beforeMs >= 0 {
                    let weight = 1.0 - Double(beforeMs) / Double(windowMs)
                    let eased = min(max(readings[idx].glucoseMgdl + shiftMgdl * weight, 18.0), 720.0)
                    readings[idx].glucoseMgdl = (eased * 10.0).rounded() / 10.0
                }
                idx -= 1
            }
        }
    }

    private static func temporalWeight(
        pointTimestampMs: Int64,
        targetTimestampMs: Int64,
        pastHalfLifeHours: Double,
        futureHalfLifeHours: Double,
        weightMode: CalibrationWeightMode
    ) -> Double {
        let deltaHours = Double(targetTimestampMs - pointTimestampMs) / hourMs
        let ageHours = abs(deltaHours)
        let baseHalfLife = deltaHours >= 0.0 ? pastHalfLifeHours : futureHalfLifeHours
        let scale: Double
        switch weightMode {
        case .fresh:
            scale = deltaHours >= 0.0 ? 0.45 : 0.65
        case .balanced:
            scale = 1.0
        case .stable:
            scale = deltaHours >= 0.0 ? 1.75 : 1.25
        }
        let halfLife = max(baseHalfLife * scale, 0.1)
        return pow(0.5, ageHours / halfLife)
    }

    private static func weightedOffset(points: [CalibrationPoint], weights: [Double]) -> Double {
        var sumW = 0.0
        var sumOff = 0.0
        for idx in points.indices {
            let w = max(weights[idx], 0.0)
            sumW += w
            sumOff += (points[idx].referenceMmol - points[idx].sensorMmol) * w
        }
        if sumW > 1e-9 { return sumOff / sumW }
        let diffs = points.map { $0.referenceMmol - $0.sensorMmol }
        return diffs.reduce(0, +) / Double(max(points.count, 1))
    }

    private static func weightedLinearModel(
        points: [CalibrationPoint],
        weights: [Double],
        slopeMin: Double,
        slopeMax: Double
    ) -> (slope: Double, intercept: Double)? {
        guard points.count >= 2, points.count == weights.count else { return nil }
        var sumW = 0.0, sumWX = 0.0, sumWY = 0.0, sumWXY = 0.0, sumWX2 = 0.0
        for idx in points.indices {
            let w = max(weights[idx], 0.0)
            let x = points[idx].sensorMmol
            let y = points[idx].referenceMmol
            sumW += w
            sumWX += w * x
            sumWY += w * y
            sumWXY += w * x * y
            sumWX2 += w * x * x
        }
        guard sumW > 1e-9 else { return nil }
        let den = sumW * sumWX2 - sumWX * sumWX
        guard abs(den) > 1e-6 else { return nil }
        let slope = min(max((sumW * sumWXY - sumWX * sumWY) / den, slopeMin), slopeMax)
        let intercept = (sumWY - slope * sumWX) / sumW
        guard slope.isFinite && intercept.isFinite else { return nil }
        return (slope, intercept)
    }
}

public struct SibionicsRebuiltEpoch: Sendable {
    public let readings: [GlucoseReading]
    public let snapshotData: Data?
    public let latestCalibrationOffsetMmol: Double
    public let calibrationAnchors: [CalibrationPoint]
}

public enum SibionicsSampleRebuilder {
    public static func rebuildEpoch(
        sensor: SensorRecord,
        epochReadings: [GlucoseReading],
        journalCalibrations: [JournalEntry],
        algorithmMode: SibionicsAlgorithmMode,
        weightMode: CalibrationWeightMode = .fresh
    ) -> SibionicsRebuiltEpoch {
        let sortedSource = epochReadings.sorted {
            if $0.minuteIndex != $1.minuteIndex { return $0.minuteIndex < $1.minuteIndex }
            return $0.timestampMs < $1.timestampMs
        }
        guard !sortedSource.isEmpty else {
            return SibionicsRebuiltEpoch(
                readings: [],
                snapshotData: nil,
                latestCalibrationOffsetMmol: sensor.calibrationOffsetMmol,
                calibrationAnchors: []
            )
        }

        let bridge = SibionicsAlgorithmBridge(variant: sensor.variant, sensitivity: sensor.sensitivity)
        let adaptiveFilter = SibionicsAdaptiveFilter()

        // 1) Replay raw samples through exact C99 driver, plus optional adaptive pre-filter
        var preCalSeries: [(source: GlucoseReading, baseMmol: Double, lowerMgdl: Double?, upperMgdl: Double?)] = []
        preCalSeries.reserveCapacity(sortedSource.count)
        for sample in sortedSource {
            let rawMmol = sample.rawMgdl / GlucoseUnit.mgdlPerMmol
            let stockMmol = bridge.processMinuteSample(
                rawMmol: rawMmol,
                temperatureC: sample.temperatureC,
                index: sample.minuteIndex,
                mode: .replay,
                applyUserCalibration: false
            )
            let obs = bridge.latestSensorObservation()
            var baseMmol = stockMmol
            var lowerMgdl: Double?
            var upperMgdl: Double?

            if algorithmMode == .adaptiveSmooth {
                let rawObsMmol: Double
                if let obs, obs.calibratedMmol.isFinite && obs.calibratedMmol > 1.0 && obs.calibratedMmol < 40.0 {
                    rawObsMmol = obs.calibratedMmol
                } else {
                    rawObsMmol = stockMmol
                }
                let filt = adaptiveFilter.update(
                    observationMmol: rawObsMmol,
                    minuteIndex: sample.minuteIndex,
                    temperatureC: sample.temperatureC,
                    impedance: sample.impedance,
                    qualityFlags: obs?.qualityFlags ?? 0
                )
                baseMmol = filt.mmol
                lowerMgdl = filt.lowerMmol * GlucoseUnit.mgdlPerMmol
                upperMgdl = filt.upperMmol * GlucoseUnit.mgdlPerMmol
            }
            preCalSeries.append((sample, baseMmol, lowerMgdl, upperMgdl))
        }

        let calEntries = journalCalibrations
            .filter { $0.isCalibration && ($0.fingerstickMgdl ?? 0) > 18.0 }
            .sorted { $0.timestampMs < $1.timestampMs }

        var pairedAnchors: [CalibrationPoint] = []
        for cal in calEntries {
            guard let refMgdl = cal.fingerstickMgdl else { continue }
            if let nearest = preCalSeries.min(by: { abs($0.source.timestampMs - cal.timestampMs) < abs($1.source.timestampMs - cal.timestampMs) }),
               abs(nearest.source.timestampMs - cal.timestampMs) <= 15 * 60_000 {
                pairedAnchors.append(
                    CalibrationPoint(
                        sensorMmol: nearest.baseMmol,
                        referenceMmol: refMgdl / GlucoseUnit.mgdlPerMmol,
                        timestampMs: cal.timestampMs,
                        isEnabled: true
                    )
                )
            }
        }

        var rebuilt: [GlucoseReading] = []
        rebuilt.reserveCapacity(preCalSeries.count)
        var shifts: [(index: Int, shiftMgdl: Double)] = []
        var prevOffsetMmol = 0.0
        var prevActiveCount = 0
        var latestOffsetMmol = 0.0

        for item in preCalSeries {
            let src = item.source
            var baseMmol = item.baseMmol
            var lowerMgdl = item.lowerMgdl
            var upperMgdl = item.upperMgdl

            if algorithmMode != .stockExact && !pairedAnchors.isEmpty {
                let active = CalibrationMath.resolvePoints(allPoints: pairedAnchors, atTimestampMs: src.timestampMs, lockPastHistory: true)
                if !active.isEmpty {
                    let comp = CalibrationMath.saneWeightedOls(
                        targetSensorMmol: baseMmol,
                        targetTimestampMs: src.timestampMs,
                        points: active,
                        weightMode: weightMode
                    )
                    if let l = lowerMgdl { lowerMgdl = max(18.0, l + comp.offsetMmol * GlucoseUnit.mgdlPerMmol) }
                    if let u = upperMgdl { upperMgdl = min(720.0, u + comp.offsetMmol * GlucoseUnit.mgdlPerMmol) }
                    baseMmol = comp.predictionMmol
                    latestOffsetMmol = comp.offsetMmol
                    if active.count > prevActiveCount {
                        let jumpMgdl = (comp.offsetMmol - prevOffsetMmol) * GlucoseUnit.mgdlPerMmol
                        if abs(jumpMgdl) > 1.0 {
                            shifts.append((index: rebuilt.count, shiftMgdl: jumpMgdl))
                        }
                        prevActiveCount = active.count
                    }
                    prevOffsetMmol = comp.offsetMmol
                }
            }

            let mgdl = (min(max(baseMmol, 1.0), 40.0) * GlucoseUnit.mgdlPerMmol * 10.0).rounded() / 10.0
            let recentTail = rebuilt.suffix(16).map { (timestampMs: $0.timestampMs, glucoseMgdl: $0.glucoseMgdl) }
            let rate = TrendArrow.smoothedRateMgdlPerMin(
                currentMgdl: mgdl,
                currentTimestampMs: src.timestampMs,
                recentPoints: recentTail
            )

            rebuilt.append(
                GlucoseReading(
                    sensorId: src.sensorId,
                    sessionEpoch: src.sessionEpoch,
                    minuteIndex: src.minuteIndex,
                    timestampMs: src.timestampMs,
                    glucoseMgdl: mgdl,
                    rawMgdl: src.rawMgdl,
                    temperatureC: src.temperatureC,
                    impedance: src.impedance,
                    lowerUncertaintyMgdl: lowerMgdl,
                    upperUncertaintyMgdl: upperMgdl,
                    trend: TrendArrow.fromRate(mgdlPerMin: rate),
                    rateMgdlPerMin: rate,
                    isBackfill: src.isBackfill
                )
            )
        }

        if algorithmMode != .stockExact && !shifts.isEmpty {
            CalibrationMath.blendReferenceShiftsBackward(&rebuilt, shifts: shifts)
            for i in 1..<rebuilt.count {
                let startIdx = max(0, i - 16)
                let recentTail = rebuilt[startIdx..<i].map { (timestampMs: $0.timestampMs, glucoseMgdl: $0.glucoseMgdl) }
                let r = TrendArrow.smoothedRateMgdlPerMin(
                    currentMgdl: rebuilt[i].glucoseMgdl,
                    currentTimestampMs: rebuilt[i].timestampMs,
                    recentPoints: recentTail
                )
                rebuilt[i].rateMgdlPerMin = r
                rebuilt[i].trend = TrendArrow.fromRate(mgdlPerMin: r)
            }
        }

        return SibionicsRebuiltEpoch(
            readings: rebuilt,
            snapshotData: bridge.snapshotData(),
            latestCalibrationOffsetMmol: latestOffsetMmol,
            calibrationAnchors: pairedAnchors
        )
    }
}
