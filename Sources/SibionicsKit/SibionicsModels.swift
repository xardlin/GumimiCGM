import Foundation

public enum SibionicsVariant: String, CaseIterable, Codable, Identifiable, Sendable {
    case sibionics2 = "sibionics2"
    case chinese = "chinese"
    case hematonix = "hematonix"
    case eu = "eu"
    case gs3 = "gs3"

    public var id: String { rawValue }

    public var displayNameRu: String {
        switch self {
        case .sibionics2: return "Sibionics 2 / 硅基轻享 (Раздельный)"
        case .chinese: return "Sibionics GS1 Китай (Моноблок)"
        case .hematonix: return "Hematonix (Россия)"
        case .eu: return "Sibionics GS1 Европа (EU)"
        case .gs3: return "Sibionics GS3"
        }
    }

    public var shortLabelRu: String {
        switch self {
        case .sibionics2: return "硅基轻享 / Sibionics 2"
        case .chinese: return "GS1 Китай"
        case .hematonix: return "Hematonix"
        case .eu: return "GS1 EU"
        case .gs3: return "GS3"
        }
    }

    public var appId: String {
        switch self {
        case .eu: return "com.sisensing.sijoy"
        case .hematonix: return "com.sisensing.rusibionics"
        case .chinese: return "com.sisensing.sisensingcgm"
        case .sibionics2: return "com.sisensing.eco"
        case .gs3: return "com.sisensing.gs3"
        }
    }

    public var registrationKeyHex: String {
        switch self {
        case .eu:
            return "56CE249349040C94F8B4B2375A8752D5CBE7A17814B502D9132489C0BFDFC99F0CAC670E8CBB085AF1C780B3D282E3"
        case .hematonix:
            return "60B05FEB7C0A148DEED2B3375A8754D9D0E6A5751BCE02D9132489C0BFDFC99F0CAC670E8DA7115CEACF87B7DE8FD4612E1B7638C2"
        case .chinese:
            return "4E8E1CAF43051F97EEC9C1475A8752D5C387D17A65B002D9132489C0BFDFC99F0CAC670E8CBB1150E6D581B7D08FC03404052C57AD58"
        case .sibionics2:
            return "068449FA5C1B1F97EEC9C1475A8752D5C387D17A65B002D9132489C0BFDFC99F0CAC670E9AB10D62FDE0B2B1E7"
        case .gs3:
            return "46C04E9267430C94F8B4B2375A8752D5CBE7A17814B502D9132489C0BFDFC99F0CAC670E98A1510AEA9186FAC6"
        }
    }

    public var fallbackShortCode: String {
        switch self {
        case .eu: return "YMWD016F"
        case .hematonix: return "YEZ1450H"
        case .chinese: return "GEPD802J"
        case .sibionics2: return "0316015A"
        case .gs3: return "YEZ1450H"
        }
    }

    public var usesV116AAlgorithm: Bool {
        self == .eu || self == .hematonix || self == .sibionics2
    }

    public var prefersChineseProtocol: Bool {
        self == .chinese
    }

    public var officialLifetimeMs: Int64 {
        let dayMs: Int64 = 24 * 60 * 60 * 1000
        return self == .sibionics2 ? 22 * dayMs : 14 * dayMs
    }

    public var expectedLifetimeMs: Int64 {
        let dayMs: Int64 = 24 * 60 * 60 * 1000
        switch self {
        case .sibionics2: return 23 * dayMs
        case .gs3: return 14 * dayMs + 36 * 60 * 60 * 1000
        default: return 572 * 60 * 60 * 1000 - 19 * 60 * 1000
        }
    }
}

public enum SibionicsBattery {
    public static let requiredStableSamples = 3
    public static let maxStabilizationAttempts = 5
    public static let stableRangePercent = 2

    public enum StabilizationDecision: Equatable, Sendable {
        case continueReading
        case stable
        case exhausted
    }

    public static func parsePercent(_ data: Data) -> Int? {
        guard data.count == 1, let byte = data.first else { return nil }
        let value = Int(byte)
        return (0...100).contains(value) ? value : nil
    }

