import Foundation
import CryptoKit
import SibionicsKit

public actor NightscoutSyncService {
    public init() {}

    public func uploadReading(_ reading: GlucoseReading, baseURL: String, apiSecret: String, timeoutInterval: TimeInterval = 15) async {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty, let url = URL(string: trimmed + "/api/v1/entries.json") else { return }

        let dir = nightscoutDirection(for: reading.trend)
        let payload: [[String: Any]] = [[
            "type": "sgv",
            "date": reading.timestampMs,
            "dateString": ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: Double(reading.timestampMs) / 1000.0)),
            "sgv": Int(reading.glucoseMgdl.rounded()),
            "direction": dir,
            "device": "GumimiCGM-\(reading.sensorId)"
        ]]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeoutInterval
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiSecret.isEmpty {
            let digest = Insecure.SHA1.hash(data: Data(apiSecret.utf8))
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            req.setValue(hex, forHTTPHeaderField: "api-secret")
        }
        req.httpBody = body
        _ = try? await URLSession.shared.data(for: req)
    }

    public func fetchRecentEntries(baseURL: String, apiSecret: String, count: Int = 72) async -> [GlucoseReading] {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty, let url = URL(string: "\(trimmed)/api/v1/entries/sgv.json?count=\(max(1, count))") else {
            return []
        }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if !apiSecret.isEmpty {
            let digest = Insecure.SHA1.hash(data: Data(apiSecret.utf8))
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            req.setValue(hex, forHTTPHeaderField: "api-secret")
        }

        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }

        var parsed: [(tsMs: Int64, mgdl: Double, dir: TrendArrow)] = []
        for item in arr {
            guard let sgv = (item["sgv"] as? NSNumber)?.doubleValue, sgv >= 18.0, sgv <= 720.0 else { continue }
            guard let tsMs = (item["date"] as? NSNumber)?.int64Value, tsMs > 0 else { continue }
            let dirStr = item["direction"] as? String ?? ""
            parsed.append((tsMs, sgv, parseDirection(dirStr)))
        }
        parsed.sort { $0.tsMs < $1.tsMs }
        guard let firstTs = parsed.first?.tsMs else { return [] }

        var readings: [GlucoseReading] = []
        readings.reserveCapacity(parsed.count)
        var prevTs: Int64 = -1
        for entry in parsed {
            if entry.tsMs == prevTs { continue }
            prevTs = entry.tsMs
            let rate = readings.last.map { last in
                let dtMin = max(1.0, Double(entry.tsMs - last.timestampMs) / 60_000.0)
                return (entry.mgdl - last.glucoseMgdl) / dtMin
            } ?? 0.0
            let arrow = entry.dir == .notDetermined ? TrendArrow.fromRate(mgdlPerMin: rate) : entry.dir
            let idx = max(1, Int((entry.tsMs - firstTs) / 60_000) + 1)
            readings.append(
                GlucoseReading(
                    sensorId: "NS:FOLLOWER",
                    sessionEpoch: 0,
                    minuteIndex: idx,
                    timestampMs: entry.tsMs,
                    glucoseMgdl: entry.mgdl,
                    rawMgdl: entry.mgdl,
                    temperatureC: 34.0,
                    trend: arrow,
                    rateMgdlPerMin: rate,
                    isBackfill: true
                )
            )
        }
        return readings
    }

    private func nightscoutDirection(for trend: TrendArrow) -> String {
        switch trend {
        case .risingRapidly: return "DoubleUp"
        case .rising: return "SingleUp"
        case .risingSlowly: return "FortyFiveUp"
        case .stable: return "Flat"
        case .fallingSlowly: return "FortyFiveDown"
        case .falling: return "SingleDown"
        case .fallingRapidly: return "DoubleDown"
        case .notDetermined: return "NONE"
        }
    }

    private func parseDirection(_ s: String) -> TrendArrow {
        switch s {
        case "DoubleUp": return .risingRapidly
        case "SingleUp": return .rising
        case "FortyFiveUp": return .risingSlowly
        case "Flat": return .stable
        case "FortyFiveDown": return .fallingSlowly
        case "SingleDown": return .falling
        case "DoubleDown": return .fallingRapidly
        default: return .notDetermined
        }
    }
}
