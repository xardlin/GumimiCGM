import Foundation

public struct ImportedHistorySummary: Equatable, Sendable {
    public let readings: [GlucoseReading]
    public let journalEntries: [JournalEntry]
    public let discoveredSensorIds: [String]
    public let failedRows: Int
    public let errorMessageRu: String?

    public init(
        readings: [GlucoseReading],
        journalEntries: [JournalEntry],
        discoveredSensorIds: [String],
        failedRows: Int,
        errorMessageRu: String? = nil
    ) {
        self.readings = readings
        self.journalEntries = journalEntries
        self.discoveredSensorIds = discoveredSensorIds
        self.failedRows = failedRows
        self.errorMessageRu = errorMessageRu
    }
}

/// Imports exported glucose and treatment history from Android `JugglucoNG` CSV,
/// classic `Juggluco` TSV (`Sensorid ... UnixTime`), and `GumimiCGM` CSV.
public enum JugglucoHistoryImporter {
    private static let secondsUpperBound: Int64 = 100_000_000_000

    private enum HeaderKind {
        case gumimiCsv
        case jugglucoNgCsv
        case classicJugglucoTsv
    }

    private struct Layout {
        let kind: HeaderKind
        let timestampIndex: Int
        let sensorIdIndex: Int
        let valueIndex: Int
        let rawIndex: Int
        let tempIndex: Int
        let impedanceIndex: Int
        let epochIndex: Int
        let minuteIndexCol: Int
        let unitIndex: Int
        let fixedUnitIsMmol: Bool?
        let recordTypeIndex: Int
        let carbsIndex: Int
        let insulinIndex: Int
        let notesIndex: Int
        let minColumns: Int
    }