    public static func stabilizationDecision(attemptCount: Int, successfulSamples: [Int]) -> StabilizationDecision {
        if successfulSamples.count >= requiredStableSamples {
            let recent = Array(successfulSamples.suffix(requiredStableSamples))
            if let lo = recent.min(), let hi = recent.max(), (hi - lo) <= stableRangePercent {
                return .stable
            }
        }
        return attemptCount >= maxStabilizationAttempts ? .exhausted : .continueReading
    }
}

public enum GlucoseUnit: String, CaseIterable, Codable, Sendable {
    case mmolL = "mmol"
    case mgdL = "mgdl"

    public static let mgdlPerMmol: Double = 18.0

    public var labelRu: String {
        switch self {
        case .mmolL: return "ммоль/л"
        case .mgdL: return "мг/дл"
        }
    }

    public func format(mgdl: Double) -> String {
        guard mgdl.isFinite && mgdl > 0 else { return "--" }
        switch self {
        case .mmolL:
            return String(format: "%.1f", mgdl / GlucoseUnit.mgdlPerMmol)
        case .mgdL:
            return String(format: "%.0f", mgdl.rounded())
        }
    }

    public func toDisplay(_ mgdl: Double) -> Double {
        switch self {
        case .mmolL: return mgdl / GlucoseUnit.mgdlPerMmol
        case .mgdL: return mgdl
        }
    }

    public func fromDisplay(_ display: Double) -> Double {
        switch self {
        case .mmolL: return display * GlucoseUnit.mgdlPerMmol
        case .mgdL: return display
        }
    }

    public func formatDelta(mgdlDelta: Double) -> String {
        let val = toDisplay(mgdlDelta)
        let sign = val >= 0 ? "+" : ""
        switch self {
        case .mmolL: return String(format: "%@%.1f", sign, val)
        case .mgdL: return String(format: "%@%.0f", sign, val.rounded())
        }
    }
}

public enum TrendArrow: Int, Codable, Sendable {
    case notDetermined = 0
    case risingRapidly = 1
    case rising = 2
    case risingSlowly = 3
    case stable = 4
    case fallingSlowly = 5
    case falling = 6
    case fallingRapidly = 7

    public static func fromFlags(_ flags: Int) -> TrendArrow {
        let code = (flags >> 3) & 0x07
        return TrendArrow(rawValue: code) ?? .notDetermined
    }

    public static func fromRate(mgdlPerMin: Double) -> TrendArrow {
        guard mgdlPerMin.isFinite else { return .notDetermined }
        if mgdlPerMin >= 3.0 { return .risingRapidly }
        if mgdlPerMin >= 2.0 { return .rising }
        if mgdlPerMin >= 1.0 { return .risingSlowly }
        if mgdlPerMin <= -3.0 { return .fallingRapidly }
        if mgdlPerMin <= -2.0 { return .falling }
        if mgdlPerMin <= -1.0 { return .fallingSlowly }
        return .stable
    }

    /// Computes a smoothed glucose rate (mg/dL per min) via OLS linear regression over the recent
    /// 5–7 minute window so 1-minute quantization noise (0.1–0.2 mmol/L) never flips arrows to ↑↑/↓↓.
    public static func smoothedRateMgdlPerMin(
        currentMgdl: Double,
        currentTimestampMs: Int64,
        recentPoints: [(timestampMs: Int64, glucoseMgdl: Double)],
        windowMs: Int64 = 7 * 60_000,
        maxGapMs: Int64 = 15 * 60_000
    ) -> Double {
        guard currentMgdl.isFinite else { return 0.0 }
        let sortedPrior = recentPoints
            .filter {
                $0.glucoseMgdl.isFinite &&
                $0.timestampMs < currentTimestampMs &&
                (currentTimestampMs - $0.timestampMs) <= maxGapMs
            }
            .sorted { $0.timestampMs < $1.timestampMs }
        // Deduplicate identical timestamps (keeping the latest value) so repeats never bias OLS.
        var prior: [(timestampMs: Int64, glucoseMgdl: Double)] = []
        prior.reserveCapacity(sortedPrior.count)
        for p in sortedPrior {
            if let last = prior.last, last.timestampMs == p.timestampMs {
                prior[prior.count - 1] = p
            } else {
                prior.append(p)
            }
        }
        guard let immediatePrev = prior.last else { return 0.0 }

        let inWindow = prior.filter { (currentTimestampMs - $0.timestampMs) <= windowMs }
        if inWindow.count >= 2, let oldest = inWindow.first {
            let spanMin = Double(currentTimestampMs - oldest.timestampMs) / 60_000.0
            if spanMin >= 2.5 {
                let baseTs = oldest.timestampMs
                var pts = inWindow
                pts.append((currentTimestampMs, currentMgdl))
                let n = Double(pts.count)
                var sumX = 0.0, sumY = 0.0, sumXX = 0.0, sumXY = 0.0
                for p in pts {
                    let x = Double(p.timestampMs - baseTs) / 60_000.0
                    let y = p.glucoseMgdl
                    sumX += x
                    sumY += y
                    sumXX += x * x
                    sumXY += x * y
                }
                let den = n * sumXX - sumX * sumX
                if den > 1e-6 {
                    let slope = (n * sumXY - sumX * sumY) / den
                    if slope.isFinite { return slope }
                }
            }
        }

        let targetTs = currentTimestampMs - 5 * 60_000
        let anchor = prior.min { a, b in
            let da = abs(a.timestampMs - targetTs)
            let db = abs(b.timestampMs - targetTs)
            if da != db { return da < db }
            return a.timestampMs > b.timestampMs
        } ?? immediatePrev
        let dtMin = max(1.0, Double(currentTimestampMs - anchor.timestampMs) / 60_000.0)
        let fallbackRate = (currentMgdl - anchor.glucoseMgdl) / dtMin
        return fallbackRate.isFinite ? fallbackRate : 0.0
    }

