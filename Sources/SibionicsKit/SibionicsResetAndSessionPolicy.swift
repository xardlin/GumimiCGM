import Foundation

public enum SibionicsResetPolicy {
    public static let enabledDays = 22
    public static let disabledDays = 300
    public static let reminderLeadMs: Int64 = 4 * 60 * 60 * 1000
    public static let postponeMs: Int64 = 2 * 60 * 60 * 1000
    public static let expectedEndGuardMs: Int64 = 4 * 60 * 60 * 1000
    public static let comfortableGlucoseMinMgdl: Double = 80.0
    public static let comfortableGlucoseMaxMgdl: Double = 180.0
    public static let comfortableRateMaxMgdlPerMin: Double = 2.0

    public struct Decision: Equatable, Sendable {
        public let showReminder: Bool
        public let resetNow: Bool
        public let forced: Bool

        public init(showReminder: Bool = false, resetNow: Bool = false, forced: Bool = false) {
            self.showReminder = showReminder
            self.resetNow = resetNow
            self.forced = forced
        }
    }

    public static func normalizedDays(variant: SibionicsVariant, persistedDays: Int, hasPersistedSetting: Bool) -> Int {
        guard variant == .sibionics2 else { return disabledDays }
        if !hasPersistedSetting { return enabledDays }
        if (1...enabledDays).contains(persistedDays) { return persistedDays }
        if persistedDays == disabledDays { return disabledDays }
        return enabledDays
    }

    public static func isEnabled(days: Int) -> Bool {
        (1...enabledDays).contains(days)
    }

    public static func dueAtMs(startTimeMs: Int64, autoResetDays: Int = enabledDays) -> Int64 {
        let effective = isEnabled(days: autoResetDays) ? autoResetDays : enabledDays
        return startTimeMs + Int64(effective) * 24 * 60 * 60 * 1000
    }

    public static func hardDeadlineMs(startTimeMs: Int64, variant: SibionicsVariant = .sibionics2) -> Int64 {
        startTimeMs + variant.expectedLifetimeMs - expectedEndGuardMs
    }

    public static func evaluate(
        nowMs: Int64,
        startTimeMs: Int64,
        autoResetDays: Int,
        postponedUntilMs: Int64,
        lastReminderAtMs: Int64,
        glucoseMgdl: Double,
        rateMgdlPerMin: Double,
        variant: SibionicsVariant = .sibionics2
    ) -> Decision {
        guard startTimeMs > 0, nowMs >= startTimeMs else { return Decision() }

        let enabled = isEnabled(days: autoResetDays)
        let dueAt = dueAtMs(startTimeMs: startTimeMs, autoResetDays: autoResetDays)
        let resetWindowAt = dueAt - reminderLeadMs
        let hardDeadline = hardDeadlineMs(startTimeMs: startTimeMs, variant: variant)
        let postponeActive = postponedUntilMs > nowMs
        let reminderDue = nowMs >= resetWindowAt &&
            !postponeActive &&
            (lastReminderAtMs <= 0 || (nowMs - lastReminderAtMs) >= postponeMs)

        if nowMs >= hardDeadline {
            if enabled {
                return Decision(showReminder: false, resetNow: true, forced: true)
            }
            return Decision(showReminder: reminderDue, resetNow: false, forced: false)
        }

        if !enabled || nowMs < resetWindowAt || postponeActive {
            return Decision(showReminder: reminderDue)
        }

        let comfortable = glucoseMgdl.isFinite &&
            glucoseMgdl >= comfortableGlucoseMinMgdl &&
            glucoseMgdl <= comfortableGlucoseMaxMgdl &&
            rateMgdlPerMin.isFinite &&
            abs(rateMgdlPerMin) <= comfortableRateMaxMgdlPerMin

        return Decision(showReminder: reminderDue, resetNow: comfortable, forced: false)
    }
}

public enum SibionicsSessionPolicy {
    public struct SessionSample: Equatable, Sendable {
        public let index: Int
        public let eventMs: Int64
        public let live: Bool

        public init(index: Int, eventMs: Int64, live: Bool) {
            self.index = index
            self.eventMs = eventMs
            self.live = live
        }
    }

    public static let minSessionShiftMs: Int64 = 60 * 60 * 1000
    public static let lastSeenSlackMs: Int64 = 30 * 60 * 1000
    private static let maxFutureStartMs: Int64 = 5 * 60 * 1000
    private static let minReasonableStartMs: Int64 = 946_684_800_000

    public static func impliedStartMs(index: Int, eventMs: Int64) -> Int64 {
        eventMs - Int64(index) * SibionicsProtocol.readingIntervalMs
    }

    public static func isConfirmedIndexRestart(
        index: Int,
        previousNextIndex: Int,
        isCurrentReading: Bool,
        isRehydrating: Bool
    ) -> Bool {
        // Require strictly lower than the last processed index (previousNextIndex - 1),
        // so re-receiving index == 1 via DATA_REQ_FALLBACK(1) during warm-up never falsely resets the epoch.
        !isRehydrating && isCurrentReading && index <= 1 && index < (previousNextIndex - 1) && previousNextIndex > 1
    }

    public static func restartedSessionStartMs(
        samples: [SessionSample],
        knownStartMs: Int64,
        knownCursor: Int,
        lastSeenMs: Int64,
        isRehydrating: Bool,
        nowMs: Int64
    ) -> Int64? {
        for sample in samples.sorted(by: { $0.index < $1.index }) {
            if sample.index < 0 { continue }
            if isConfirmedIndexRestart(
                index: sample.index,
                previousNextIndex: knownCursor,
                isCurrentReading: sample.live,
                isRehydrating: isRehydrating
            ) {
                return sample.eventMs > 0 ? impliedStartMs(index: sample.index, eventMs: sample.eventMs) : nowMs
            }
            if sample.eventMs <= 0 || knownStartMs <= 0 || knownCursor <= 1 { continue }
            if sample.index >= knownCursor { continue }
            let implied = impliedStartMs(index: sample.index, eventMs: sample.eventMs)
            if implied > nowMs + maxFutureStartMs || implied < minReasonableStartMs { continue }
            if implied - knownStartMs < minSessionShiftMs { continue }
            let lastHeldMs = max(
                lastSeenMs,
                knownStartMs + Int64(knownCursor - 1) * SibionicsProtocol.readingIntervalMs
            )
            if implied >= lastHeldMs - lastSeenSlackMs { return implied }
        }
        return nil
    }
}
