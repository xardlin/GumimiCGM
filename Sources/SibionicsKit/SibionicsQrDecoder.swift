import Foundation

public enum SibionicsProbeSensitivity {
    private static let alphabet = Array("123456789ACDEFGHJKLMNPQRSTUVWXYZ")
    private static let identityBits = [1, 2, 3, 4, 18, 6, 7, 8, 9, 19, 11, 12, 13, 14, 16, 17, 0, 5, 10, 15]
    private static let sensitivityBits = [7, 8, 9, 0, 1, 2, 4, 5, 6, 3]

    public static func tryDecode(_ code: String?) -> Double? {
        guard let code = code?.uppercased(), code.count == 14 else { return nil }
        var values: [Int] = []
        values.reserveCapacity(14)
        for ch in code {
            guard let idx = alphabet.firstIndex(of: ch) else { return nil }
            values.append(idx)
        }
        guard (values[7] + values[11]) % 32 == 1 else { return nil }

        var batch: [Int] = []
        batch.reserveCapacity(4)
        for i in 0..<4 {
            batch.append((values[i] + values[i + 8]) % 32)
        }
        var sens: [Int] = []
        sens.reserveCapacity(3)
        for i in 0..<3 {
            sens.append((values[i] + values[i + 4] + values[i + 8]) % 32)
        }
        let batchSum = batch.reduce(0, +)
        let tailSum = values[8..<12].reduce(0, +)
        let sensSum = sens.reduce(0, +)
        let checksum = (batchSum + tailSum + sensSum) % 1024
        guard checksum == values[12] * 32 + values[13] else { return nil }

        let batchBits = permute(batch, order: identityBits)
        let year = batchBits >> 15
        let month = (batchBits >> 11) & 15
        let lot = (batchBits >> 4) & 127
        guard (1...12).contains(month), (year + month + lot) % 16 == (batchBits & 15) else { return nil }

        let serialBits = permute(Array(values[8..<12]), order: identityBits)
        let serial = serialBits >> 4
        let serialChecksum = serial / 2400 + (serial % 2400) / 100 + (serial % 100) / 10 + serial % 10
        guard serialChecksum % 16 == (serialBits & 15) else { return nil }

        let packed = sens[0] * 32 + sens[1]
        let hundredths = permute(Array(sens.prefix(2)), order: sensitivityBits)
        guard hundredths < 1000 else { return nil }
        let digitSum = packed / 100 + (packed / 10) % 10 + packed % 10
        guard sens[2] == (hundredths % 4) * 8 + digitSum % 8 else { return nil }

        let value = Double(hundredths) / 100.0
        return SibionicsSensitivity.isSupported(value) ? value : nil
    }

    private static func permute(_ values: [Int], order: [Int]) -> Int {
        let packed = values.reduce(0) { ($0 << 5) | $1 }
        return order.reduce(0) { acc, bit in
            (acc << 1) | ((packed >> (order.count - 1 - bit)) & 1)
        }
    }
}

public enum SibionicsSensitivity {
    public static let minSensitivity: Double = 0.8
    public static let maxSensitivity: Double = 2.5
    public static let defaultSensitivity: Double = 1.27

    public static func isSupported(_ value: Double) -> Bool {
        value.isFinite && value >= minSensitivity && value <= maxSensitivity
    }

