import Foundation
import SQLite3
import SibionicsKit

public struct GlucoseStatsSummary: Equatable, Sendable {
    public let count: Int
    public let averageMgdl: Double
    public let gmiPercent: Double
    public let cvPercent: Double
    public let sdMgdl: Double
    public let veryLowPct: Double  // < 3.0 mmol/L (54 mg/dL)
    public let lowPct: Double      // 3.0..<3.9 mmol/L (54..<70 mg/dL)
    public let inRangePct: Double  // 3.9..10.0 mmol/L (70..180 mg/dL)
    public let highPct: Double     // >10.0..13.9 mmol/L (>180..250 mg/dL)
    public let veryHighPct: Double // > 13.9 mmol/L (> 250 mg/dL)
    public let capturePct: Double
}

public struct AgpBucket: Identifiable, Equatable, Sendable {
    public var id: Int { minuteOfDay }
    public let minuteOfDay: Int
    public let p10Mgdl: Double
    public let p25Mgdl: Double
    public let p50Mgdl: Double
    public let p75Mgdl: Double
    public let p90Mgdl: Double
}

public struct GumimiBackupEnvelope: Codable {
    public var exportedAtMs: Int64
    public var sensors: [SensorRecord]
    public var readings: [GlucoseReading]
    public var journal: [JournalEntry]
    public var customFoods: [FoodItem]?
}

public final class SQLiteStore {
    private let queue = DispatchQueue(label: "com.gumimi.cgm.sqlite", qos: .userInitiated)
    private var db: OpaquePointer?
    private let transientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(dbURL: URL? = nil) {
        let targetURL: URL
        if let provided = dbURL {
            targetURL = provided
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            targetURL = docs.appendingPathComponent("gumimi_cgm.sqlite")
        }
        try? FileManager.default.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: targetURL.deletingLastPathComponent().path
        )
        let openFlags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION
        #else
        let openFlags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        #endif
        queue.sync {
            if sqlite3_open_v2(targetURL.path, &db, openFlags, nil) == SQLITE_OK {
                exec("PRAGMA journal_mode=WAL;")
                exec("PRAGMA synchronous=NORMAL;")
                createSchema()
            }
        }
        #if os(iOS)
        for suffix in ["", "-wal", "-shm"] {
            let filePath = targetURL.path + suffix
            if FileManager.default.fileExists(atPath: filePath) {
                try? FileManager.default.setAttributes(
                    [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                    ofItemAtPath: filePath
                )
            }
        }
        #endif
    }

    public func checkpointForBackground() {
        queue.sync {
            exec("PRAGMA wal_checkpoint(PASSIVE);")
        }
    }

    deinit {
        queue.sync {
            if let db {
                sqlite3_close_v2(db)
            }
            db = nil
        }
    }