    public var symbol: String {
        switch self {
        case .notDetermined: return "•"
        case .risingRapidly: return "↑↑"
        case .rising: return "↑"
        case .risingSlowly: return "↗"
        case .stable: return "→"
        case .fallingSlowly: return "↘"
        case .falling: return "↓"
        case .fallingRapidly: return "↓↓"
        }
    }

    public var titleRu: String {
        switch self {
        case .notDetermined: return "Определяется"
        case .risingRapidly: return "Быстро растёт"
        case .rising: return "Растёт"
        case .risingSlowly: return "Плавно растёт"
        case .stable: return "Стабильно"
        case .fallingSlowly: return "Плавно снижается"
        case .falling: return "Снижается"
        case .fallingRapidly: return "Быстро падает"
        }
    }
}

public struct SensorRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String { sensorId }
    public var sensorId: String
    public var variant: SibionicsVariant
    public var displayName: String
    public var bleName: String
    public var blePeripheralUUID: String
    public var macAddress: String
    public var shortCode: String
    public var probeCode: String
    public var sensitivity: Double
    public var calibrationOffsetMmol: Double
    public var firstStartedMs: Int64
    public var epochStartedMs: Int64
    public var sessionEpoch: Int
    public var lastIndex: Int
    public var autoResetDays: Int
    public var postponedUntilMs: Int64
    public var lastReminderMs: Int64
    public var isActive: Bool

    public init(
        sensorId: String,
        variant: SibionicsVariant,
        displayName: String,
        bleName: String = "",
        blePeripheralUUID: String = "",
        macAddress: String = "",
        shortCode: String = "",
        probeCode: String = "",
        sensitivity: Double = 1.27,
        calibrationOffsetMmol: Double = 0.0,
        firstStartedMs: Int64 = 0,
        epochStartedMs: Int64 = 0,
        sessionEpoch: Int = 0,
        lastIndex: Int = 0,
        autoResetDays: Int = 22,
        postponedUntilMs: Int64 = 0,
        lastReminderMs: Int64 = 0,
        isActive: Bool = true
    ) {
        self.sensorId = sensorId
        self.variant = variant
        self.displayName = displayName
        self.bleName = bleName
        self.blePeripheralUUID = blePeripheralUUID
        self.macAddress = macAddress
        self.shortCode = shortCode
        self.probeCode = probeCode
        self.sensitivity = sensitivity
        self.calibrationOffsetMmol = calibrationOffsetMmol
        self.firstStartedMs = firstStartedMs
        self.epochStartedMs = epochStartedMs
        self.sessionEpoch = sessionEpoch
        self.lastIndex = lastIndex
        self.autoResetDays = autoResetDays
        self.postponedUntilMs = postponedUntilMs
        self.lastReminderMs = lastReminderMs
        self.isActive = isActive
    }
}

