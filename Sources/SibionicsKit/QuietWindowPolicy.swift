import Foundation

/// Bounded Quiet Window policy (port of JugglucoNG `QuietWindow.kt`):
/// Suppresses non-urgent alarm audio (visual banners stay active) for a finite bounded window,
/// allows low alarms to break through after `breakthroughMinutes`, and NEVER silences `.urgentLow`.
public struct QuietWindowState: Codable, Equatable, Sendable {
    public static let maxDurationMs: Int64 = 24 * 60 * 60 * 1000

    public let untilMs: Int64
    public let breakthroughMinutes: Int

    public init(untilMs: Int64 = 0, breakthroughMinutes: Int = 10) {
        self.untilMs = untilMs
        self.breakthroughMinutes = min(max(breakthroughMinutes, 5), 30)
    }

    public static func started(nowMs: Int64, durationMinutes: Int, breakthroughMinutes: Int = 10) -> QuietWindowState {
        let rawMs = Int64(max(durationMinutes, 1)) * 60_000
        let boundedMs = min(rawMs, maxDurationMs)
        return QuietWindowState(untilMs: nowMs + boundedMs, breakthroughMinutes: breakthroughMinutes)
    }

    public func isActive(nowMs: Int64) -> Bool {
        untilMs > nowMs
    }

    public func remainingMinutes(nowMs: Int64) -> Int {
        guard untilMs > nowMs else { return 0 }
        return max(1, Int((untilMs - nowMs + 59_999) / 60_000))
    }

    public func shouldPlaySound(kind: AlarmKind, nowMs: Int64, activeLowSinceMs: Int64? = nil) -> Bool {
        guard isActive(nowMs: nowMs) else { return true }
        switch kind {
        case .urgentLow:
            return true
        case .low:
            guard let started = activeLowSinceMs, started > 0 else { return false }
            let thresholdMs = Int64(breakthroughMinutes) * 60_000
            return (nowMs - started) >= thresholdMs
        case .high, .forecastLow, .fastDrop, .fastRise, .signalLoss, .sensorResetDue, .sideloadExpiring, .signalRestored:
            return false
        }
    }
}

/// Detects genuine data recovery on the same sensor after an extended signal gap
/// (port of JugglucoNG `SignalRestoredAlertState.kt` — fires once per recovery edge).
public final class SignalRestoredState {
    private var lastSensorId: String?
    private var lastReadingMs: Int64 = 0

    public init() {}

    public func seed(sensorId: String?, lastReadingMs: Int64) {
        self.lastSensorId = sensorId
        self.lastReadingMs = lastReadingMs
    }

    public func onNewReading(sensorId: String, readingTimestampMs: Int64, signalLossMinutes: Int) -> Bool {
        defer {
            lastSensorId = sensorId
            if readingTimestampMs > lastReadingMs {
                lastReadingMs = readingTimestampMs
            }
        }
        guard let prevId = lastSensorId, prevId == sensorId, lastReadingMs > 0 else {
            return false
        }
        let gapMs = readingTimestampMs - lastReadingMs
        let lossThresholdMs = Int64(max(signalLossMinutes, 5)) * 60_000
        return gapMs >= lossThresholdMs
    }
}