    private func exec(_ sql: String) {
        guard let db else { return }
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    private func createSchema() {
        exec("""
        CREATE TABLE IF NOT EXISTS sensors (
            sensor_id TEXT PRIMARY KEY,
            variant TEXT NOT NULL,
            display_name TEXT NOT NULL,
            ble_name TEXT NOT NULL,
            ble_peripheral_uuid TEXT NOT NULL,
            mac_address TEXT NOT NULL,
            short_code TEXT NOT NULL,
            probe_code TEXT NOT NULL,
            sensitivity REAL NOT NULL,
            calibration_offset_mmol REAL NOT NULL,
            first_started_ms INTEGER NOT NULL,
            epoch_started_ms INTEGER NOT NULL,
            session_epoch INTEGER NOT NULL,
            last_index INTEGER NOT NULL,
            auto_reset_days INTEGER NOT NULL,
            postponed_until_ms INTEGER NOT NULL,
            last_reminder_ms INTEGER NOT NULL,
            is_active INTEGER NOT NULL
        );
        """)
        exec("""
        CREATE TABLE IF NOT EXISTS readings (
            sensor_id TEXT NOT NULL,
            session_epoch INTEGER NOT NULL,
            minute_index INTEGER NOT NULL,
            timestamp_ms INTEGER NOT NULL,
            glucose_mgdl REAL NOT NULL,
            raw_mgdl REAL NOT NULL,
            temp_c REAL NOT NULL,
            impedance REAL NOT NULL DEFAULT 0,
            lower_mgdl REAL,
            upper_mgdl REAL,
            trend INTEGER NOT NULL,
            rate_mgdl_min REAL NOT NULL,
            is_backfill INTEGER NOT NULL,
            PRIMARY KEY (sensor_id, session_epoch, minute_index)
        );
        """)
        ensureColumn(table: "readings", column: "impedance", definition: "REAL NOT NULL DEFAULT 0")
        ensureColumn(table: "readings", column: "lower_mgdl", definition: "REAL")
        ensureColumn(table: "readings", column: "upper_mgdl", definition: "REAL")
        exec("CREATE INDEX IF NOT EXISTS idx_readings_time ON readings(timestamp_ms);")
        exec("""
        CREATE TABLE IF NOT EXISTS journal_entries (
            id TEXT PRIMARY KEY,
            timestamp_ms INTEGER NOT NULL,
            carbs_g REAL,
            protein_g REAL,
            fat_g REAL,
            carb_speed TEXT NOT NULL,
            insulin_u REAL,
            insulin_profile TEXT NOT NULL,
            fingerstick_mgdl REAL,
            is_calibration INTEGER NOT NULL,
            note TEXT NOT NULL
        );
        """)
        ensureColumn(table: "journal_entries", column: "protein_g", definition: "REAL")
        ensureColumn(table: "journal_entries", column: "fat_g", definition: "REAL")
        exec("CREATE INDEX IF NOT EXISTS idx_journal_time ON journal_entries(timestamp_ms);")
        exec("""
        CREATE TABLE IF NOT EXISTS algorithm_snapshots (
            sensor_id TEXT NOT NULL,
            session_epoch INTEGER NOT NULL,
            snapshot BLOB NOT NULL,
            PRIMARY KEY (sensor_id, session_epoch)
        );
        """)
        exec("""
        CREATE TABLE IF NOT EXISTS custom_foods (
            key TEXT PRIMARY KEY,
            name_ru TEXT NOT NULL,
            carbs_100 REAL NOT NULL,
            protein_100 REAL NOT NULL,
            fat_100 REAL NOT NULL,
            fiber_100 REAL NOT NULL,
            kcal_100 REAL NOT NULL
        );
        """)
        exec("""
        CREATE TABLE IF NOT EXISTS recorded_forecasts (
            sensor_id TEXT NOT NULL,
            origin_ts_ms INTEGER NOT NULL,
            origin_mgdl REAL NOT NULL,
            std_15 REAL,
            std_30 REAL,
            std_60 REAL,
            ml_15 REAL,
            ml_30 REAL,
            ml_60 REAL,
            PRIMARY KEY (sensor_id, origin_ts_ms)
        );
        """)
        exec("CREATE INDEX IF NOT EXISTS idx_forecasts_ts ON recorded_forecasts(origin_ts_ms);")
    }

    private func ensureColumn(table: String, column: String, definition: String) {
        guard let db else { return }
        var stmt: OpaquePointer?
        let checkSql = "PRAGMA table_info(\(table));"
        var exists = false
        if sqlite3_prepare_v2(db, checkSql, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if colText(stmt, 1) == column {
                    exists = true
                    break
                }
            }
            sqlite3_finalize(stmt)
        }
        if !exists {
            exec("ALTER TABLE \(table) ADD COLUMN \(column) \(definition);")
        }
    }

    // MARK: - Sensors

