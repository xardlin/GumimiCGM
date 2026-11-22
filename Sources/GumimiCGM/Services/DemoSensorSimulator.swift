import Foundation
import SibionicsKit

public final class DemoSensorSimulator {
    public struct TraceSample {
        public let index: Int
        public let rawMmol: Double
        public let tempC: Double
    }

    private var samples: [TraceSample] = []
    private var cursor = 0
    private var syntheticOverrideMmol: Double?

    public init() {
        loadBundledTrace()
    }

    private func loadBundledTrace() {
        let url = Bundle.main.url(forResource: "demo_sibionics_trace", withExtension: "csv")
            ?? Bundle.main.url(forResource: "demo_sibionics_trace", withExtension: "csv", subdirectory: "Demo")
        if let url, let text = try? String(contentsOf: url, encoding: .utf8) {
            let lines = text.split(whereSeparator: \.isNewline).dropFirst()
            for line in lines {
                let cols = line.split(separator: ",")
                guard cols.count >= 9,
                      let idx = Int(cols[0]),
                      let cal = Double(cols[2]),
                      let chem = Double(cols[8]),
                      let sens = Double(cols[5]) else { continue }
                let rawApprox = max(2.2, min(22.0, chem * sens))
                let temp = 33.2 + sin(Double(idx) * 0.03) * 0.4
                samples.append(TraceSample(index: idx, rawMmol: rawApprox > 0 ? rawApprox : cal, tempC: temp))
            }
        }
        if samples.isEmpty {
            // Fallback smooth physiological curve if bundle resource absent in test harness
            for idx in 1...480 {
                let wave = 6.2 + 2.1 * sin(Double(idx) * 0.055) + 0.9 * cos(Double(idx) * 0.019)
                samples.append(TraceSample(index: idx, rawMmol: max(3.2, wave), tempC: 33.4))
            }
        }
    }

    public func triggerHypoNextTicks() {
        syntheticOverrideMmol = 3.2
    }

    public func clearOverride() {
        syntheticOverrideMmol = nil
    }

    public func seedInitialDemoHistory(sensorId: String, nowMs: Int64) -> (sensor: SensorRecord, readings: [GlucoseReading], journal: [JournalEntry]) {
        let startMs = nowMs - Int64(21 * 24 + 20) * 3_600_000 // Day 21, 20h wear so auto-reset window is near!
        let sensor = SensorRecord(
            sensorId: sensorId,
            variant: .sibionics2,
            displayName: "Демо 硅基轻享 • P225",
            bleName: "P2250671014A",
            blePeripheralUUID: "",
            macAddress: "D4:90:12:4A:81:C3",
            shortCode: "0316015A",
            probeCode: "DEMO2VCZUQPSHD",
            sensitivity: 1.20,
            calibrationOffsetMmol: 0.0,
            firstStartedMs: startMs,
            epochStartedMs: startMs,
            sessionEpoch: 0,
            lastIndex: 300,
            autoResetDays: 22,
            isActive: true
        )

        let bridge = SibionicsAlgorithmBridge(variant: .sibionics2, sensitivity: 1.20)
        var readings: [GlucoseReading] = []
        // Seed last 24 hours at 5-min + last 3 hours at 1-min resolution
        let totalMin = 24 * 60
        let baseTs = nowMs - Int64(totalMin) * 60_000
        var prevMgdl = 115.0
        for m in 1...totalMin {
            let ts = baseTs + Int64(m) * 60_000
            let sampleIdx = m % max(samples.count, 1)
            let raw = m < (totalMin - 180)
                ? (6.4 + 2.2 * sin(Double(m) * 0.018) + 0.8 * cos(Double(m) * 0.045))
                : samples[sampleIdx].rawMmol
            let temp = 33.3 + 0.3 * sin(Double(m) * 0.02)
            let mmol = bridge.processMinuteSample(rawMmol: raw, temperatureC: temp, index: m, mode: .replay, applyUserCalibration: false)
            let mgdl = mmol * GlucoseUnit.mgdlPerMmol
            let rate = (mgdl - prevMgdl)
            prevMgdl = mgdl
            readings.append(
                GlucoseReading(
                    sensorId: sensorId,
                    sessionEpoch: 0,
                    minuteIndex: m,
                    timestampMs: ts,
                    glucoseMgdl: mgdl,
                    rawMgdl: raw * GlucoseUnit.mgdlPerMmol,
                    temperatureC: temp,
                    trend: TrendArrow.fromRate(mgdlPerMin: rate),
                    rateMgdlPerMin: rate,
                    isBackfill: m < totalMin
                )
            )
        }
        cursor = totalMin

        let journal: [JournalEntry] = [
            JournalEntry(timestampMs: nowMs - 4 * 3600_000, carbsGrams: 42, carbSpeed: .medium, insulinUnits: 4.5, insulinProfile: .rapidNovoHumalog, note: "Обед (демо)"),
            JournalEntry(timestampMs: nowMs - 40 * 60_000, carbsGrams: 15, carbSpeed: .fast, insulinUnits: 1.5, insulinProfile: .rapidNovoHumalog, note: "Перекус (демо)")
        ]
        return (sensor, readings, journal)
    }

    public func nextSample(bridge: SibionicsAlgorithmBridge, sensor: SensorRecord, timestampMs: Int64, prevMgdl: Double?) -> GlucoseReading {
        cursor += 1
        let nextIndex = max(sensor.lastIndex + 1, 1)
        let rawMmol: Double
        if let ov = syntheticOverrideMmol {
            rawMmol = ov
            syntheticOverrideMmol = ov < 3.6 ? (ov + 0.15) : nil
        } else {
            let s = samples[cursor % max(samples.count, 1)]
            rawMmol = s.rawMmol
        }
        let temp = 33.4
        let mmol = bridge.processMinuteSample(rawMmol: rawMmol, temperatureC: temp, index: nextIndex, mode: .live, applyUserCalibration: true)
        let mgdl = mmol * GlucoseUnit.mgdlPerMmol
        let rate = prevMgdl.map { mgdl - $0 } ?? 0.0
        return GlucoseReading(
            sensorId: sensor.sensorId,
            sessionEpoch: sensor.sessionEpoch,
            minuteIndex: nextIndex,
            timestampMs: timestampMs,
            glucoseMgdl: mgdl,
            rawMgdl: rawMmol * GlucoseUnit.mgdlPerMmol,
            temperatureC: temp,
            trend: TrendArrow.fromRate(mgdlPerMin: rate),
            rateMgdlPerMin: rate,
            isBackfill: false
        )
    }
}
