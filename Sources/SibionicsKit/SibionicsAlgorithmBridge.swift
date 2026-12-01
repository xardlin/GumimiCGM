import Foundation
import CSibionicsEngine

public enum SibionicsAlgorithmFeedMode: Sendable {
    case live
    case replay
}

public struct SibionicsSensorObservation: Equatable, Sendable {
    public let calibratedMmol: Double
    public let chemicalMmol: Double
    public let sensorStateCompensationMmol: Double
    public let qualityFlags: Int
    public let factorySensitivity: Double
    public let activeSensitivity: Double
    public let sensorAgeMinutes: Int
    public let family: Int

    public init(
        calibratedMmol: Double,
        chemicalMmol: Double,
        sensorStateCompensationMmol: Double,
        qualityFlags: Int,
        factorySensitivity: Double,
        activeSensitivity: Double,
        sensorAgeMinutes: Int,
        family: Int
    ) {
        self.calibratedMmol = calibratedMmol
        self.chemicalMmol = chemicalMmol
        self.sensorStateCompensationMmol = sensorStateCompensationMmol
        self.qualityFlags = qualityFlags
        self.factorySensitivity = factorySensitivity
        self.activeSensitivity = activeSensitivity
        self.sensorAgeMinutes = sensorAgeMinutes
        self.family = family
    }
}

public final class SibionicsAlgorithmBridge {
    private let lock = NSLock()
    private var variant: SibionicsVariant
    private var decodedSensitivity: Float
    private var v116State = SibionicsV116AState()
    private var v115State = SibionicsV115GState()
    private var liveDeltaMmol: Float = .nan
    private var replayDeltaMmol: Float = .nan
    public var calibrationOffsetMmol: Double = 0.0

    public init(variant: SibionicsVariant = .sibionics2, sensitivity: Double = 1.27) {
        self.variant = variant
        self.decodedSensitivity = Float(sensitivity.isFinite ? sensitivity : 1.27)
        sib_v116a_init(&v116State, self.decodedSensitivity)
        sib_v115g_init(&v115State, self.decodedSensitivity)
    }

    public func configure(variant: SibionicsVariant, sensitivity: Double, forceReset: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        let norm = Float(sensitivity.isFinite ? sensitivity : 1.27)
        if !forceReset && self.variant == variant && norm.bitPattern == self.decodedSensitivity.bitPattern {
            return
        }
        self.variant = variant
        self.decodedSensitivity = norm
        sib_v116a_init(&v116State, norm)
        sib_v115g_init(&v115State, norm)
        liveDeltaMmol = .nan
        replayDeltaMmol = .nan
    }

    public func resetForNewEpoch() {
        lock.lock()
        defer { lock.unlock() }
        sib_v116a_reset(&v116State)
        sib_v115g_reset(&v115State)
        liveDeltaMmol = .nan
        replayDeltaMmol = .nan
    }

    /// Raw C-level call without 1-minute delta wrapper (used for exact JugglucoNG golden hash/replay tests).
    public func processCoreExact(rawMmol: Float, temperatureC: Float, index: Int) -> Float? {
        lock.lock()
        defer { lock.unlock() }
        let safeIndex = Int32(max(0, min(index, Int(Int32.max))))
        var out: Float = 0
        if variant.usesV116AAlgorithm {
            return sib_v116a_process(&v116State, rawMmol, temperatureC, safeIndex, &out) ? out : nil
        } else {
            return sib_v115g_process(&v115State, rawMmol, temperatureC, safeIndex, &out) ? out : nil
        }
    }

    /// Driver-facing 1-minute output matching `SibionicsAlgorithmContext` (`LIVE` / `REPLAY` delta carry) + optional user fingerstick calibration.
    public func processMinuteSample(
        rawMmol: Double,
        temperatureC: Double,
        index: Int,
        mode: SibionicsAlgorithmFeedMode,
        applyUserCalibration: Bool = true
    ) -> Double {
        lock.lock()
        defer { lock.unlock() }
        let safeIndex = Int32(max(0, min(index, Int(Int32.max))))
        let rawF = Float(rawMmol)
        let tempF = Float(temperatureC)
        var out: Float = 0
        let hasExact: Bool
        if variant.usesV116AAlgorithm {
            hasExact = sib_v116a_process(&v116State, rawF, tempF, safeIndex, &out)
        } else {
            hasExact = sib_v115g_process(&v115State, rawF, tempF, safeIndex, &out)
        }
        let candidate: Float? = hasExact ? out : nil
        let baseMmol: Float
        switch mode {
        case .live:
            baseMmol = liveValue(rawMmol: rawF, candidate: candidate)
        case .replay:
            baseMmol = replayValue(rawMmol: rawF, candidate: candidate)
        }
        let calibrated = applyUserCalibration ? (Double(baseMmol) + calibrationOffsetMmol) : Double(baseMmol)
        let clamped = min(max(calibrated, 1.0), 40.0)
        return (clamped * 10.0).rounded() / 10.0
    }

    public func stateHashHex() -> String {
        lock.lock()
        defer { lock.unlock() }
        if variant.usesV116AAlgorithm {
            return String(format: "%016llx", sib_v116a_state_hash(&v116State))
        }
        return ""
    }