    public func upsertSensor(_ s: SensorRecord, deactivateOthers: Bool = false) {
        queue.sync {
            guard let db else { return }
            if deactivateOthers {
                exec("UPDATE sensors SET is_active = 0;")
            }
            let sql = """
            INSERT INTO sensors (
                sensor_id, variant, display_name, ble_name, ble_peripheral_uuid,
                mac_address, short_code, probe_code, sensitivity, calibration_offset_mmol,
                first_started_ms, epoch_started_ms, session_epoch, last_index,
                auto_reset_days, postponed_until_ms, last_reminder_ms, is_active
            ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(sensor_id) DO UPDATE SET
                variant=excluded.variant, display_name=excluded.display_name,
                ble_name=excluded.ble_name, ble_peripheral_uuid=excluded.ble_peripheral_uuid,
                mac_address=excluded.mac_address, short_code=excluded.short_code,
                probe_code=excluded.probe_code, sensitivity=excluded.sensitivity,
                calibration_offset_mmol=excluded.calibration_offset_mmol,
                first_started_ms=excluded.first_started_ms, epoch_started_ms=excluded.epoch_started_ms,
                session_epoch=excluded.session_epoch, last_index=excluded.last_index,
                auto_reset_days=excluded.auto_reset_days, postponed_until_ms=excluded.postponed_until_ms,
                last_reminder_ms=excluded.last_reminder_ms, is_active=excluded.is_active;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, s.sensorId)
            bindText(stmt, 2, s.variant.rawValue)
            bindText(stmt, 3, s.displayName)
            bindText(stmt, 4, s.bleName)
            bindText(stmt, 5, s.blePeripheralUUID)
            bindText(stmt, 6, s.macAddress)
            bindText(stmt, 7, s.shortCode)
            bindText(stmt, 8, s.probeCode)
            sqlite3_bind_double(stmt, 9, s.sensitivity)
            sqlite3_bind_double(stmt, 10, s.calibrationOffsetMmol)
            sqlite3_bind_int64(stmt, 11, s.firstStartedMs)
            sqlite3_bind_int64(stmt, 12, s.epochStartedMs)
            sqlite3_bind_int(stmt, 13, Int32(s.sessionEpoch))
            sqlite3_bind_int(stmt, 14, Int32(s.lastIndex))
            sqlite3_bind_int(stmt, 15, Int32(s.autoResetDays))
            sqlite3_bind_int64(stmt, 16, s.postponedUntilMs)
            sqlite3_bind_int64(stmt, 17, s.lastReminderMs)
            sqlite3_bind_int(stmt, 18, s.isActive ? 1 : 0)
            sqlite3_step(stmt)
        }
    }

    public func loadActiveSensor() -> SensorRecord? {
        loadAllSensors().first(where: \.isActive)
    }

    public func loadAllSensors() -> [SensorRecord] {
        queue.sync {
            guard let db else { return [] }
            let sql = "SELECT sensor_id, variant, display_name, ble_name, ble_peripheral_uuid, mac_address, short_code, probe_code, sensitivity, calibration_offset_mmol, first_started_ms, epoch_started_ms, session_epoch, last_index, auto_reset_days, postponed_until_ms, last_reminder_ms, is_active FROM sensors ORDER BY is_active DESC, first_started_ms DESC;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            var list: [SensorRecord] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let rec = SensorRecord(
                    sensorId: colText(stmt, 0),
                    variant: SibionicsVariant(rawValue: colText(stmt, 1)) ?? .sibionics2,
                    displayName: colText(stmt, 2),
                    bleName: colText(stmt, 3),
                    blePeripheralUUID: colText(stmt, 4),
                    macAddress: colText(stmt, 5),
                    shortCode: colText(stmt, 6),
                    probeCode: colText(stmt, 7),
                    sensitivity: sqlite3_column_double(stmt, 8),
                    calibrationOffsetMmol: sqlite3_column_double(stmt, 9),
                    firstStartedMs: sqlite3_column_int64(stmt, 10),
                    epochStartedMs: sqlite3_column_int64(stmt, 11),
                    sessionEpoch: Int(sqlite3_column_int(stmt, 12)),
                    lastIndex: Int(sqlite3_column_int(stmt, 13)),
                    autoResetDays: Int(sqlite3_column_int(stmt, 14)),
                    postponedUntilMs: sqlite3_column_int64(stmt, 15),
                    lastReminderMs: sqlite3_column_int64(stmt, 16),
                    isActive: sqlite3_column_int(stmt, 17) != 0
                )
                list.append(rec)
            }
            return list
        }
    }

    public func deleteSensor(sensorId: String) {
        queue.sync {
            guard let db else { return }
            for sql in [
                "DELETE FROM readings WHERE sensor_id = ?;",
                "DELETE FROM algorithm_snapshots WHERE sensor_id = ?;",
                "DELETE FROM recorded_forecasts WHERE sensor_id = ?;",
                "DELETE FROM sensors WHERE sensor_id = ?;",
            ] {
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                    bindText(stmt, 1, sensorId)
                    sqlite3_step(stmt)
                    sqlite3_finalize(stmt)
                }
            }
        }
    }

    public func deleteSensorRecordOnly(sensorId: String) {
        queue.sync {
            guard let db else { return }
            for sql in [
                "DELETE FROM algorithm_snapshots WHERE sensor_id = ?;",
                "DELETE FROM sensors WHERE sensor_id = ?;",
            ] {
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                    bindText(stmt, 1, sensorId)
                    sqlite3_step(stmt)
                    sqlite3_finalize(stmt)
                }
            }
        }
    }

    // MARK: - Readings

    public func saveReadings(_ batch: [GlucoseReading]) {
        guard !batch.isEmpty else { return }
        queue.sync {
            guard let db else { return }
            exec("BEGIN IMMEDIATE TRANSACTION;")
            let sql = """
            INSERT INTO readings (
                sensor_id, session_epoch, minute_index, timestamp_ms,
                glucose_mgdl, raw_mgdl, temp_c, impedance, lower_mgdl, upper_mgdl,
                trend, rate_mgdl_min, is_backfill
            ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(sensor_id, session_epoch, minute_index) DO UPDATE SET
                timestamp_ms=excluded.timestamp_ms,
                glucose_mgdl=excluded.glucose_mgdl,
                raw_mgdl=excluded.raw_mgdl,
                temp_c=excluded.temp_c,
                impedance=excluded.impedance,
                lower_mgdl=excluded.lower_mgdl,
                upper_mgdl=excluded.upper_mgdl,
                trend=excluded.trend,
                rate_mgdl_min=excluded.rate_mgdl_min,
                is_backfill=excluded.is_backfill;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                exec("ROLLBACK;")
                return
            }
            var batchOk = true
            for r in batch {
                sqlite3_reset(stmt)
                bindText(stmt, 1, r.sensorId)
                sqlite3_bind_int(stmt, 2, Int32(r.sessionEpoch))
                sqlite3_bind_int(stmt, 3, Int32(r.minuteIndex))
                sqlite3_bind_int64(stmt, 4, r.timestampMs)
                sqlite3_bind_double(stmt, 5, r.glucoseMgdl)
                sqlite3_bind_double(stmt, 6, r.rawMgdl)
                sqlite3_bind_double(stmt, 7, r.temperatureC)
                sqlite3_bind_double(stmt, 8, r.impedance)
                if let lo = r.lowerUncertaintyMgdl, lo.isFinite { sqlite3_bind_double(stmt, 9, lo) } else { sqlite3_bind_null(stmt, 9) }
                if let hi = r.upperUncertaintyMgdl, hi.isFinite { sqlite3_bind_double(stmt, 10, hi) } else { sqlite3_bind_null(stmt, 10) }
                sqlite3_bind_int(stmt, 11, Int32(r.trend.rawValue))
                sqlite3_bind_double(stmt, 12, r.rateMgdlPerMin)
                sqlite3_bind_int(stmt, 13, r.isBackfill ? 1 : 0)
                if sqlite3_step(stmt) != SQLITE_DONE {
                    batchOk = false
                    break
                }
            }
            sqlite3_finalize(stmt)
            exec(batchOk ? "COMMIT;" : "ROLLBACK;")
        }
    }