    public static func parse(_ text: String, defaultSensorId: String = "IMPORT:JUGGLUCO") -> ImportedHistorySummary {
        let cleaned = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let lines = cleaned.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let headerLine = lines.first else {
            return ImportedHistorySummary(readings: [], journalEntries: [], discoveredSensorIds: [], failedRows: 0, errorMessageRu: "Файл пустой.")
        }

        let delimiter: Character = headerLine.contains("\t") ? "\t" : ","
        let headers = parseDelimitedLine(headerLine, delimiter: delimiter).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let layout = resolveLayout(headers: headers) else {
            return ImportedHistorySummary(
                readings: [],
                journalEntries: [],
                discoveredSensorIds: [],
                failedRows: 0,
                errorMessageRu: "Нераспознанный заголовок файла («\(headers.first ?? "")»). Ожидается экспорт JugglucoNG (Timestamp...), Juggluco (Sensorid...) или GumimiCGM (timestamp_iso...)."
            )
        }

        var rawReadings: [GlucoseReading] = []
        var journalEntries: [JournalEntry] = []
        var failedRows = 0
        let tsParser = TimestampParser()

        for line in lines.dropFirst() {
            let cells = parseDelimitedLine(line, delimiter: delimiter)
            if layout.recordTypeIndex >= 0, layout.recordTypeIndex < cells.count {
                let recType = cells[layout.recordTypeIndex].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !recType.isEmpty && recType != "glucose" {
                    if let j = parseJournalRow(cells: cells, layout: layout, tsParser: tsParser) {
                        journalEntries.append(j)
                    }
                    continue
                }
            }

            if cells.count < layout.minColumns {
                failedRows += 1
                continue
            }

            guard let tsMs = tsParser.parseMs(cells[layout.timestampIndex]) else {
                failedRows += 1
                continue
            }

            guard let valueNum = parseDouble(cells[layout.valueIndex]) else {
                failedRows += 1
                continue
            }

            let rawNum = (layout.rawIndex >= 0 && layout.rawIndex < cells.count ? parseDouble(cells[layout.rawIndex]) : nil) ?? valueNum

            let isMmol: Bool
            if let fixed = layout.fixedUnitIsMmol {
                isMmol = fixed
            } else if layout.unitIndex >= 0 && layout.unitIndex < cells.count {
                isMmol = cells[layout.unitIndex].lowercased().contains("mmol")
            } else {
                isMmol = false
            }

            let mgdl = isMmol ? (valueNum * GlucoseUnit.mgdlPerMmol) : valueNum
            let rawMgdl = isMmol ? (rawNum * GlucoseUnit.mgdlPerMmol) : rawNum
            guard mgdl.isFinite, mgdl >= 18.0, mgdl <= 720.0 else {
                failedRows += 1
                continue
            }

            let sid: String
            if layout.sensorIdIndex >= 0 && layout.sensorIdIndex < cells.count {
                let rawSid = cells[layout.sensorIdIndex].trimmingCharacters(in: .whitespacesAndNewlines)
                sid = rawSid.isEmpty ? defaultSensorId : rawSid
            } else {
                sid = defaultSensorId
            }

            let epoch = (layout.epochIndex >= 0 && layout.epochIndex < cells.count) ? (Int(cells[layout.epochIndex].trimmingCharacters(in: .whitespaces)) ?? 0) : 0
            let idx = (layout.minuteIndexCol >= 0 && layout.minuteIndexCol < cells.count) ? (Int(cells[layout.minuteIndexCol].trimmingCharacters(in: .whitespaces)) ?? -1) : -1
            let tempC = (layout.tempIndex >= 0 && layout.tempIndex < cells.count ? parseDouble(cells[layout.tempIndex]) : nil) ?? 34.0
            let imp = (layout.impedanceIndex >= 0 && layout.impedanceIndex < cells.count ? parseDouble(cells[layout.impedanceIndex]) : nil) ?? 0.0

            rawReadings.append(
                GlucoseReading(
                    sensorId: sid,
                    sessionEpoch: epoch,
                    minuteIndex: idx,
                    timestampMs: tsMs,
                    glucoseMgdl: (mgdl * 10.0).rounded() / 10.0,
                    rawMgdl: (max(18.0, rawMgdl) * 10.0).rounded() / 10.0,
                    temperatureC: tempC.isFinite ? tempC : 34.0,
                    impedance: imp.isFinite ? imp : 0.0,
                    trend: .stable,
                    rateMgdlPerMin: 0.0,
                    isBackfill: true
                )
            )
        }

        // Group by (sensorId, sessionEpoch), sort by time, deduplicate timestamps, assign indices & rates
        let grouped = Dictionary(grouping: rawReadings) { "\($0.sensorId)|\($0.sessionEpoch)" }
        var normalizedReadings: [GlucoseReading] = []
        normalizedReadings.reserveCapacity(rawReadings.count)

        for (_, group) in grouped {
            let sorted = group.sorted { $0.timestampMs < $1.timestampMs }
            var deduped: [GlucoseReading] = []
            var prevTs: Int64 = -1
            let firstTs = sorted.first?.timestampMs ?? 0
            for var r in sorted {
                if r.timestampMs == prevTs { continue }
                prevTs = r.timestampMs
                if r.minuteIndex < 0 {
                    r.minuteIndex = max(1, Int((r.timestampMs - firstTs) / 60_000) + 1)
                }
                if let last = deduped.last {
                    let dtMin = max(1.0, Double(r.timestampMs - last.timestampMs) / 60_000.0)
                    let rate = (r.glucoseMgdl - last.glucoseMgdl) / dtMin
                    r.rateMgdlPerMin = rate
                    r.trend = TrendArrow.fromRate(mgdlPerMin: rate)
                }
                deduped.append(r)
            }
            normalizedReadings.append(contentsOf: deduped)
        }

        normalizedReadings.sort { $0.timestampMs < $1.timestampMs }
        let sensors = Array(Set(normalizedReadings.map(\.sensorId))).sorted()
        return ImportedHistorySummary(
            readings: normalizedReadings,
            journalEntries: journalEntries,
            discoveredSensorIds: sensors,
            failedRows: failedRows,
            errorMessageRu: normalizedReadings.isEmpty ? "Подходящих записей уровня глюкозы в файле не найдено." : nil
        )
    }