    public static func normalizeBleName(_ raw: String?) -> String {
        String((raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased().filter { $0.isLetter || $0.isNumber })
    }

    public static func isSibionics2TransmitterName(_ raw: String?) -> Bool {
        let name = normalizeBleName(raw)
        guard (8...16).contains(name.count), name.hasPrefix("P") else { return false }
        let digits = name.dropFirst().prefix(3)
        return digits.count == 3 && digits.allSatisfy(\.isNumber)
    }

    public static func deriveShortCode(source: String?, fallback: String) -> String {
        let normalized = normalizeBleName(source)
        if normalized.count >= 8 {
            let prefix = String(normalized.prefix(8))
            if tryDecode(prefix) != nil { return prefix }
        }
        let shortName: String
        if normalized.count <= 11 && normalized.hasPrefix("LT") && normalized.count >= 8 {
            shortName = String((String(normalized.suffix(4)) + normalized).prefix(11))
        } else if (1...10).contains(normalized.count) {
            shortName = String(repeating: "0", count: 11 - normalized.count) + normalized
        } else if normalized.count >= 11 {
            shortName = String(normalized.prefix(11))
        } else {
            shortName = fallback
        }
        let candidate = String(shortName.prefix(8))
        return candidate.count == 8 ? candidate : fallback
    }

    public static func tryDecode(_ shortCode: String?) -> Double? {
        let norm = normalizeBleName(shortCode)
        guard norm.count >= 4 else { return nil }
        let token = String(norm.suffix(4))
        if token.allSatisfy(\.isNumber), let rawInt = Int(token) {
            let v = Double(rawInt) / 1000.0
            return isSupported(v) ? v : nil
        }
        if let dA = decodedDigits(token, base: "A") {
            let v = Double(dA) / 100.0
            if isSupported(v) { return v }
        }
        if let dP = decodedDigits(token, base: "P") {
            let v = Double(dP) / 100.0
            if isSupported(v) { return v }
        }
        return nil
    }

    public static func resolveSensitivity(shortCode: String?, variant: SibionicsVariant, probeCode: String? = nil) -> Double {
        if variant == .sibionics2, let p = SibionicsProbeSensitivity.tryDecode(probeCode) {
            return p
        }
        if let s = tryDecode(shortCode) {
            return s
        }
        if let fb = tryDecode(variant.fallbackShortCode) {
            return fb
        }
        return defaultSensitivity
    }

    private static func decodedDigits(_ token: String, base: Character) -> Int? {
        let mapped = token.uppercased().map { ch -> Character in
            switch ch {
            case "K": return "I"
            case "I": return "!"
            default: return ch
            }
        }
        guard mapped.count == 4,
              let baseVal = base.asciiValue.map(Int.init) else { return nil }
        let chars = mapped.compactMap { $0.asciiValue.map(Int.init) }
        guard chars.count == 4 else { return nil }

        let t0 = chars[0], t1 = chars[1], t2 = chars[2], t3 = chars[3]
        let out3 = (baseVal - t3) + 57
        var w9 = (t3 - baseVal) + 48

        let w10: Int
        let out2: Int
        if t2 >= baseVal {
            let w11 = t2 - baseVal
            w10 = w11 + 48
            w9 = (9 - w11) + w9
            out2 = w9
        } else {
            let w11 = t2 <= (w9 & 0xFF) ? 48 : 57
            w10 = t2
            w9 = (w11 - t2) + w9
            out2 = w9
        }

        let out1: Int
        let w11b: Int
        var w10b = w10
        if t1 >= baseVal {
            let w12 = t1 - baseVal
            w11b = w12 + 48
            w10b = (9 - w12) + w10b
            out1 = w10b
        } else {
            let w12 = (t1 <= (w10b & 0xFF) ? 48 : 57) - t1
            w11b = t1
            w10b = w12 + w10b
            out1 = w10b
        }

        let out0: Int
        if t0 >= baseVal {
            out0 = (baseVal - t0) + 9 + w11b
        } else {
            let w12 = (t0 <= (w11b & 0xFF) ? 48 : 57) - t0
            out0 = w12 + w11b
        }

        let mod = ((out0 + out1 + out2 - 0x90) % 10 + 10) % 10
        guard out3 - 48 == mod else { return nil }
        let str = String([out0, out1, out2].compactMap { UnicodeScalar($0).map(Character.init) })
        return Int(str)
    }
}

public enum SibionicsQrDecoder {
    private static let gtinPrefix = "0697283164"

    public struct DecodedSetupIdentity: Equatable, Sendable {
        public let sensorId: String
        public let displayName: String
        public let shortCode: String
        public let bleName: String
        public let probeCode: String
        public let sensitivity: Double
        public let sensitivitySourceRu: String
    }

