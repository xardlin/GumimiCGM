import Foundation

public enum SibionicsBleUUIDs {
    public static let serviceFF30 = "0000FF30-0000-1000-8000-00805F9B34FB"
    public static let charNotifyFF31 = "0000FF31-0000-1000-8000-00805F9B34FB"
    public static let charWriteFF32 = "0000FF32-0000-1000-8000-00805F9B34FB"
    public static let serviceBattery = "180F"
    public static let charBatteryLevel = "2A19"
    public static let serviceDeviceInfo = "180A"
    public static let charSystemId = "2A23"
}

public enum SibionicsProtocol {
    public static let readingIntervalMs: Int64 = 60_000

    private static let masterKey: [UInt8] = [
        0x01, 0x38, 0x0B, 0x9A, 0x00, 0x5B, 0x02, 0x5D,
        0xCD, 0x9E, 0xC3, 0x99, 0x09, 0x37, 0xAA, 0xE8,
    ]

    private static let v120AuthMarker: [UInt8] = [0x23, 0xF7, 0x6F, 0xD9, 0xF4]

    public enum ResponseType: Int, Equatable, Sendable {
        case authAccepted = 0x01
        case timeSyncNeeded = 0x07
        case dataRequested = 0x03
        case streamingReady = 0x08
    }

    public struct V120Entry: Equatable, Sendable {
        public let index: Int
        public let eventTimeMs: Int64
        public let rawTemperature: Int
        public let rawImpedance: Int
        public let rawGlucose: Int
        public let trend: TrendArrow
        public let reindex: Int

        public var rawMmol: Double { Double(rawGlucose) / 10.0 }
        public var rawMgdl: Double { rawMmol * GlucoseUnit.mgdlPerMmol }
        public var temperatureC: Double { Double(rawTemperature) / 10.0 }
        public var isLive: Bool { reindex == 0 }

        public func isLive(nowMs: Int64) -> Bool {
            reindex == 0 && eventTimeMs >= (nowMs - 90_000) && eventTimeMs <= (nowMs + 10 * 60_000)
        }
    }

    public struct ChineseEntry: Equatable, Sendable {
        public let index: Int
        public let rawTemperature: Int
        public let rawImpedance: Int
        public let rawGlucose: Int
        public let status: Int
        public let numOfUnreceived: Int
        public let addTimeSeconds: Int

        public var rawMmol: Double { Double(rawGlucose) / 10.0 }
        public var rawMgdl: Double { rawMmol * GlucoseUnit.mgdlPerMmol }
        public var temperatureC: Double { Double(rawTemperature) / 10.0 }
        public var isLive: Bool { numOfUnreceived == 0 }

        public func eventTimeMs(nowMs: Int64) -> Int64 {
            let offsetSeconds = addTimeSeconds - numOfUnreceived * 60
            return nowMs + Int64(min(offsetSeconds, 0)) * 1000
        }
    }

    public enum ParseResult: Equatable, Sendable {
        case handshake(ResponseType, status: UInt8, errorCode: UInt8)
        case v120Data([V120Entry])
        case chineseData([ChineseEntry])
        case chineseEcho
        case v120AuthRequired
        case checksumError(Data)
        case unknown(Data)
    }

    public static func encrypt(_ plain: Data) -> Data {
        rc4(key: masterKey, data: plain)
    }

    public static func decrypt(_ encrypted: Data) -> Data {
        encrypt(encrypted)
    }

    public static func checksum(_ bytes: Data, count: Int? = nil) -> UInt8 {
        let limit = min(count ?? bytes.count, bytes.count)
        var sum = 0
        for i in 0..<limit {
            sum = (sum + Int(bytes[bytes.startIndex + i])) & 0xFF
        }
        return UInt8((-sum) & 0xFF)
    }

    public static func verifyChecksum(_ plaintext: Data) -> Bool {
        guard plaintext.count >= 2 else { return false }
        let length = Int(plaintext[plaintext.startIndex])
        guard length < plaintext.count else { return false }
        var sum = 0
        for i in 0...length {
            sum = (sum + Int(plaintext[plaintext.startIndex + i])) & 0xFF
        }
        return sum == 0
    }

    public static func deriveSessionKey(variant: SibionicsVariant) -> Data? {
        let hex = variant.registrationKeyHex.uppercased()
        guard hex.count >= 44, hex.count % 2 == 0 else { return nil }
        var packed = Data()
        packed.reserveCapacity(hex.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let nextIdx = hex.index(idx, offsetBy: 2)
            guard let byte = UInt8(hex[idx..<nextIdx], radix: 16) else { return nil }
            packed.append(byte)
            idx = nextIdx
        }
        let decrypted = decrypt(packed)
        guard decrypted.count >= 22 else { return nil }
        var appChars: [Character] = []
        for b in decrypted.dropFirst(22) {
            if b >= 0x20 && b <= 0x7E {
                appChars.append(Character(UnicodeScalar(b)))
            } else {
                break
            }
        }
        let app = String(appChars)
        guard app.hasPrefix(variant.appId) else { return nil }
        return Data(decrypted[6..<22])
    }