    private static func resolveLayout(headers: [String]) -> Layout? {
        guard let first = headers.first else { return nil }
        let firstLow = first.lowercased()
        let lowerMap = Dictionary(headers.enumerated().map { ($0.element.lowercased(), $0.offset) }, uniquingKeysWith: { a, _ in a })

        if firstLow == "timestamp_iso" {
            let tsIdx = lowerMap["timestamp_ms"] ?? lowerMap["timestamp_iso"] ?? 0
            let sidIdx = lowerMap["sensor_id"] ?? -1
            let epochIdx = lowerMap["epoch"] ?? -1
            let idxCol = lowerMap["index"] ?? -1
            let mgdlIdx = lowerMap["glucose_mgdl"] ?? lowerMap["glucose_mmol"] ?? min(6, max(1, headers.count - 1))
            let rawIdx = lowerMap["raw_mgdl"] ?? mgdlIdx
            let tempIdx = lowerMap["temp_c"] ?? -1
            let impIdx = lowerMap["impedance"] ?? -1
            let onlyMmol = lowerMap["glucose_mgdl"] == nil && lowerMap["glucose_mmol"] != nil
            return Layout(
                kind: .gumimiCsv,
                timestampIndex: tsIdx,
                sensorIdIndex: sidIdx,
                valueIndex: mgdlIdx,
                rawIndex: rawIdx,
                tempIndex: tempIdx,
                impedanceIndex: impIdx,
                epochIndex: epochIdx,
                minuteIndexCol: idxCol,
                unitIndex: -1,
                fixedUnitIsMmol: onlyMmol,
                recordTypeIndex: -1,
                carbsIndex: -1,
                insulinIndex: -1,
                notesIndex: -1,
                minColumns: max(tsIdx, mgdlIdx) + 1
            )
        }

        if firstLow.hasPrefix("timestamp") {
            let valIdx = lowerMap["value"] ?? min(2, max(1, headers.count - 1))
            let rawIdx = lowerMap["rawvalue"] ?? valIdx
            let unitIdx = lowerMap["unit"] ?? -1
            let sidIdx = lowerMap["sensorid"] ?? lowerMap["sensor"] ?? lowerMap["sensorserial"] ?? -1
            let recIdx = lowerMap["recordtype"] ?? -1
            let carbsIdx = lowerMap["carbs"] ?? lowerMap["carbohydrates"] ?? -1
            let insIdx = lowerMap["insulin"] ?? -1
            let noteIdx = lowerMap["notes"] ?? lowerMap["note"] ?? -1
            return Layout(
                kind: .jugglucoNgCsv,
                timestampIndex: 0,
                sensorIdIndex: sidIdx,
                valueIndex: valIdx,
                rawIndex: rawIdx,
                tempIndex: -1,
                impedanceIndex: -1,
                epochIndex: -1,
                minuteIndexCol: -1,
                unitIndex: unitIdx,
                fixedUnitIsMmol: nil,
                recordTypeIndex: recIdx,
                carbsIndex: carbsIdx,
                insulinIndex: insIdx,
                notesIndex: noteIdx,
                minColumns: max(1, max(valIdx, max(rawIdx, unitIdx)) + 1)
            )
        }

        if firstLow == "sensorid" {
            let tsIdx = headers.firstIndex { $0.caseInsensitiveCompare("UnixTime") == .orderedSame }
                ?? headers.firstIndex { $0.lowercased().hasPrefix("yyyy") }
                ?? -1
            guard tsIdx >= 0 else { return nil }
            let unitCols: Set<String> = ["mmol/l", "mg/dl", "both", "undetermined"]
            guard let valIdx = headers.firstIndex(where: { unitCols.contains($0.lowercased()) }) else { return nil }
            let valHeaderLow = headers[valIdx].lowercased()
            let rawIdx = headers.firstIndex { $0.caseInsensitiveCompare("Raw") == .orderedSame } ?? valIdx
            return Layout(
                kind: .classicJugglucoTsv,
                timestampIndex: tsIdx,
                sensorIdIndex: 0,
                valueIndex: valIdx,
                rawIndex: rawIdx,
                tempIndex: -1,
                impedanceIndex: -1,
                epochIndex: -1,
                minuteIndexCol: -1,
                unitIndex: -1,
                fixedUnitIsMmol: valHeaderLow == "mmol/l",
                recordTypeIndex: -1,
                carbsIndex: -1,
                insulinIndex: -1,
                notesIndex: -1,
                minColumns: max(tsIdx, max(valIdx, rawIdx)) + 1
            )
        }

        return nil
    }