public struct GlucoseReading: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(sensorId)|\(sessionEpoch)|\(minuteIndex)" }
    public var sensorId: String
    public var sessionEpoch: Int
    public var minuteIndex: Int
    public var timestampMs: Int64
    public var glucoseMgdl: Double
    public var rawMgdl: Double
    public var temperatureC: Double
    public var impedance: Double
    public var lowerUncertaintyMgdl: Double?
    public var upperUncertaintyMgdl: Double?
    public var trend: TrendArrow
    public var rateMgdlPerMin: Double
    public var isBackfill: Bool

    public init(
        sensorId: String,
        sessionEpoch: Int,
        minuteIndex: Int,
        timestampMs: Int64,
        glucoseMgdl: Double,
        rawMgdl: Double,
        temperatureC: Double,
        impedance: Double = 0.0,
        lowerUncertaintyMgdl: Double? = nil,
        upperUncertaintyMgdl: Double? = nil,
        trend: TrendArrow,
        rateMgdlPerMin: Double,
        isBackfill: Bool = false
    ) {
        self.sensorId = sensorId
        self.sessionEpoch = sessionEpoch
        self.minuteIndex = minuteIndex
        self.timestampMs = timestampMs
        self.glucoseMgdl = glucoseMgdl
        self.rawMgdl = rawMgdl
        self.temperatureC = temperatureC
        self.impedance = impedance
        self.lowerUncertaintyMgdl = lowerUncertaintyMgdl
        self.upperUncertaintyMgdl = upperUncertaintyMgdl
        self.trend = trend
        self.rateMgdlPerMin = rateMgdlPerMin
        self.isBackfill = isBackfill
    }

    private enum CodingKeys: String, CodingKey {
        case sensorId, sessionEpoch, minuteIndex, timestampMs
        case glucoseMgdl, rawMgdl, temperatureC
        case impedance, lowerUncertaintyMgdl, upperUncertaintyMgdl
        case trend, rateMgdlPerMin, isBackfill
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sensorId = try c.decode(String.self, forKey: .sensorId)
        sessionEpoch = try c.decode(Int.self, forKey: .sessionEpoch)
        minuteIndex = try c.decode(Int.self, forKey: .minuteIndex)
        timestampMs = try c.decode(Int64.self, forKey: .timestampMs)
        glucoseMgdl = try c.decode(Double.self, forKey: .glucoseMgdl)
        rawMgdl = try c.decode(Double.self, forKey: .rawMgdl)
        temperatureC = try c.decode(Double.self, forKey: .temperatureC)
        impedance = try c.decodeIfPresent(Double.self, forKey: .impedance) ?? 0.0
        lowerUncertaintyMgdl = try c.decodeIfPresent(Double.self, forKey: .lowerUncertaintyMgdl)
        upperUncertaintyMgdl = try c.decodeIfPresent(Double.self, forKey: .upperUncertaintyMgdl)
        trend = try c.decode(TrendArrow.self, forKey: .trend)
        rateMgdlPerMin = try c.decode(Double.self, forKey: .rateMgdlPerMin)
        isBackfill = try c.decodeIfPresent(Bool.self, forKey: .isBackfill) ?? false
    }

    public var mmolL: Double { glucoseMgdl / GlucoseUnit.mgdlPerMmol }
}

public enum InsulinProfile: String, CaseIterable, Codable, Sendable {
    case rapidNovoHumalog = "rapid"
    case ultraRapidFiasp = "ultrarapid"
    case basal = "basal"

    public var titleRu: String {
        switch self {
        case .rapidNovoHumalog: return "Ультракороткий (НовоРапид / Хумалог)"
        case .ultraRapidFiasp: return "Сверхбыстрый (Фиасп / Люмжев)"
        case .basal: return "Базальный (Туджео / Тресиба / Левемир)"
        }
    }

    public var curveMinutes: [Int] {
        switch self {
        case .rapidNovoHumalog: return [0, 15, 45, 75, 120, 180, 240]
        case .ultraRapidFiasp: return [0, 10, 30, 55, 95, 150, 210]
        case .basal: return [0, 120, 360, 720, 1080, 1440]
        }
    }