    public static func normalizeMacAddress(_ raw: String?) -> String? {
        let text = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !text.isEmpty else { return nil }
        let hexOnly = text.filter { $0.isHexDigit }
        guard hexOnly.count == 12 else { return nil }
        var parts: [String] = []
        var i = hexOnly.startIndex
        while i < hexOnly.endIndex {
            let n = hexOnly.index(i, offsetBy: 2)
            parts.append(String(hexOnly[i..<n]))
            i = n
        }
        return parts.joined(separator: ":")
    }

    public static func macBytes(_ raw: String?) -> Data? {
        guard let norm = normalizeMacAddress(raw) else { return nil }
        let parts = norm.split(separator: ":")
        guard parts.count == 6 else { return nil }
        var bytes = Data()
        for p in parts {
            guard let b = UInt8(p, radix: 16) else { return nil }
            bytes.append(b)
        }
        return bytes
    }

    public static func buildAuthPacket(macAddress: Data?, sessionKey: Data) -> Data {
        let mac: [UInt8]
        if let m = macAddress, m.count == 6 {
            mac = Array(m)
        } else {
            mac = [UInt8](repeating: 0, count: 6)
        }
        precondition(sessionKey.count == 16)
        var p = Data(count: 26)
        p[0] = 0x19
        p[1] = 0x01
        p[2] = 0x00
        for i in 0..<6 { p[3 + i] = mac[5 - i] }
        let sk = Array(sessionKey)
        for i in 0..<16 { p[9 + i] = sk[i] }
        p[25] = checksum(p, count: 25)
        return encrypt(p)
    }

    public static func buildActivationPacket(unixSeconds: Int64 = Int64(Date().timeIntervalSince1970)) -> Data {
        var p = Data(count: 11)
        p[0] = 0x0A
        p[1] = 0x07
        writeU32LE(&p, offset: 2, value: UInt32(truncatingIfNeeded: unixSeconds))
        writeU32LE(&p, offset: 6, value: 1234)
        p[10] = checksum(p, count: 10)
        return encrypt(p)
    }

    public static func buildTimeSyncPacket(unixSeconds: Int64 = Int64(Date().timeIntervalSince1970)) -> Data {
        var p = Data(count: 7)
        p[0] = 0x06
        p[1] = 0x03
        writeU32LE(&p, offset: 2, value: UInt32(truncatingIfNeeded: unixSeconds))
        p[6] = checksum(p, count: 6)
        return encrypt(p)
    }

    public static func buildDataRequestPacket(lastIndex: Int) -> Data {
        var p = Data(count: 7)
        p[0] = 0x06
        p[1] = 0x08
        let clamped = UInt16(min(max(lastIndex, 0), 0xFFFF))
        writeU16LE(&p, offset: 2, value: clamped)
        p[4] = 0
        p[5] = 0
        p[6] = checksum(p, count: 6)
        return encrypt(p)
    }

    public static func buildResetPacket(resetType: Int = 0) -> Data {
        var p = Data(count: 4)
        p[0] = 0x03
        p[1] = 0x10
        p[2] = UInt8(resetType & 0xFF)
        p[3] = checksum(p, count: 3)
        return encrypt(p)
    }

    public static func buildGs1ResetPacket() -> Data {
        Data([0x24, 0xE7, 0x6F, 0x34])
    }

    public static func buildChineseResetPacket() -> Data {
        Data([0xAA, 0x55, 0x10, 0xF1])
    }

    public static func buildMaintenanceResetPacket(variant: SibionicsVariant) -> Data {
        switch variant {
        case .eu, .hematonix:
            return buildGs1ResetPacket()
        case .chinese:
            return buildChineseResetPacket()
        case .sibionics2, .gs3:
            return buildResetPacket(resetType: 0)
        }
    }

    public static func buildChineseDataRequest(lastIndex: Int, macAddress: Data?) -> Data {
        let mac: [UInt8]
        if let m = macAddress, m.count == 6 {
            mac = Array(m)
        } else {
            mac = [UInt8](repeating: 0, count: 6)
        }
        var p = Data(count: 20)
        p[0] = 0xAA
        p[1] = 0x55
        p[2] = 0x07
        let clamped = UInt16(min(max(lastIndex, 1), 0xFFFF))
        writeU16LE(&p, offset: 3, value: clamped)
        for i in 0..<6 { p[5 + i] = mac[5 - i] }
        p[19] = checksum(p, count: 19)
        return p
    }