    public static func cleanQrPayload(_ raw: String?) -> String {
        let s = (raw ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
            .replacingOccurrences(of: "]D2", with: "")
            .replacingOccurrences(of: "^]", with: "\u{001D}")
        return String(s.filter { $0.isLetter || $0.isNumber || $0 == "\u{001D}" })
    }

    public static func parseGs1Payload(_ raw: String?) -> (gtin: String, batch: String?, ai21: String)? {
        let cleaned = cleanQrPayload(raw)
        // Match ^\u{001D}?01(\d{14})11\d{6}17\d{6}10([A-Z0-9]{8,20})\u{001D}?21([A-Z0-9]{10,20})\u{001D}?$
        let pattern = #"^\x1D?01(\d{14})11\d{6}17\d{6}10([A-Z0-9]{8,20})\x1D?21([A-Z0-9]{10,20})\x1D?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned)),
              let gtinRange = Range(match.range(at: 1), in: cleaned),
              let batchRange = Range(match.range(at: 2), in: cleaned),
              let ai21Range = Range(match.range(at: 3), in: cleaned) else {
            return nil
        }
        let gtin = String(cleaned[gtinRange])
        guard gtin.hasPrefix(gtinPrefix), verifyGtin14CheckDigit(gtin) else { return nil }
        return (gtin, String(cleaned[batchRange]), String(cleaned[ai21Range]))
    }

    public static func verifyGtin14CheckDigit(_ gtin: String) -> Bool {
        let digits = gtin.compactMap { $0.wholeNumberValue }
        guard digits.count == 14 else { return false }
        let body = digits.dropLast()
        var sum = 0
        for (idx, d) in body.enumerated() {
            sum += ((body.count - idx) % 2 == 1) ? d * 3 : d
        }
        let check = (10 - (sum % 10)) % 10
        return check == digits.last
    }

    public static func buildIdentity(
        probeQrOrCode: String?,
        transmitterQrOrBleName: String?,
        variant: SibionicsVariant
    ) -> DecodedSetupIdentity {
        let parsedProbe = parseGs1Payload(probeQrOrCode)
        let parsedTx = parseGs1Payload(transmitterQrOrBleName)

        let bleCandidate: String
        if let txAi21 = parsedTx?.ai21, SibionicsSensitivity.isSibionics2TransmitterName(txAi21) {
            bleCandidate = txAi21
        } else if let txNorm = Optional(SibionicsSensitivity.normalizeBleName(transmitterQrOrBleName)), !txNorm.isEmpty {
            if parsedTx != nil {
                bleCandidate = String(txNorm.suffix(12))
            } else {
                bleCandidate = txNorm
            }
        } else if let pBatch = parsedProbe?.batch {
            bleCandidate = pBatch
        } else {
            bleCandidate = SibionicsSensitivity.normalizeBleName(probeQrOrCode)
        }

        // Probe code for Split 硅基轻享 can be the AI(21) 14-char code (e.g., EU2VCZUQPSHD5Q) or raw 14-char input
        let cleanProbeToken = SibionicsSensitivity.normalizeBleName(probeQrOrCode)
        let probeCode: String
        if let ai21 = parsedProbe?.ai21, SibionicsProbeSensitivity.tryDecode(ai21) != nil {
            probeCode = ai21
        } else if SibionicsProbeSensitivity.tryDecode(cleanProbeToken) != nil {
            probeCode = cleanProbeToken
        } else {
            probeCode = ""
        }

        let shortCode: String
        if let ai21 = parsedProbe?.ai21, ai21.count >= 8 {
            shortCode = String(ai21.prefix(8))
        } else {
            shortCode = SibionicsSensitivity.deriveShortCode(source: bleCandidate.isEmpty ? probeQrOrCode : bleCandidate, fallback: variant.fallbackShortCode)
        }

        let resolvedSens: Double
        let sourceLabel: String
        if variant == .sibionics2, let ps = SibionicsProbeSensitivity.tryDecode(probeCode) {
            resolvedSens = ps
            sourceLabel = String(format: "Заводской код сенсора (%.2f)", ps)
        } else if let sc = SibionicsSensitivity.tryDecode(shortCode) {
            resolvedSens = sc
            sourceLabel = String(format: "Код партии / QR (%.2f)", sc)
        } else if let pAi21 = parsedProbe?.ai21, let sc2 = SibionicsSensitivity.tryDecode(String(pAi21.suffix(8))) {
            resolvedSens = sc2
            sourceLabel = String(format: "Код сенсора (%.2f)", sc2)
        } else {
            let fb = SibionicsSensitivity.resolveSensitivity(shortCode: shortCode, variant: variant, probeCode: probeCode)
            resolvedSens = fb
            sourceLabel = String(format: "Стандартная для %@ (%.2f)", variant.shortLabelRu, fb)
        }

        let baseId = bleCandidate.isEmpty ? (probeCode.isEmpty ? shortCode : probeCode) : bleCandidate
        let sensorId: String
        if variant == .sibionics2, !probeCode.isEmpty, baseId != probeCode {
            // Reusable Sibionics 2 transmitter + disposable needle: keep each needle's history & V116A state isolated.
            sensorId = "SIBI:\(baseId):\(probeCode)"
        } else {
            sensorId = "SIBI:" + baseId
        }
        let displayName = bleCandidate.isEmpty ? variant.shortLabelRu : bleCandidate

        return DecodedSetupIdentity(
            sensorId: sensorId,
            displayName: displayName,
            shortCode: shortCode,
            bleName: bleCandidate,
            probeCode: probeCode,
            sensitivity: resolvedSens,
            sensitivitySourceRu: sourceLabel
        )
    }
}