    public var curveActivity: [Double] {
        switch self {
        case .rapidNovoHumalog: return [0.0, 0.22, 0.72, 1.0, 0.70, 0.25, 0.0]
        case .ultraRapidFiasp: return [0.0, 0.45, 0.95, 1.0, 0.60, 0.18, 0.0]
        case .basal: return [0.0, 0.85, 1.0, 0.95, 0.70, 0.0]
        }
    }
}

public enum CarbSpeed: String, CaseIterable, Codable, Sendable {
    case fast = "fast"
    case medium = "medium"
    case slow = "slow"

    public var titleRu: String {
        switch self {
        case .fast: return "Быстрые (~90 мин)"
        case .medium: return "Обычные (~150 мин)"
        case .slow: return "Медленные (~240 мин)"
        }
    }

    public var absorptionGramsPerHour: Double {
        switch self {
        case .fast: return 45.0
        case .medium: return 28.0
        case .slow: return 16.0
        }
    }
}

public struct JournalEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var timestampMs: Int64
    public var carbsGrams: Double?
    public var proteinGrams: Double?
    public var fatGrams: Double?
    public var carbSpeed: CarbSpeed
    public var insulinUnits: Double?
    public var insulinProfile: InsulinProfile
    public var fingerstickMgdl: Double?
    public var isCalibration: Bool
    public var note: String

    public init(
        id: UUID = UUID(),
        timestampMs: Int64,
        carbsGrams: Double? = nil,
        proteinGrams: Double? = nil,
        fatGrams: Double? = nil,
        carbSpeed: CarbSpeed = .medium,
        insulinUnits: Double? = nil,
        insulinProfile: InsulinProfile = .rapidNovoHumalog,
        fingerstickMgdl: Double? = nil,
        isCalibration: Bool = false,
        note: String = ""
    ) {
        self.id = id
        self.timestampMs = timestampMs
        self.carbsGrams = carbsGrams
        self.proteinGrams = proteinGrams
        self.fatGrams = fatGrams
        self.carbSpeed = carbSpeed
        self.insulinUnits = insulinUnits
        self.insulinProfile = insulinProfile
        self.fingerstickMgdl = fingerstickMgdl
        self.isCalibration = isCalibration
        self.note = note
    }

    private enum CodingKeys: String, CodingKey {
        case id, timestampMs, carbsGrams, proteinGrams, fatGrams
        case carbSpeed, insulinUnits, insulinProfile, fingerstickMgdl, isCalibration, note
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        timestampMs = try c.decode(Int64.self, forKey: .timestampMs)
        carbsGrams = try c.decodeIfPresent(Double.self, forKey: .carbsGrams)
        proteinGrams = try c.decodeIfPresent(Double.self, forKey: .proteinGrams)
        fatGrams = try c.decodeIfPresent(Double.self, forKey: .fatGrams)
        carbSpeed = try c.decodeIfPresent(CarbSpeed.self, forKey: .carbSpeed) ?? .medium
        insulinUnits = try c.decodeIfPresent(Double.self, forKey: .insulinUnits)
        insulinProfile = try c.decodeIfPresent(InsulinProfile.self, forKey: .insulinProfile) ?? .rapidNovoHumalog
        fingerstickMgdl = try c.decodeIfPresent(Double.self, forKey: .fingerstickMgdl)
        isCalibration = try c.decodeIfPresent(Bool.self, forKey: .isCalibration) ?? false
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }
}

public enum SibionicsAlgorithmMode: String, CaseIterable, Codable, Sendable {
    case stockExact = "stock"
    case calibrated = "calibrated"
    case adaptiveSmooth = "adaptive"

    public var titleRu: String {
        switch self {
        case .stockExact: return "Точный алгоритм JugglucoNG"
        case .calibrated: return "Точный + калибровка глюкометром"
        case .adaptiveSmooth: return "Адаптивный фильтр (анти-артефакт + коридор ±)"
        }
    }
}