    public static func parseV120(_ encrypted: Data) -> ParseResult {
        if Array(encrypted) == v120AuthMarker { return .v120AuthRequired }
        let plain = decrypt(encrypted)
        guard verifyChecksum(plain) else { return .checksumError(plain) }
        let length = Int(plain[0])
        if plain.count == 5 && length == 4 {
            if let resp = ResponseType(rawValue: Int(plain[1])) {
                return .handshake(resp, status: plain[2], errorCode: plain[3])
            }
            return .unknown(plain)
        }
        if plain.count > 9 && plain[1] == 0x08 {
            return parseV120Data(plain)
        }
        return .unknown(plain)
    }

    private static func parseV120Data(_ plain: Data) -> ParseResult {
        let count = Int(plain[2])
        if count == 0 { return .v120Data([]) }
        let expectedSize = 9 + count * 8 + 1
        guard plain.count >= expectedSize else { return .unknown(plain) }
        let baseIndex = Int(u16LE(plain, offset: 3))
        let baseEventMs = Int64(u32LE(plain, offset: 5)) * 1000
        var entries: [V120Entry] = []
        entries.reserveCapacity(count)
        for i in 0..<count {
            let o = 9 + i * 8
            entries.append(
                V120Entry(
                    index: baseIndex + i,
                    eventTimeMs: baseEventMs + Int64(i) * readingIntervalMs,
                    rawTemperature: Int(u16LE(plain, offset: o)),
                    rawImpedance: Int(u16LE(plain, offset: o + 2)),
                    rawGlucose: Int(u16LE(plain, offset: o + 4)),
                    trend: TrendArrow.fromFlags(Int(plain[o + 6])),
                    reindex: count - i - 1
                )
            )
        }
        return .v120Data(entries)
    }

    public static func parseChinese(_ raw: Data) -> ParseResult {
        if Array(raw) == v120AuthMarker { return .v120AuthRequired }
        if raw.count >= 3 && raw[0] == 0xAA && raw[1] == 0x55 && raw[2] == 0x07 {
            return .chineseEcho
        }
        guard raw.count >= 4, raw[0] == 0xAA, raw[1] == 0x55, raw[2] == 0x09 else {
            return .unknown(raw)
        }
        let expected = checksum(raw, count: raw.count - 1)
        guard raw.last == expected else { return .checksumError(raw) }
        let count = Int(raw[3])
        let expectedSize = 4 + count * 14 + 1
        guard raw.count >= expectedSize else { return .unknown(raw) }
        var entries: [ChineseEntry] = []
        entries.reserveCapacity(count)
        for i in 0..<count {
            let o = 4 + i * 14
            entries.append(
                ChineseEntry(
                    index: Int(u16BE(raw, offset: o)),
                    rawTemperature: Int(u16BE(raw, offset: o + 2)),
                    rawImpedance: Int(u16BE(raw, offset: o + 4)),
                    rawGlucose: Int(u16BE(raw, offset: o + 6)),
                    status: Int(u16BE(raw, offset: o + 8)),
                    numOfUnreceived: Int(u16BE(raw, offset: o + 10)),
                    addTimeSeconds: Int(u16BE(raw, offset: o + 12))
                )
            )
        }
        return .chineseData(entries)
    }

    public static func toHex(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    private static func rc4(key: [UInt8], data: Data) -> Data {
        var s = Array(0..<256)
        var j = 0
        for i in 0..<256 {
            j = (j + s[i] + Int(key[i % key.count])) & 0xFF
            s.swapAt(i, j)
        }
        var i = 0
        j = 0
        var out = Data(count: data.count)
        for k in 0..<data.count {
            i = (i + 1) & 0xFF
            j = (j + s[i]) & 0xFF
            s.swapAt(i, j)
            let stream = UInt8(s[(s[i] + s[j]) & 0xFF])
            out[k] = data[data.startIndex + k] ^ stream
        }
        return out
    }

    private static func writeU16LE(_ data: inout Data, offset: Int, value: UInt16) {
        data[offset] = UInt8(value & 0xFF)
        data[offset + 1] = UInt8((value >> 8) & 0xFF)
    }

    private static func writeU32LE(_ data: inout Data, offset: Int, value: UInt32) {
        data[offset] = UInt8(value & 0xFF)
        data[offset + 1] = UInt8((value >> 8) & 0xFF)
        data[offset + 2] = UInt8((value >> 16) & 0xFF)
        data[offset + 3] = UInt8((value >> 24) & 0xFF)
    }

    private static func u16LE(_ data: Data, offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func u16BE(_ data: Data, offset: Int) -> UInt16 {
        (UInt16(data[offset]) << 8) | UInt16(data[offset + 1])
    }

    private static func u32LE(_ data: Data, offset: Int) -> UInt32 {
        UInt32(data[offset]) |
        (UInt32(data[offset + 1]) << 8) |
        (UInt32(data[offset + 2]) << 16) |
        (UInt32(data[offset + 3]) << 24)
    }
}