    public func latestSensorObservation() -> SibionicsSensorObservation? {
        lock.lock()
        defer { lock.unlock() }
        if variant.usesV116AAlgorithm {
            guard v116State.has_observation else { return nil }
            let o = v116State.latest_observation
            return SibionicsSensorObservation(
                calibratedMmol: Double(o.calibrated_mmol),
                chemicalMmol: Double(o.chemical_mmol),
                sensorStateCompensationMmol: Double(o.sensor_state_compensation_mmol),
                qualityFlags: Int(o.quality_flags),
                factorySensitivity: Double(o.factory_sensitivity),
                activeSensitivity: Double(o.active_sensitivity),
                sensorAgeMinutes: Int(o.sensor_age_minutes),
                family: Int(o.family)
            )
        } else {
            guard v115State.has_observation else { return nil }
            let o = v115State.latest_observation
            return SibionicsSensorObservation(
                calibratedMmol: Double(o.calibrated_mmol),
                chemicalMmol: Double(o.chemical_mmol),
                sensorStateCompensationMmol: Double(o.sensor_state_compensation_mmol),
                qualityFlags: Int(o.quality_flags),
                factorySensitivity: Double(o.factory_sensitivity),
                activeSensitivity: Double(o.active_sensitivity),
                sensorAgeMinutes: Int(o.sensor_age_minutes),
                family: Int(o.family)
            )
        }
    }

    public func snapshotData() -> Data? {
        lock.lock()
        defer { lock.unlock() }
        if variant.usesV116AAlgorithm {
            var buf = [UInt8](repeating: 0, count: Int(SIB_V116A_SNAPSHOT_SIZE))
            let written = sib_v116a_snapshot(&v116State, &buf, buf.count)
            guard written > 0 else { return nil }
            return encodeWrapper(family: 116, coreData: Data(buf.prefix(written)))
        } else {
            var buf = [UInt8](repeating: 0, count: Int(SIB_V115G_MAX_SNAPSHOT_SIZE))
            let written = sib_v115g_snapshot(&v115State, &buf, buf.count)
            guard written > 0 else { return nil }
            return encodeWrapper(family: 115, coreData: Data(buf.prefix(written)))
        }
    }

    @discardableResult
    public func restoreData(_ data: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard data.count > 16 else { return false }
        let bytes = Array(data)
        let magic = readI32BE(bytes, 0)
        guard magic == 0x474D_3131 else { return false } // "GM11"
        let family = readI32BE(bytes, 4)
        let expectedFamily = variant.usesV116AAlgorithm ? 116 : 115
        guard family == expectedFamily else { return false }
        let ld = Float(bitPattern: UInt32(bitPattern: readI32BE(bytes, 8)))
        let rd = Float(bitPattern: UInt32(bitPattern: readI32BE(bytes, 12)))
        let coreSlice = Array(bytes.dropFirst(16))
        let ok: Bool
        if family == 116 {
            ok = coreSlice.withUnsafeBufferPointer { ptr in
                sib_v116a_restore(&v116State, decodedSensitivity, ptr.baseAddress, coreSlice.count)
            }
        } else {
            ok = coreSlice.withUnsafeBufferPointer { ptr in
                sib_v115g_restore(&v115State, decodedSensitivity, ptr.baseAddress, coreSlice.count)
            }
        }
        if ok {
            liveDeltaMmol = ld
            replayDeltaMmol = rd
        }
        return ok
    }

    private func encodeWrapper(family: Int32, coreData: Data) -> Data {
        var out = Data()
        appendI32BE(&out, 0x474D_3131)
        appendI32BE(&out, family)
        appendI32BE(&out, Int32(bitPattern: liveDeltaMmol.bitPattern))
        appendI32BE(&out, Int32(bitPattern: replayDeltaMmol.bitPattern))
        out.append(coreData)
        return out
    }

    private func liveValue(rawMmol: Float, candidate: Float?) -> Float {
        if let c = candidate, isUsableCandidate(c) {
            liveDeltaMmol = c - rawMmol
            return c
        }
        let delta: Float
        if isUsableDelta(liveDeltaMmol) {
            delta = liveDeltaMmol
        } else if isUsableDelta(replayDeltaMmol) {
            delta = replayDeltaMmol
        } else {
            return nativeRound(rawMmol)
        }
        liveDeltaMmol = delta
        return nativeRound(rawMmol + delta)
    }

    private func replayValue(rawMmol: Float, candidate: Float?) -> Float {
        if let c = candidate, isUsableCandidate(c) {
            let delta = c - rawMmol
            replayDeltaMmol = delta
            liveDeltaMmol = delta
            return c
        }
        if isUsableDelta(replayDeltaMmol) {
            return nativeRound(rawMmol + replayDeltaMmol)
        }
        return nativeRound(rawMmol)
    }

    private func isUsableCandidate(_ candidate: Float) -> Bool {
        candidate.isFinite && candidate > 1.0 && candidate <= 50.0
    }

    private func isUsableDelta(_ delta: Float) -> Bool {
        delta.isFinite && abs(delta) < 40.0
    }

    private func nativeRound(_ value: Float) -> Float {
        guard value.isFinite else { return .nan }
        let scaled = value * 10.0
        let rounded = value >= 0.0 ? (scaled + 0.5) : scaled
        return Float(Int(rounded)) / 10.0
    }

    private func appendI32BE(_ data: inout Data, _ v: Int32) {
        let u = UInt32(bitPattern: v)
        data.append(UInt8((u >> 24) & 0xFF))
        data.append(UInt8((u >> 16) & 0xFF))
        data.append(UInt8((u >> 8) & 0xFF))
        data.append(UInt8(u & 0xFF))
    }

    private func readI32BE(_ bytes: [UInt8], _ off: Int) -> Int32 {
        let u = (UInt32(bytes[off]) << 24) |
                (UInt32(bytes[off + 1]) << 16) |
                (UInt32(bytes[off + 2]) << 8) |
                UInt32(bytes[off + 3])
        return Int32(bitPattern: u)
    }
}
