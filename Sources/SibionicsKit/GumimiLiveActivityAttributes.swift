#if canImport(ActivityKit) && os(iOS)
import Foundation
import ActivityKit

@available(iOS 16.1, *)
public struct GumimiLiveActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable, Sendable {
        public let sgv: Int
        public let mmol: Double
        public let trendSymbol: String
        public let deltaMgdl5m: Double
        public let readingTimestampMs: Int64
        public let forecast30Mmol: Double?
        public let iobUnits: Double
        public let cobGrams: Double
        public let unitRaw: String
        public let lowMgdl: Double
        public let highMgdl: Double
        public let historyMgdl: [Int]

        public init(
            sgv: Int,
            mmol: Double,
            trendSymbol: String,
            deltaMgdl5m: Double,
            readingTimestampMs: Int64,
            forecast30Mmol: Double?,
            iobUnits: Double,
            cobGrams: Double,
            unitRaw: String,
            lowMgdl: Double,
            highMgdl: Double,
            historyMgdl: [Int]
        ) {
            self.sgv = sgv
            self.mmol = mmol
            self.trendSymbol = trendSymbol
            self.deltaMgdl5m = deltaMgdl5m
            self.readingTimestampMs = readingTimestampMs
            self.forecast30Mmol = forecast30Mmol
            self.iobUnits = iobUnits
            self.cobGrams = cobGrams
            self.unitRaw = unitRaw
            self.lowMgdl = lowMgdl
            self.highMgdl = highMgdl
            self.historyMgdl = historyMgdl
        }

        public var isMmol: Bool { unitRaw != "mgdl" }

        public var displayValue: String {
            isMmol ? String(format: "%.1f", mmol) : "\(sgv)"
        }

        public var displayDelta: String {
            let val = isMmol ? (deltaMgdl5m / 18.0) : deltaMgdl5m
            let sign = val >= 0 ? "+" : ""
            return isMmol ? String(format: "%@%.1f", sign, val) : String(format: "%@%.0f", sign, val.rounded())
        }

        public var displayForecast30: String? {
            guard let f30 = forecast30Mmol else { return nil }
            return isMmol ? String(format: "%.1f", f30) : String(format: "%.0f", (f30 * 18.0).rounded())
        }

        public var readingDate: Date {
            Date(timeIntervalSince1970: Double(readingTimestampMs) / 1000.0)
        }
    }

    public var sensorName: String

    public init(sensorName: String) {
        self.sensorName = sensorName
    }
}
#endif
