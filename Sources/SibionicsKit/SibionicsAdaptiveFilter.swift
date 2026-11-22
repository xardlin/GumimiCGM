import Foundation

/// Probabilistic artifact-rejecting filter inspired by JugglucoNG Adaptive V2.
/// Replaces noisy sharp jumps or single-minute compression/BLE spikes without adding an artificial low floor,
/// and provides a 90% credible interval around the glucose trace.
public final class SibionicsAdaptiveFilter {
    public struct Output: Equatable, Sendable {
        public let mmol: Double
        public let lowerMmol: Double
        public let upperMmol: Double
        public let rateMmolPerMin: Double
        public let isArtifactDownweighted: Bool

        public init(
            mmol: Double,
            lowerMmol: Double,
            upperMmol: Double,
            rateMmolPerMin: Double,
            isArtifactDownweighted: Bool
        ) {
            self.mmol = mmol
            self.lowerMmol = lowerMmol
            self.upperMmol = upperMmol
            self.rateMmolPerMin = rateMmolPerMin
            self.isArtifactDownweighted = isArtifactDownweighted
        }
    }

    private var initialized = false
    private var level: Double = 5.5
    private var rate: Double = 0.0
    private var p00: Double = 0.25
    private var p01: Double = 0.0
    private var p11: Double = 0.01
    private var lastMinuteIndex: Int = 0
    private var prevLevelBeforeLast: Double = 5.5
    private var prevRateBeforeLast: Double = 0.0
    private var prevInnovation: Double = 0.0

    public init() {}

    public func reset() {
        initialized = false
        level = 5.5
        rate = 0.0
        p00 = 0.25
        p01 = 0.0
        p11 = 0.01
        lastMinuteIndex = 0
        prevLevelBeforeLast = 5.5
        prevRateBeforeLast = 0.0
        prevInnovation = 0.0
    }

    public func update(
        observationMmol: Double,
        minuteIndex: Int,
        temperatureC: Double = 34.0,
        impedance: Double = 0.0,
        qualityFlags: Int = 0
    ) -> Output {
        guard observationMmol.isFinite && observationMmol > 0.0 else {
            let sd = sqrt(max(p00, 0.04))
            return Output(
                mmol: level,
                lowerMmol: max(1.0, level - 1.645 * sd),
                upperMmol: min(40.0, level + 1.645 * sd),
                rateMmolPerMin: rate,
                isArtifactDownweighted: true
            )
        }
        let obs = min(max(observationMmol, 1.0), 40.0)

        if !initialized || minuteIndex < lastMinuteIndex {
            initialized = true
            level = obs
            rate = 0.0
            p00 = 0.20
            p01 = 0.0
            p11 = 0.008
            lastMinuteIndex = minuteIndex
            prevLevelBeforeLast = obs
            prevRateBeforeLast = 0.0
            prevInnovation = 0.0
            return Output(
                mmol: obs,
                lowerMmol: max(1.0, obs - 0.55),
                upperMmol: min(40.0, obs + 0.55),
                rateMmolPerMin: 0.0,
                isArtifactDownweighted: false
            )
        }

        let dt = Double(min(max(minuteIndex - lastMinuteIndex, 1), 15))
        lastMinuteIndex = minuteIndex

        let savedLevel = level
        let savedRate = rate

        // Constant-velocity predict with slight rate damping over gaps
        let damping = exp(-dt / 45.0)
        let predRate = rate * damping
        let predLevel = min(max(level + rate * dt, 1.0), 40.0)

        let qLevel = 0.012 * dt
        let qRate = 0.0022 * dt
        let fp00 = p00 + dt * (p01 + p01 + dt * p11) + qLevel
        let fp01 = (p01 + dt * p11) * damping
        let fp11 = p11 * damping * damping + qRate

        // Base measurement noise adjusted for front-end temperature / quality anomalies
        var baseR = 0.085
        if temperatureC.isFinite && (temperatureC < 28.0 || temperatureC > 40.5) {
            baseR *= 2.0
        }
        if qualityFlags != 0 {
            baseR *= 1.4
        }
        if impedance.isFinite && impedance > 60000.0 {
            baseR *= 1.35
        }

        let innovation = obs - predLevel
        let sNominal = fp00 + baseR

        // Reversal spike detection: if previous step had a large excursion and this step reverses sharply,
        // the previous sample was very likely a transient sensor artifact.
        var downweighted = false
        let isReversalSpike = abs(prevInnovation) >= 1.1 &&
            abs(innovation) >= 1.0 &&
            (prevInnovation * innovation) < 0 &&
            abs(obs - prevLevelBeforeLast) <= 0.85

        var effR = baseR
        if isReversalSpike {
            // Pull back toward pre-spike trajectory without lag
            level = prevLevelBeforeLast + prevRateBeforeLast * 2.0
            rate = prevRateBeforeLast
            downweighted = true
            let innovAfterPullback = obs - level
            effR = baseR
            let sRev = fp00 + effR
            let k0 = fp00 / sRev
            let k1 = fp01 / sRev
            level = min(max(level + k0 * innovAfterPullback, 1.0), 40.0)
            rate = min(max(rate + k1 * innovAfterPullback, -0.35), 0.35)
            p00 = max(0.02, min(1.0, fp00 * 1.05))
            p01 = fp01 * 1.05
            p11 = max(0.0005, min(0.05, fp11 * 1.05))
        } else {
            // Student-t heavy-tail robustness (nu = 4) + soft jump rejection on huge single-minute steps
            let z2 = (innovation * innovation) / max(sNominal, 0.01)
            let nu = 4.0
            let weight = (nu + 1.0) / (nu + z2)
            if weight < 0.45 {
                downweighted = true
            }
            effR = baseR / max(weight, 0.08)
            if abs(innovation) > 2.2 {
                effR *= 4.0
                downweighted = true
            }

            let sEff = fp00 + effR
            let k0 = fp00 / sEff
            let k1 = fp01 / sEff

            level = min(max(predLevel + k0 * innovation, 1.0), 40.0)
            rate = min(max(predRate + k1 * innovation, -0.35), 0.35)

            p00 = max(0.02, (1.0 - k0) * fp00)
            p01 = (1.0 - k0) * fp01
            p11 = max(0.0005, fp11 - k1 * fp01)
        }

        prevLevelBeforeLast = savedLevel
        prevRateBeforeLast = savedRate
        prevInnovation = innovation

        let totalSd = sqrt(max(0.04, p00 + 0.06))
        let rounded = (level * 10.0).rounded() / 10.0
        let halfBand = min(3.5, 1.645 * totalSd * (downweighted ? 1.35 : 1.0))

        return Output(
            mmol: min(max(rounded, 1.0), 40.0),
            lowerMmol: max(1.0, rounded - halfBand),
            upperMmol: min(40.0, rounded + halfBand),
            rateMmolPerMin: rate,
            isArtifactDownweighted: downweighted
        )
    }
}