    private static func parseJournalRow(cells: [String], layout: Layout, tsParser: TimestampParser) -> JournalEntry? {
        guard layout.timestampIndex < cells.count, let tsMs = tsParser.parseMs(cells[layout.timestampIndex]) else {
            return nil
        }
        let carbs = (layout.carbsIndex >= 0 && layout.carbsIndex < cells.count) ? parseDouble(cells[layout.carbsIndex]) : nil
        let insulin = (layout.insulinIndex >= 0 && layout.insulinIndex < cells.count) ? parseDouble(cells[layout.insulinIndex]) : nil
        let note = (layout.notesIndex >= 0 && layout.notesIndex < cells.count) ? cells[layout.notesIndex].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        guard (carbs ?? 0) > 0 || (insulin ?? 0) > 0 || !note.isEmpty else { return nil }
        return JournalEntry(
            timestampMs: tsMs,
            carbsGrams: (carbs ?? 0) > 0 ? carbs : nil,
            insulinUnits: (insulin ?? 0) > 0 ? insulin : nil,
            note: note
        )
    }

    private static func parseDouble(_ raw: String) -> Double? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard !s.isEmpty, let v = Double(s), v.isFinite else { return nil }
        return v
    }

    private struct TimestampParser {
        private let isoStandard = ISO8601DateFormatter()
        private let isoFractional: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f
        }()
        private let fallbackFormatters: [DateFormatter] = {
            let patterns = ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm"]
            return patterns.map { pat in
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX")
                f.timeZone = .current
                f.dateFormat = pat
                return f
            }
        }()

        private static func safeMillis(_ date: Date) -> Int64? {
            let ms = date.timeIntervalSince1970 * 1000.0
            guard ms.isFinite, ms >= 0, ms <= 4_102_444_800_000.0 else { return nil }
            return Int64(ms)
        }

        func parseMs(_ text: String) -> Int64? {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if let epoch = Int64(trimmed) {
                if epoch > 0 && epoch < JugglucoHistoryImporter.secondsUpperBound {
                    return epoch * 1000
                }
                if epoch >= JugglucoHistoryImporter.secondsUpperBound && epoch <= 4_102_444_800_000 {
                    return epoch
                }
                return nil
            }
            if let d = isoStandard.date(from: trimmed) { return Self.safeMillis(d) }
            if let d = isoFractional.date(from: trimmed) { return Self.safeMillis(d) }
            for fmt in fallbackFormatters {
                if let d = fmt.date(from: trimmed) { return Self.safeMillis(d) }
            }
            return nil
        }
    }

    public static func parseDelimitedLine(_ line: String, delimiter: Character) -> [String] {
        var cells: [String] = []
        var current = ""
        var inQuotes = false
        var idx = line.startIndex
        while idx < line.endIndex {
            let ch = line[idx]
            let nextIdx = line.index(after: idx)
            if ch == "\"" {
                if inQuotes && nextIdx < line.endIndex && line[nextIdx] == "\"" {
                    current.append("\"")
                    idx = line.index(after: nextIdx)
                    continue
                }
                inQuotes.toggle()
            } else if ch == delimiter && !inQuotes {
                cells.append(current)
                current = ""
            } else {
                current.append(ch)
            }
            idx = nextIdx
        }
        cells.append(current)
        return cells
    }
}