public struct AlarmSettings: Codable, Equatable, Sendable {
    public var urgentLowEnabled: Bool = true
    public var urgentLowMgdl: Double = 3.1 * 18.0
    public var lowEnabled: Bool = true
    public var lowMgdl: Double = 3.9 * 18.0
    public var highEnabled: Bool = true
    public var highMgdl: Double = 10.5 * 18.0
    public var forecastLowEnabled: Bool = true
    public var forecastLowLeadMinutes: Int = 25
    public var useSmartForecastLowGate: Bool = true
    public var fastDropEnabled: Bool = true
    public var fastDropThresholdMgdl: Double = 0.6 * 18.0
    public var fastDropIntervals: Int = 2
    public var fastDropBorderMgdl: Double = 8.0 * 18.0
    public var fastRiseEnabled: Bool = false
    public var fastRiseThresholdMgdl: Double = 0.8 * 18.0
    public var fastRiseIntervals: Int = 2
    public var fastRiseBorderMgdl: Double = 7.0 * 18.0
    public var signalLossEnabled: Bool = true
    public var signalLossMinutes: Int = 15
    public var snoozeMinutes: Int = 30
    public var backgroundAudioOverride: Bool = true

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case urgentLowEnabled, urgentLowMgdl, lowEnabled, lowMgdl, highEnabled, highMgdl
        case forecastLowEnabled, forecastLowLeadMinutes, useSmartForecastLowGate
        case fastDropEnabled, fastDropThresholdMgdl, fastDropIntervals, fastDropBorderMgdl
        case fastRiseEnabled, fastRiseThresholdMgdl, fastRiseIntervals, fastRiseBorderMgdl
        case signalLossEnabled, signalLossMinutes, snoozeMinutes, backgroundAudioOverride
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AlarmSettings()
        urgentLowEnabled = try c.decodeIfPresent(Bool.self, forKey: .urgentLowEnabled) ?? d.urgentLowEnabled
        urgentLowMgdl = try c.decodeIfPresent(Double.self, forKey: .urgentLowMgdl) ?? d.urgentLowMgdl
        lowEnabled = try c.decodeIfPresent(Bool.self, forKey: .lowEnabled) ?? d.lowEnabled
        lowMgdl = try c.decodeIfPresent(Double.self, forKey: .lowMgdl) ?? d.lowMgdl
        highEnabled = try c.decodeIfPresent(Bool.self, forKey: .highEnabled) ?? d.highEnabled
        highMgdl = try c.decodeIfPresent(Double.self, forKey: .highMgdl) ?? d.highMgdl
        forecastLowEnabled = try c.decodeIfPresent(Bool.self, forKey: .forecastLowEnabled) ?? d.forecastLowEnabled
        forecastLowLeadMinutes = try c.decodeIfPresent(Int.self, forKey: .forecastLowLeadMinutes) ?? d.forecastLowLeadMinutes
        useSmartForecastLowGate = try c.decodeIfPresent(Bool.self, forKey: .useSmartForecastLowGate) ?? d.useSmartForecastLowGate
        fastDropEnabled = try c.decodeIfPresent(Bool.self, forKey: .fastDropEnabled) ?? d.fastDropEnabled
        fastDropThresholdMgdl = try c.decodeIfPresent(Double.self, forKey: .fastDropThresholdMgdl) ?? d.fastDropThresholdMgdl
        fastDropIntervals = try c.decodeIfPresent(Int.self, forKey: .fastDropIntervals) ?? d.fastDropIntervals
        fastDropBorderMgdl = try c.decodeIfPresent(Double.self, forKey: .fastDropBorderMgdl) ?? d.fastDropBorderMgdl
        fastRiseEnabled = try c.decodeIfPresent(Bool.self, forKey: .fastRiseEnabled) ?? d.fastRiseEnabled
        fastRiseThresholdMgdl = try c.decodeIfPresent(Double.self, forKey: .fastRiseThresholdMgdl) ?? d.fastRiseThresholdMgdl
        fastRiseIntervals = try c.decodeIfPresent(Int.self, forKey: .fastRiseIntervals) ?? d.fastRiseIntervals
        fastRiseBorderMgdl = try c.decodeIfPresent(Double.self, forKey: .fastRiseBorderMgdl) ?? d.fastRiseBorderMgdl
        signalLossEnabled = try c.decodeIfPresent(Bool.self, forKey: .signalLossEnabled) ?? d.signalLossEnabled
        signalLossMinutes = try c.decodeIfPresent(Int.self, forKey: .signalLossMinutes) ?? d.signalLossMinutes
        snoozeMinutes = try c.decodeIfPresent(Int.self, forKey: .snoozeMinutes) ?? d.snoozeMinutes
        backgroundAudioOverride = try c.decodeIfPresent(Bool.self, forKey: .backgroundAudioOverride) ?? d.backgroundAudioOverride
    }
}