    public func fetchReadings(fromMs: Int64, toMs: Int64, maxRenderPoints: Int = 0) -> [GlucoseReading] {
        let raw: [GlucoseReading] = queue.sync {
            guard let db else { return [] }
            let sql = """
            SELECT sensor_id, session_epoch, minute_index, timestamp_ms, glucose_mgdl, raw_mgdl, temp_c, impedance, lower_mgdl, upper_mgdl, trend, rate_mgdl_min, is_backfill
            FROM readings
            WHERE timestamp_ms >= ? AND timestamp_ms <= ? AND sensor_id NOT LIKE 'DEMO:%'
            ORDER BY timestamp_ms ASC;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, fromMs)
            sqlite3_bind_int64(stmt, 2, toMs)
            var items: [GlucoseReading] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                items.append(decodeReadingRow(stmt))
            }
            return items
        }
        guard maxRenderPoints > 8, raw.count > maxRenderPoints else { return raw }
        return Self.minMaxDownsample(raw, targetCount: maxRenderPoints)
    }

    public func fetchEpochReadings(sensorId: String, sessionEpoch: Int) -> [GlucoseReading] {
        queue.sync {
            guard let db else { return [] }
            let sql = """
            SELECT sensor_id, session_epoch, minute_index, timestamp_ms, glucose_mgdl, raw_mgdl, temp_c, impedance, lower_mgdl, upper_mgdl, trend, rate_mgdl_min, is_backfill
            FROM readings
            WHERE sensor_id = ? AND session_epoch = ?
            ORDER BY minute_index ASC, timestamp_ms ASC;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, sensorId)
            sqlite3_bind_int(stmt, 2, Int32(sessionEpoch))
            var items: [GlucoseReading] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                items.append(decodeReadingRow(stmt))
            }
            return items
        }
    }

    private func decodeReadingRow(_ stmt: OpaquePointer?) -> GlucoseReading {
        let lower: Double? = sqlite3_column_type(stmt, 8) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 8)
        let upper: Double? = sqlite3_column_type(stmt, 9) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 9)
        return GlucoseReading(
            sensorId: colText(stmt, 0),
            sessionEpoch: Int(sqlite3_column_int(stmt, 1)),
            minuteIndex: Int(sqlite3_column_int(stmt, 2)),
            timestampMs: sqlite3_column_int64(stmt, 3),
            glucoseMgdl: sqlite3_column_double(stmt, 4),
            rawMgdl: sqlite3_column_double(stmt, 5),
            temperatureC: sqlite3_column_double(stmt, 6),
            impedance: sqlite3_column_double(stmt, 7),
            lowerUncertaintyMgdl: lower,
            upperUncertaintyMgdl: upper,
            trend: TrendArrow(rawValue: Int(sqlite3_column_int(stmt, 10))) ?? .notDetermined,
            rateMgdlPerMin: sqlite3_column_double(stmt, 11),
            isBackfill: sqlite3_column_int(stmt, 12) != 0
        )
    }

    public func clearDemoReadings(prefix: String = "DEMO:") {
        queue.sync {
            guard let db else { return }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM readings WHERE sensor_id LIKE ?;", -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, prefix + "%")
                sqlite3_step(stmt)
                sqlite3_finalize(stmt)
            }
        }
    }

    public func purgeAllDemoData() {
        queue.sync {
            guard let db else { return }
            let queries = [
                "DELETE FROM readings WHERE sensor_id LIKE 'DEMO:%';",
                "DELETE FROM sensors WHERE sensor_id LIKE 'DEMO:%';",
                "DELETE FROM algorithm_snapshots WHERE sensor_id LIKE 'DEMO:%';",
                "DELETE FROM recorded_forecasts WHERE sensor_id LIKE 'DEMO:%';",
                "DELETE FROM journal_entries WHERE note LIKE '%(демо)%';"
            ]
            for sql in queries {
                sqlite3_exec(db, sql, nil, nil, nil)
            }
        }
    }

    /// Preserves local peaks and troughs (hypos/hypers) across 4+ weeks (40,320+ 1-min rows) in O(N) time.
    public static func minMaxDownsample(_ points: [GlucoseReading], targetCount: Int) -> [GlucoseReading] {
        guard targetCount >= 4, points.count > targetCount else { return points }
        let bucketCount = max(2, targetCount / 2)
        let stride = Double(points.count) / Double(bucketCount)
        var out: [GlucoseReading] = []
        out.reserveCapacity(targetCount + 2)
        for b in 0..<bucketCount {
            let start = Int(Double(b) * stride)
            let end = min(points.count, Int(Double(b + 1) * stride))
            guard start < end else { continue }
            var minPt = points[start]
            var maxPt = points[start]
            for i in start..<end {
                let p = points[i]
                if p.glucoseMgdl < minPt.glucoseMgdl { minPt = p }
                if p.glucoseMgdl > maxPt.glucoseMgdl { maxPt = p }
            }
            if minPt.id == maxPt.id {
                out.append(minPt)
            } else if minPt.timestampMs <= maxPt.timestampMs {
                out.append(minPt)
                out.append(maxPt)
            } else {
                out.append(maxPt)
                out.append(minPt)
            }
        }
        return out
    }

    public func allKnownSensorIds() -> Set<String> {
        queue.sync {
            guard let db else { return [] }
            let sql = "SELECT sensor_id FROM sensors UNION SELECT DISTINCT sensor_id FROM readings;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            var ids = Set<String>()
            while sqlite3_step(stmt) == SQLITE_ROW {
                let s = colText(stmt, 0)
                if !s.isEmpty { ids.insert(s) }
            }
            return ids
        }
    }

    public func fetchLatestReading(sensorId: String, sessionEpoch: Int? = nil) -> GlucoseReading? {
        queue.sync {
            guard let db else { return nil }
            let sql: String
            if sessionEpoch != nil {
                sql = """
                SELECT sensor_id, session_epoch, minute_index, timestamp_ms, glucose_mgdl, raw_mgdl, temp_c, impedance, lower_mgdl, upper_mgdl, trend, rate_mgdl_min, is_backfill
                FROM readings
                WHERE sensor_id = ? AND session_epoch = ?
                ORDER BY timestamp_ms DESC, minute_index DESC
                LIMIT 1;
                """
            } else {
                sql = """
                SELECT sensor_id, session_epoch, minute_index, timestamp_ms, glucose_mgdl, raw_mgdl, temp_c, impedance, lower_mgdl, upper_mgdl, trend, rate_mgdl_min, is_backfill
                FROM readings
                WHERE sensor_id = ?
                ORDER BY timestamp_ms DESC, minute_index DESC
                LIMIT 1;
                """
            }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, sensorId)
            if let ep = sessionEpoch {
                sqlite3_bind_int(stmt, 2, Int32(ep))
            }
            guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
            return decodeReadingRow(stmt)
        }
    }

    public func maxMinuteIndex(sensorId: String, sessionEpoch: Int) -> Int? {
        queue.sync {
            guard let db else { return nil }
            let sql = "SELECT MAX(minute_index) FROM readings WHERE sensor_id = ? AND session_epoch = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, sensorId)
            sqlite3_bind_int(stmt, 2, Int32(sessionEpoch))
            guard sqlite3_step(stmt) == SQLITE_ROW,
                  sqlite3_column_type(stmt, 0) != SQLITE_NULL else {
                return nil
            }
            return Int(sqlite3_column_int(stmt, 0))
        }
    }

    public func deleteSnapshot(sensorId: String, epoch: Int) {
        queue.sync {
            guard let db else { return }
            let sql = "DELETE FROM algorithm_snapshots WHERE sensor_id = ? AND session_epoch = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, sensorId)
            sqlite3_bind_int(stmt, 2, Int32(epoch))
            sqlite3_step(stmt)
        }
    }

    // MARK: - Snapshots

    public func saveSnapshot(_ data: Data, sensorId: String, epoch: Int) {
        queue.sync {
            guard let db else { return }
            let sql = "INSERT INTO algorithm_snapshots (sensor_id, session_epoch, snapshot) VALUES (?,?,?) ON CONFLICT(sensor_id, session_epoch) DO UPDATE SET snapshot=excluded.snapshot;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, sensorId)
            sqlite3_bind_int(stmt, 2, Int32(epoch))
            _ = data.withUnsafeBytes { ptr in
                sqlite3_bind_blob(stmt, 3, ptr.baseAddress, Int32(data.count), transientDestructor)
            }
            sqlite3_step(stmt)
        }
    }

    public func loadSnapshot(sensorId: String, epoch: Int) -> Data? {
        queue.sync {
            guard let db else { return nil }
            let sql = "SELECT snapshot FROM algorithm_snapshots WHERE sensor_id = ? AND session_epoch = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, sensorId)
            sqlite3_bind_int(stmt, 2, Int32(epoch))
            guard sqlite3_step(stmt) == SQLITE_ROW, let ptr = sqlite3_column_blob(stmt, 0) else { return nil }
            let count = Int(sqlite3_column_bytes(stmt, 0))
            return Data(bytes: ptr, count: count)
        }
    }

    // MARK: - Journal

    public func upsertJournalEntry(_ e: JournalEntry) {
        queue.sync {
            guard let db else { return }
            let sql = """
            INSERT INTO journal_entries (id, timestamp_ms, carbs_g, protein_g, fat_g, carb_speed, insulin_u, insulin_profile, fingerstick_mgdl, is_calibration, note)
            VALUES (?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET
                timestamp_ms=excluded.timestamp_ms, carbs_g=excluded.carbs_g,
                protein_g=excluded.protein_g, fat_g=excluded.fat_g,
                carb_speed=excluded.carb_speed,
                insulin_u=excluded.insulin_u, insulin_profile=excluded.insulin_profile,
                fingerstick_mgdl=excluded.fingerstick_mgdl, is_calibration=excluded.is_calibration, note=excluded.note;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, e.id.uuidString)
            sqlite3_bind_int64(stmt, 2, e.timestampMs)
            if let c = e.carbsGrams { sqlite3_bind_double(stmt, 3, c) } else { sqlite3_bind_null(stmt, 3) }
            if let p = e.proteinGrams { sqlite3_bind_double(stmt, 4, p) } else { sqlite3_bind_null(stmt, 4) }
            if let f = e.fatGrams { sqlite3_bind_double(stmt, 5, f) } else { sqlite3_bind_null(stmt, 5) }
            bindText(stmt, 6, e.carbSpeed.rawValue)
            if let u = e.insulinUnits { sqlite3_bind_double(stmt, 7, u) } else { sqlite3_bind_null(stmt, 7) }
            bindText(stmt, 8, e.insulinProfile.rawValue)
            if let fg = e.fingerstickMgdl { sqlite3_bind_double(stmt, 9, fg) } else { sqlite3_bind_null(stmt, 9) }
            sqlite3_bind_int(stmt, 10, e.isCalibration ? 1 : 0)
            bindText(stmt, 11, e.note)
            sqlite3_step(stmt)
        }
    }

    public func deleteJournalEntry(id: UUID) {
        queue.sync {
            guard let db else { return }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM journal_entries WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, id.uuidString)
                sqlite3_step(stmt)
                sqlite3_finalize(stmt)
            }
        }
    }

    public func fetchJournalEntries(fromMs: Int64, toMs: Int64) -> [JournalEntry] {
        queue.sync {
            guard let db else { return [] }
            let sql = "SELECT id, timestamp_ms, carbs_g, protein_g, fat_g, carb_speed, insulin_u, insulin_profile, fingerstick_mgdl, is_calibration, note FROM journal_entries WHERE timestamp_ms >= ? AND timestamp_ms <= ? ORDER BY timestamp_ms DESC;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, fromMs)
            sqlite3_bind_int64(stmt, 2, toMs)
            var out: [JournalEntry] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = UUID(uuidString: colText(stmt, 0)) ?? UUID()
                let carbs: Double? = sqlite3_column_type(stmt, 2) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 2)
                let protein: Double? = sqlite3_column_type(stmt, 3) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 3)
                let fat: Double? = sqlite3_column_type(stmt, 4) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 4)
                let ins: Double? = sqlite3_column_type(stmt, 6) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 6)
                let fg: Double? = sqlite3_column_type(stmt, 8) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 8)
                out.append(
                    JournalEntry(
                        id: id,
                        timestampMs: sqlite3_column_int64(stmt, 1),
                        carbsGrams: carbs,
                        proteinGrams: protein,
                        fatGrams: fat,
                        carbSpeed: CarbSpeed(rawValue: colText(stmt, 5)) ?? .medium,
                        insulinUnits: ins,
                        insulinProfile: InsulinProfile(rawValue: colText(stmt, 7)) ?? .rapidNovoHumalog,
                        fingerstickMgdl: fg,
                        isCalibration: sqlite3_column_int(stmt, 9) != 0,
                        note: colText(stmt, 10)
                    )
                )
            }
            return out
        }
    }

    // MARK: - Analytics & Backups

    public func computeStats(fromMs: Int64, toMs: Int64) -> GlucoseStatsSummary {
        let rows = fetchReadings(fromMs: fromMs, toMs: toMs)
        guard !rows.isEmpty else {
            return GlucoseStatsSummary(count: 0, averageMgdl: 0, gmiPercent: 0, cvPercent: 0, sdMgdl: 0, veryLowPct: 0, lowPct: 0, inRangePct: 0, highPct: 0, veryHighPct: 0, capturePct: 0)
        }
        let n = Double(rows.count)
        let sum = rows.reduce(0.0) { $0 + $1.glucoseMgdl }
        let mean = sum / n
        let variance = rows.reduce(0.0) { acc, r in let d = r.glucoseMgdl - mean; return acc + d * d } / n
        let sd = sqrt(variance)
        let cv = mean > 0 ? (sd / mean) * 100.0 : 0.0
        let gmi = 3.31 + 0.02392 * mean

        var vl = 0, l = 0, ir = 0, h = 0, vh = 0
        for r in rows {
            let g = r.glucoseMgdl
            if g < 54.0 { vl += 1 }
            else if g < 70.0 { l += 1 }
            else if g <= 180.0 { ir += 1 }
            else if g <= 250.0 { h += 1 }
            else { vh += 1 }
        }
        let expectedMinutes = max(1.0, Double(toMs - fromMs) / 60_000.0)
        let capture = min(100.0, (n / expectedMinutes) * 100.0)
        return GlucoseStatsSummary(
            count: rows.count,
            averageMgdl: mean,
            gmiPercent: gmi,
            cvPercent: cv,
            sdMgdl: sd,
            veryLowPct: Double(vl) / n * 100.0,
            lowPct: Double(l) / n * 100.0,
            inRangePct: Double(ir) / n * 100.0,
            highPct: Double(h) / n * 100.0,
            veryHighPct: Double(vh) / n * 100.0,
            capturePct: capture
        )
    }

    public func computeAgpProfile(fromMs: Int64, toMs: Int64) -> [AgpBucket] {
        let rows = fetchReadings(fromMs: fromMs, toMs: toMs)
        guard !rows.isEmpty else { return [] }
        var buckets = [[Double]](repeating: [], count: 48) // 30-min buckets over 24h
        let cal = Calendar.current
        for r in rows {
            let d = Date(timeIntervalSince1970: Double(r.timestampMs) / 1000.0)
            let comps = cal.dateComponents([.hour, .minute], from: d)
            let mod = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
            let idx = min(47, max(0, mod / 30))
            buckets[idx].append(r.glucoseMgdl)
        }
        func percentile(_ sorted: [Double], _ p: Double) -> Double {
            guard !sorted.isEmpty else { return 0 }
            let pos = p * Double(sorted.count - 1)
            let lo = Int(floor(pos))
            let hi = min(sorted.count - 1, lo + 1)
            let frac = pos - Double(lo)
            return sorted[lo] * (1.0 - frac) + sorted[hi] * frac
        }
        var result: [AgpBucket] = []
        for idx in 0..<48 where !buckets[idx].isEmpty {
            let s = buckets[idx].sorted()
            result.append(
                AgpBucket(
                    minuteOfDay: idx * 30 + 15,
                    p10Mgdl: percentile(s, 0.10),
                    p25Mgdl: percentile(s, 0.25),
                    p50Mgdl: percentile(s, 0.50),
                    p75Mgdl: percentile(s, 0.75),
                    p90Mgdl: percentile(s, 0.90)
                )
            )
        }
        return result
    }

    // MARK: - Custom Foods & Forecast Snapshots

    public func upsertCustomFood(_ f: FoodItem) {
        queue.sync {
            guard let db else { return }
            let sql = """
            INSERT INTO custom_foods (key, name_ru, carbs_100, protein_100, fat_100, fiber_100, kcal_100)
            VALUES (?,?,?,?,?,?,?)
            ON CONFLICT(key) DO UPDATE SET
                name_ru=excluded.name_ru, carbs_100=excluded.carbs_100, protein_100=excluded.protein_100,
                fat_100=excluded.fat_100, fiber_100=excluded.fiber_100, kcal_100=excluded.kcal_100;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, f.key)
            bindText(stmt, 2, f.nameRu)
            sqlite3_bind_double(stmt, 3, f.carbsPer100g)
            sqlite3_bind_double(stmt, 4, f.proteinPer100g)
            sqlite3_bind_double(stmt, 5, f.fatPer100g)
            sqlite3_bind_double(stmt, 6, f.fiberPer100g)
            sqlite3_bind_double(stmt, 7, f.kcalPer100g)
            sqlite3_step(stmt)
        }
    }

    public func fetchCustomFoods() -> [FoodItem] {
        queue.sync {
            guard let db else { return [] }
            let sql = "SELECT key, name_ru, carbs_100, protein_100, fat_100, fiber_100, kcal_100 FROM custom_foods ORDER BY name_ru ASC;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            var out: [FoodItem] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(
                    FoodItem(
                        key: colText(stmt, 0),
                        nameRu: colText(stmt, 1),
                        nameEn: "",
                        carbsPer100g: sqlite3_column_double(stmt, 2),
                        proteinPer100g: sqlite3_column_double(stmt, 3),
                        fatPer100g: sqlite3_column_double(stmt, 4),
                        fiberPer100g: sqlite3_column_double(stmt, 5),
                        kcalPer100g: sqlite3_column_double(stmt, 6),
                        portions: [],
                        isCustom: true
                    )
                )
            }
            return out
        }
    }

    public func deleteCustomFood(key: String) {
        queue.sync {
            guard let db else { return }
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM custom_foods WHERE key = ?;", -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, key)
                sqlite3_step(stmt)
                sqlite3_finalize(stmt)
            }
        }
    }

    public func saveForecastSnapshots(_ batch: [RecordedForecastSnapshot]) {
        guard !batch.isEmpty else { return }
        queue.sync {
            guard let db else { return }
            exec("BEGIN IMMEDIATE TRANSACTION;")
            let sql = """
            INSERT INTO recorded_forecasts (sensor_id, origin_ts_ms, origin_mgdl, std_15, std_30, std_60, ml_15, ml_30, ml_60)
            VALUES (?,?,?,?,?,?,?,?,?)
            ON CONFLICT(sensor_id, origin_ts_ms) DO UPDATE SET
                origin_mgdl=excluded.origin_mgdl, std_15=excluded.std_15, std_30=excluded.std_30, std_60=excluded.std_60,
                ml_15=excluded.ml_15, ml_30=excluded.ml_30, ml_60=excluded.ml_60;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                exec("ROLLBACK;")
                return
            }
            func bindOpt(_ idx: Int32, _ v: Double?) {
                if let val = v, val.isFinite { sqlite3_bind_double(stmt, idx, val) } else { sqlite3_bind_null(stmt, idx) }
            }
            var ok = true
            for s in batch {
                sqlite3_reset(stmt)
                bindText(stmt, 1, s.sensorId)
                sqlite3_bind_int64(stmt, 2, s.originTimestampMs)
                sqlite3_bind_double(stmt, 3, s.originMgdl)
                bindOpt(4, s.std15Mgdl)
                bindOpt(5, s.std30Mgdl)
                bindOpt(6, s.std60Mgdl)
                bindOpt(7, s.ml15Mgdl)
                bindOpt(8, s.ml30Mgdl)
                bindOpt(9, s.ml60Mgdl)
                if sqlite3_step(stmt) != SQLITE_DONE {
                    ok = false
                    break
                }
            }
            sqlite3_finalize(stmt)
            exec(ok ? "COMMIT;" : "ROLLBACK;")
        }
    }

    public func fetchForecastSnapshots(fromMs: Int64, toMs: Int64) -> [RecordedForecastSnapshot] {
        queue.sync {
            guard let db else { return [] }
            let sql = "SELECT sensor_id, origin_ts_ms, origin_mgdl, std_15, std_30, std_60, ml_15, ml_30, ml_60 FROM recorded_forecasts WHERE origin_ts_ms >= ? AND origin_ts_ms <= ? ORDER BY origin_ts_ms ASC;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, fromMs)
            sqlite3_bind_int64(stmt, 2, toMs)
            func optCol(_ idx: Int32) -> Double? {
                sqlite3_column_type(stmt, idx) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, idx)
            }
            var out: [RecordedForecastSnapshot] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(
                    RecordedForecastSnapshot(
                        originTimestampMs: sqlite3_column_int64(stmt, 1),
                        sensorId: colText(stmt, 0),
                        originMgdl: sqlite3_column_double(stmt, 2),
                        std15Mgdl: optCol(3),
                        std30Mgdl: optCol(4),
                        std60Mgdl: optCol(5),
                        ml15Mgdl: optCol(6),
                        ml30Mgdl: optCol(7),
                        ml60Mgdl: optCol(8)
                    )
                )
            }
            return out
        }
    }

    public func exportJsonBackup() throws -> Data {
        let env = GumimiBackupEnvelope(
            exportedAtMs: Int64(Date().timeIntervalSince1970 * 1000),
            sensors: loadAllSensors(),
            readings: fetchReadings(fromMs: 0, toMs: Int64.max / 2),
            journal: fetchJournalEntries(fromMs: 0, toMs: Int64.max / 2),
            customFoods: fetchCustomFoods()
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(env)
    }

    public func importJsonBackup(_ data: Data) throws -> Int {
        let env = try JSONDecoder().decode(GumimiBackupEnvelope.self, from: data)
        for s in env.sensors { upsertSensor(s, deactivateOthers: false) }
        saveReadings(env.readings)
        for j in env.journal { upsertJournalEntry(j) }
        if let foods = env.customFoods {
            for f in foods { upsertCustomFood(f) }
        }
        return env.readings.count
    }

    public func exportCsvReadings() -> Data {
        let rows = fetchReadings(fromMs: 0, toMs: Int64.max / 2)
        let fmt = ISO8601DateFormatter()
        var lines = ["timestamp_iso,timestamp_ms,sensor_id,epoch,index,glucose_mmol,glucose_mgdl,raw_mgdl,temp_c,impedance,trend"]
        for r in rows {
            let iso = fmt.string(from: Date(timeIntervalSince1970: Double(r.timestampMs) / 1000.0))
            lines.append(String(format: "%@,%lld,%@,%d,%d,%.2f,%.1f,%.1f,%.1f,%.0f,%@", iso, r.timestampMs, r.sensorId, r.sessionEpoch, r.minuteIndex, r.mmolL, r.glucoseMgdl, r.rawMgdl, r.temperatureC, r.impedance, r.trend.symbol))
        }
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    private func bindText(_ stmt: OpaquePointer?, _ idx: Int32, _ value: String) {
        _ = value.withCString { cstr in
            sqlite3_bind_text(stmt, idx, cstr, -1, transientDestructor)
        }
    }

    private func colText(_ stmt: OpaquePointer?, _ idx: Int32) -> String {
        guard let c = sqlite3_column_text(stmt, idx) else { return "" }
        return String(cString: c)
    }
}
