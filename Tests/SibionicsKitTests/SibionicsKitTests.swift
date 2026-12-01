import XCTest
#if canImport(CoreBluetooth)
import CoreBluetooth
#endif
@testable import SibionicsKit

final class SibionicsKitTests: XCTestCase {
    private func loadCsv(_ name: String) throws -> [String] {
        guard let url = Bundle.module.url(forResource: name, withExtension: "csv", subdirectory: "Fixtures") else {
            throw NSError(domain: "SibionicsKitTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing fixture \(name).csv"])
        }
        let text = try String(contentsOf: url, encoding: .utf8)
        return text.split(whereSeparator: \.isNewline).dropFirst().map(String.init)
    }

    func testV116AStartupHashesAndSnapshotParity() throws {
        let rows = try loadCsv("sibionics_exact_v116a_startup")
        let bridge = SibionicsAlgorithmBridge(variant: .sibionics2, sensitivity: 1.44)
        let expectedHashes: [Int: String] = [
            1: "c2fec42883fbfcab",
            2: "f6b369ff13fd358e",
            5: "0433deef56d902b4",
            50: "36626f30fef1722b",
            80: "b3c3dfb7bf444718",
            85: "7e05a7636421942d",
            100: "d825ee49e926eae3",
        ]

        for line in rows {
            let parts = line.split(separator: ",")
            let index = Int(parts[0])!
            let raw = Float(parts[1])!
            let temp = Float(parts[2])!
            let expected = Float(parts[3])!

            let actual = bridge.processCoreExact(rawMmol: raw, temperatureC: temp, index: index)
            if expected == 0 {
                XCTAssertNil(actual, "unexpected V116A output at \(index)")
            } else {
                XCTAssertNotNil(actual, "missing V116A output at \(index)")
                XCTAssertEqual(actual!, expected, accuracy: 0.0001)
            }
            if let hash = expectedHashes[index] {
                XCTAssertEqual(bridge.stateHashHex(), hash, "V116A hash mismatch at \(index)")
            }
        }
    }

    func testV115GReplayParity() throws {
        let rows = try loadCsv("sibionics_exact_v115g_replay")
        let bridge = SibionicsAlgorithmBridge(variant: .chinese, sensitivity: 1.40)
        var displayCount = 0
        for line in rows {
            let parts = line.split(separator: ",")
            let index = Int(parts[0])!
            let raw = Float(parts[1])!
            let temp = Float(parts[2])!
            let expected = Float(parts[3])!
            let actual = bridge.processCoreExact(rawMmol: raw, temperatureC: temp, index: index)
            if index % 5 != 0 {
                XCTAssertNil(actual)
            } else {
                displayCount += 1
                XCTAssertNotNil(actual)
                XCTAssertEqual(actual!, expected, accuracy: 0.0001)
            }
        }
        XCTAssertEqual(displayCount, 3153)
    }

    func testProtocolAuthResetAndSessionKeys() {
        for v in SibionicsVariant.allCases {
            let key = SibionicsProtocol.deriveSessionKey(variant: v)
            XCTAssertEqual(key?.count, 16, "key failed for \(v)")
        }
        let ecoKey = SibionicsProtocol.deriveSessionKey(variant: .sibionics2)!
        let mac = SibionicsProtocol.macBytes("AA:BB:CC:DD:EE:FF")!
        let authDec = SibionicsProtocol.decrypt(SibionicsProtocol.buildAuthPacket(macAddress: mac, sessionKey: ecoKey))
        XCTAssertTrue(SibionicsProtocol.verifyChecksum(authDec))
        XCTAssertEqual(authDec[3], 0xFF)
        XCTAssertEqual(authDec[8], 0xAA)

        let resetDec = SibionicsProtocol.decrypt(SibionicsProtocol.buildResetPacket(resetType: 0))
        XCTAssertTrue(SibionicsProtocol.verifyChecksum(resetDec))
        XCTAssertEqual(resetDec[0], 0x03)
        XCTAssertEqual(resetDec[1], 0x10)
    }

    func testSensitivityAndResetPolicy() {
        XCTAssertEqual(SibionicsSensitivity.tryDecode("46HU804E")!, 1.40, accuracy: 0.0001)
        XCTAssertNil(SibionicsSensitivity.tryDecode("LT260346HU"))

        let start: Int64 = 1_700_000_000_000
        let due22 = SibionicsResetPolicy.dueAtMs(startTimeMs: start, autoResetDays: 22)
        let dComfort = SibionicsResetPolicy.evaluate(
            nowMs: due22 - 60_000,
            startTimeMs: start,
            autoResetDays: 22,
            postponedUntilMs: 0,
            lastReminderAtMs: 0,
            glucoseMgdl: 110.0,
            rateMgdlPerMin: 0.2
        )
        XCTAssertTrue(dComfort.resetNow)
        XCTAssertFalse(dComfort.forced)
    }

    func testForecastAndDeltaAlarm() {
        let base: Int64 = 1_700_000_000_000
        var readings: [GlucoseReading] = []
        for i in 0..<10 {
            readings.append(
                GlucoseReading(
                    sensorId: "SIBI:P225",
                    sessionEpoch: 0,
                    minuteIndex: i + 1,
                    timestampMs: base + Int64(i) * 60_000,
                    glucoseMgdl: 130.0 - Double(i) * 1.5,
                    rawMgdl: 130.0,
                    temperatureC: 33.4,
                    trend: .fallingSlowly,
                    rateMgdlPerMin: -1.5
                )
            )
        }
        let fc = GlucoseForecastEngine.simulate(readings: readings, journal: [], nowMs: base + 9 * 60_000)
        XCTAssertFalse(fc.isEmpty)
        XCTAssertLessThan(fc.last!.valueMgdl, readings.last!.glucoseMgdl)
    }

    func testBatteryStabilizationAndCalibrationMath() {
        XCTAssertEqual(SibionicsBattery.parsePercent(Data([95])), 95)
        XCTAssertNil(SibionicsBattery.parsePercent(Data([200])))
        XCTAssertEqual(SibionicsBattery.stabilizationDecision(attemptCount: 1, successfulSamples: [95]), .continueReading)
        XCTAssertEqual(SibionicsBattery.stabilizationDecision(attemptCount: 3, successfulSamples: [96, 95, 95]), .stable)
        XCTAssertEqual(SibionicsBattery.stabilizationDecision(attemptCount: 5, successfulSamples: [99, 80, 95, 70, 92]), .exhausted)

        let base: Int64 = 1_700_000_000_000
        let cal = CalibrationMath.saneWeightedOls(
            targetSensorMmol: 6.5,
            targetTimestampMs: base + 300_000,
            points: [
                CalibrationPoint(sensorMmol: 5.0, referenceMmol: 5.8, timestampMs: base - 3_600_000),
                CalibrationPoint(sensorMmol: 8.0, referenceMmol: 9.1, timestampMs: base),
            ]
        )
        XCTAssertGreaterThan(cal.predictionMmol, 7.2)
        XCTAssertLessThan(cal.predictionMmol, 8.0)

        // 30-min backward ramp should smooth transition without moving older points
        var readings = (0...40).map { i in
            GlucoseReading(
                sensorId: "S1",
                sessionEpoch: 0,
                minuteIndex: i,
                timestampMs: base + Int64(i - 40) * 60_000,
                glucoseMgdl: i == 40 ? 138.0 : 120.0,
                rawMgdl: 120.0,
                temperatureC: 34.0,
                trend: .stable,
                rateMgdlPerMin: 0.0
            )
        }
        CalibrationMath.blendReferenceShiftsBackward(&readings, shifts: [(index: 40, shiftMgdl: 18.0)])
        XCTAssertEqual(readings[5].glucoseMgdl, 120.0, accuracy: 0.001)
        XCTAssertEqual(readings[25].glucoseMgdl, 129.0, accuracy: 0.1)
    }

    func testAdaptiveGlucoseForecastFitAndEncodeRoundTrip() {
        let base: Int64 = 1_700_000_000_000
        var readings: [GlucoseReading] = []
        let total = 5 * 24 * 12 // 5 days at 5m intervals
        for i in 0..<total {
            let mins = Double(i) * 5.0
            let v = 115.0 + 38.0 * sin(mins * 0.018) + 16.0 * cos(mins * 0.0044)
            readings.append(
                GlucoseReading(
                    sensorId: "S1",
                    sessionEpoch: 0,
                    minuteIndex: i * 5,
                    timestampMs: base + Int64(i) * 5 * 60_000,
                    glucoseMgdl: v,
                    rawMgdl: v,
                    temperatureC: 33.8,
                    trend: .stable,
                    rateMgdlPerMin: 0.0
                )
            )
        }
        let hist = AdaptiveHistory.fromReadings(readings)
        let nowMs = readings.last!.timestampMs
        let model = AdaptiveGlucoseForecast.fit(history: hist, nowMs: nowMs)
        XCTAssertNotNil(model)
        XCTAssertGreaterThanOrEqual(model!.trainingRows, AdaptiveGlucoseForecast.defaultMinTrainingRows)
        XCTAssertTrue(model!.reliable)
        XCTAssertLessThan(model!.holdoutRmse, model!.holdoutPersistenceRmse * 0.75)

        let encoded = model!.encodeString()
        let decoded = AdaptiveForecastModel.decodeString(encoded)
        XCTAssertEqual(decoded?.trainingRows, model?.trainingRows)

        let pts = AdaptiveGlucoseForecast.forecastPoints(model: decoded!, history: hist, originReading: readings.last!, maxHorizonMinutes: 60)
        XCTAssertGreaterThan(pts.count, 4)
    }

    func testDoseCalculatorHintsAndPreLowSuppression() {
        let sug = JournalDoseCalculator.insulinForCarbs(
            carbsGrams: 50,
            proteinGrams: 20,
            fatGrams: 10,
            macrosEnabled: false,
            glucoseMgdl: 195,
            carbRatioGramsPerUnit: 10,
            isfMgdlPerUnit: 45,
            targetMgdl: 105,
            activeInsulinUnits: 1.0
        )
        XCTAssertNotNil(sug)
        XCTAssertEqual(sug!.totalInsulinUnits, 6.0, accuracy: 0.01)

        XCTAssertTrue(ForecastLowSuppression.cobCoversLow(projectedMgdl: 55, thresholdMgdl: 70, cobGrams: 10, carbRatioGramsPerUnit: 10, isfMgdlPerUnit: 45))
        XCTAssertFalse(ForecastLowSuppression.cobCoversLow(projectedMgdl: 55, thresholdMgdl: 70, cobGrams: 2, carbRatioGramsPerUnit: 10, isfMgdlPerUnit: 45))

        let policy = ForecastLowConfidencePolicy()
        let t0: Int64 = 1_700_000_000_000
        let first = policy.evaluate(currentMgdl: 105, thresholdMgdl: 70, projectedMgdl: 62, rateMgdlPerMin: -1.5, readingTimeMs: t0, nowMs: t0)
        XCTAssertEqual(first, .confirming)
        XCTAssertFalse(first.eligible)
        let second = policy.evaluate(currentMgdl: 98, thresholdMgdl: 70, projectedMgdl: 58, rateMgdlPerMin: -1.5, readingTimeMs: t0 + 5 * 60_000, nowMs: t0 + 5 * 60_000)
        XCTAssertEqual(second, .confirmed)
        XCTAssertTrue(second.eligible)

        // StateDoseHint asymmetric checks: high stagnant -> floor to 0.5U pen step
        let highHistory = (0..<6).map { i in
            GlucoseReading(sensorId: "S1", sessionEpoch: 0, minuteIndex: i * 5, timestampMs: t0 + Int64(i) * 5 * 60_000, glucoseMgdl: 210.0, rawMgdl: 210.0, temperatureC: 34.0, trend: .stable, rateMgdlPerMin: 0.0)
        }
        let hint = StateDoseHintCalculator.evaluate(
            history: highHistory,
            targetHighMgdl: 180.0,
            doseTargetMgdl: 105.0,
            iobUnits: 0.5,
            isfMgdlPerUnit: 45.0,
            carbRatioGramsPerUnit: 10.0,
            nowMs: t0 + 25 * 60_000
        )
        XCTAssertEqual(hint?.kind, .insulin)
        XCTAssertEqual(hint?.amount ?? 0, 1.5, accuracy: 0.01)

        // Adaptive filter spike rejection + NaN resilience (NaN must NOT turn into 1.0 mmol/L)
        let filter = SibionicsAdaptiveFilter()
        var out: SibionicsAdaptiveFilter.Output?
        for m in 1...10 {
            let obs = (m == 8) ? 3.2 : 6.5
            out = filter.update(observationMmol: obs, minuteIndex: m)
        }
        XCTAssertNotNil(out)
        XCTAssertGreaterThan(out!.mmol, 5.5)
        let nanOut = filter.update(observationMmol: .nan, minuteIndex: 11)
        XCTAssertGreaterThan(nanOut.mmol, 5.5)
        XCTAssertTrue(nanOut.isArtifactDownweighted)
    }

    func testDisabledAutoResetNeverForcesReset() {
        let start: Int64 = 1_700_000_000_000
        let hard = SibionicsResetPolicy.hardDeadlineMs(startTimeMs: start)
        let d = SibionicsResetPolicy.evaluate(
            nowMs: hard + 60_000,
            startTimeMs: start,
            autoResetDays: SibionicsResetPolicy.disabledDays,
            postponedUntilMs: 0,
            lastReminderAtMs: 0,
            glucoseMgdl: 110.0,
            rateMgdlPerMin: 0.0,
            variant: .sibionics2
        )
        XCTAssertFalse(d.resetNow)
        XCTAssertFalse(d.forced)
    }

    // MARK: - v3.0 Suites (Importer, Food Catalog, Prediction Accuracy, Quiet Window & Signal Restored)

    func testJugglucoHistoryImporterCsvTsvAndGumimiFormats() {
        // 1. JugglucoNG CSV with UTF-8 BOM, quoted comma notes, CalibratedValue, meal row, and mmol/L conversion
        let ngCsv = "\u{FEFF}Timestamp,Timezone,Value,CalibratedValue,Unit,RecordType,SensorId,Carbs,Insulin,Notes\n"
            + "2026-11-01T08:00:00Z,+03:00,6.0,6.1,mmol/L,glucose,SIB-NG-1,,,\n"
            + "2026-11-01T08:00:00Z,+03:00,6.0,6.1,mmol/L,glucose,SIB-NG-1,,,\n"
            + "2026-11-01T08:05:00Z,+03:00,7.0,7.0,mmol/L,glucose,SIB-NG-1,,,\n"
            + "2026-11-01T08:06:00Z,+03:00,,,mmol/L,meal,SIB-NG-1,35,4.5,\"Завтрак, яблоко\"\n"

        let summary = JugglucoHistoryImporter.parse(ngCsv)
        XCTAssertNil(summary.errorMessageRu)
        XCTAssertEqual(summary.readings.count, 2, "Duplicate timestamp must be deduplicated")
        XCTAssertEqual(summary.journalEntries.count, 1)
        XCTAssertEqual(summary.discoveredSensorIds, ["SIB-NG-1"])
        XCTAssertEqual(summary.readings[0].glucoseMgdl, 108.1, accuracy: 0.2)
        XCTAssertEqual(summary.readings[1].glucoseMgdl, 126.1, accuracy: 0.2)
        XCTAssertEqual(summary.readings[1].rateMgdlPerMin, 3.6, accuracy: 0.15)
        XCTAssertEqual(summary.journalEntries[0].carbsGrams ?? 0, 35.0, accuracy: 0.01)
        XCTAssertEqual(summary.journalEntries[0].insulinUnits ?? 0, 4.5, accuracy: 0.01)
        XCTAssertEqual(summary.journalEntries[0].note, "Завтрак, яблоко")

        // 2. Classic Juggluco TSV
        let tsv = "Sensorid\tYYYY-mm-dd-HH:MM:SS\tUnixTime\tmmol/L\tRaw\nXX123456\t2026-11-01-08:00:00\t1793520000\t5.5\t98.0\n"
        let tsvSummary = JugglucoHistoryImporter.parse(tsv)
        XCTAssertEqual(tsvSummary.readings.count, 1)
        XCTAssertEqual(tsvSummary.readings[0].sensorId, "XX123456")
        XCTAssertEqual(tsvSummary.readings[0].timestampMs, 1_793_520_000_000)
        XCTAssertEqual(tsvSummary.readings[0].glucoseMgdl, 99.1, accuracy: 0.2)

        // 3. GumimiCGM CSV
        let gCsv = "timestamp_iso,timestamp_ms,sensor_id,epoch,index,glucose_mmol,glucose_mgdl,raw_mgdl,temp_c,impedance,trend\n"
            + "2026-11-01T08:10:00Z,1793520600000,SIB-G-1,1,10,6.2,111.7,112.0,34.2,120.5,stable\n"
        let gSummary = JugglucoHistoryImporter.parse(gCsv)
        XCTAssertEqual(gSummary.readings.count, 1)
        XCTAssertEqual(gSummary.readings[0].sensorId, "SIB-G-1")
        XCTAssertEqual(gSummary.readings[0].sessionEpoch, 1)
        XCTAssertEqual(gSummary.readings[0].minuteIndex, 10)
        XCTAssertEqual(gSummary.readings[0].glucoseMgdl, 111.7, accuracy: 0.1)
    }

    func testFoodCatalogBundledStaplesSearchAndCarbSpeed() {
        let foods = FoodCatalog.loadBundledStaples(bundle: .module, subdirectory: "Fixtures")
        XCTAssertGreaterThanOrEqual(foods.count, 230)

        let appleResults = FoodCatalog.search(items: foods, query: "яблоко")
        XCTAssertFalse(appleResults.isEmpty)
        let apple = appleResults[0]
        XCTAssertEqual(apple.nameRu, "Яблоко")
        XCTAssertEqual(apple.carbsPer100g, 11.4, accuracy: 0.05)

        guard let piece = apple.portions.first(where: { $0.kind == .piece }) else {
            return XCTFail("Apple must have piece portion")
        }
        XCTAssertEqual(piece.grams, 182.0, accuracy: 0.5)
        let meal = [SelectedFoodPortion(food: apple, grams: piece.grams)]
        XCTAssertEqual(meal[0].carbsGrams, 20.748, accuracy: 0.1)
        XCTAssertEqual(FoodCatalog.suggestedCarbSpeed(for: meal), .medium)

        let fastSugar = FoodItem(key: "custom:juice", nameRu: "Сок", carbsPer100g: 12, proteinPer100g: 0, fatPer100g: 0, fiberPer100g: 0)
        XCTAssertEqual(FoodCatalog.suggestedCarbSpeed(for: [SelectedFoodPortion(food: fastSugar, grams: 200)]), .fast)

        let fattyCustom = FoodItem(key: "custom:pizza", nameRu: "Пицца", carbsPer100g: 25, proteinPer100g: 12, fatPer100g: 18)
        XCTAssertEqual(FoodCatalog.suggestedCarbSpeed(for: [SelectedFoodPortion(food: fattyCustom, grams: 200)]), .slow)
    }

    func testPredictionAccuracyTrackerInterpolationGapAndPairedComparison() {
        let base: Int64 = 1_793_520_000_000
        let m: Int64 = 60_000
        let readings = [
            GlucoseReading(sensorId: "S1", sessionEpoch: 0, minuteIndex: 1, timestampMs: base, glucoseMgdl: 100, rawMgdl: 100, temperatureC: 34, trend: .risingSlowly, rateMgdlPerMin: 1.0),
            GlucoseReading(sensorId: "S1", sessionEpoch: 0, minuteIndex: 11, timestampMs: base + 10 * m, glucoseMgdl: 110, rawMgdl: 110, temperatureC: 34, trend: .risingSlowly, rateMgdlPerMin: 1.0),
            GlucoseReading(sensorId: "S1", sessionEpoch: 0, minuteIndex: 21, timestampMs: base + 20 * m, glucoseMgdl: 120, rawMgdl: 120, temperatureC: 34, trend: .risingSlowly, rateMgdlPerMin: 1.0),
            GlucoseReading(sensorId: "S1", sessionEpoch: 0, minuteIndex: 31, timestampMs: base + 30 * m, glucoseMgdl: 130, rawMgdl: 130, temperatureC: 34, trend: .risingSlowly, rateMgdlPerMin: 1.0),
            // 30-minute gap (>20m): interpolated +45m would be blocked, exact +60m succeeds
            GlucoseReading(sensorId: "S1", sessionEpoch: 0, minuteIndex: 61, timestampMs: base + 60 * m, glucoseMgdl: 140, rawMgdl: 140, temperatureC: 34, trend: .stable, rateMgdlPerMin: 0.3),
        ]
        let snaps = [
            RecordedForecastSnapshot(
                originTimestampMs: base,
                sensorId: "S1",
                originMgdl: 100,
                std15Mgdl: 120,
                std30Mgdl: 142,
                std60Mgdl: 150,
                ml15Mgdl: 116,
                ml30Mgdl: 133,
                ml60Mgdl: 142
            ),
            // Unmatched timestamp across >20m gap (+30m from base+15m = base+45m, falls inside 30..60m gap)
            RecordedForecastSnapshot(
                originTimestampMs: base + 15 * m,
                sensorId: "S1",
                originMgdl: 115,
                std30Mgdl: 200,
                ml30Mgdl: 200
            )
        ]

        let summary = PredictionAccuracyTracker.evaluate(snapshots: snaps, readings: readings)
        XCTAssertEqual(summary.paired30Count, 1)
        XCTAssertEqual(summary.paired30StdMaeMgdl ?? 0, 12.0, accuracy: 0.01)
        XCTAssertEqual(summary.paired30MlMaeMgdl ?? 0, 3.0, accuracy: 0.01)

        guard let std15 = summary.standardHorizons.first(where: { $0.horizonMinutes == 15 }),
              let ml15 = summary.personalMlHorizons.first(where: { $0.horizonMinutes == 15 }) else {
            return XCTFail("+15m metrics missing")
        }
        // Actual at +15m interpolated between 110 (+10m) and 120 (+20m) is 115
        XCTAssertEqual(std15.maeMgdl, 5.0, accuracy: 0.01)
        XCTAssertEqual(ml15.maeMgdl, 1.0, accuracy: 0.01)
        XCTAssertEqual(ml15.clarkeABPercent, 100.0, accuracy: 0.01)
    }

    func testQuietWindowAndSignalRestoredState() {
        let now: Int64 = 1_793_520_000_000
        let m: Int64 = 60_000
        let clamped = QuietWindowState.started(nowMs: now, durationMinutes: 48 * 60, breakthroughMinutes: 10)
        XCTAssertEqual(clamped.untilMs - now, QuietWindowState.maxDurationMs)
        XCTAssertTrue(clamped.isActive(nowMs: now + 60 * m))
        XCTAssertTrue(clamped.shouldPlaySound(kind: .urgentLow, nowMs: now + 5 * m))
        XCTAssertFalse(clamped.shouldPlaySound(kind: .high, nowMs: now + 5 * m))
        XCTAssertFalse(clamped.shouldPlaySound(kind: .low, nowMs: now + 5 * m, activeLowSinceMs: now))
        XCTAssertTrue(clamped.shouldPlaySound(kind: .low, nowMs: now + 11 * m, activeLowSinceMs: now))

        let restored = SignalRestoredState()
        XCTAssertFalse(restored.onNewReading(sensorId: "S1", readingTimestampMs: now, signalLossMinutes: 15))
        XCTAssertFalse(restored.onNewReading(sensorId: "S1", readingTimestampMs: now + 5 * m, signalLossMinutes: 15))
        XCTAssertTrue(restored.onNewReading(sensorId: "S1", readingTimestampMs: now + 21 * m, signalLossMinutes: 15))
        XCTAssertFalse(restored.onNewReading(sensorId: "S1", readingTimestampMs: now + 22 * m, signalLossMinutes: 15))
        XCTAssertFalse(restored.onNewReading(sensorId: "S2", readingTimestampMs: now + 60 * m, signalLossMinutes: 15))
    }

    func testV120LiveDetectionAndCBUUIDMatching() {
        let nowMs: Int64 = 1_795_000_000_000
        let liveEntry = SibionicsProtocol.V120Entry(
            index: 100,
            eventTimeMs: nowMs - 20_000,
            rawTemperature: 358,
            rawImpedance: 0,
            rawGlucose: 81,
            trend: .stable,
            reindex: 0
        )
        let oldBackfillTail = SibionicsProtocol.V120Entry(
            index: 50,
            eventTimeMs: nowMs - 3_600_000,
            rawTemperature: 358,
            rawImpedance: 0,
            rawGlucose: 75,
            trend: .stable,
            reindex: 0
        )
        let nonTail = SibionicsProtocol.V120Entry(
            index: 99,
            eventTimeMs: nowMs - 80_000,
            rawTemperature: 358,
            rawImpedance: 0,
            rawGlucose: 80,
            trend: .stable,
            reindex: 1
        )
        XCTAssertTrue(liveEntry.isLive(nowMs: nowMs))
        XCTAssertFalse(oldBackfillTail.isLive(nowMs: nowMs))
        XCTAssertFalse(nonTail.isLive(nowMs: nowMs))

        #if canImport(CoreBluetooth)
        XCTAssertEqual(CBUUID(string: "FF31"), CBUUID(string: SibionicsBleUUIDs.charNotifyFF31))
        XCTAssertEqual(CBUUID(string: "FF32"), CBUUID(string: SibionicsBleUUIDs.charWriteFF32))
        XCTAssertEqual(CBUUID(string: "FF30"), CBUUID(string: SibionicsBleUUIDs.serviceFF30))
        #endif

        // Real V120 DATA_REQ ACKs: 04 08 01 00 F3 (accepted) vs 04 08 00 05 EF (rejected, index not available yet)
        let okAck = Data([0x23, 0xFF, 0x6E, 0xD9, 0xFB])
        let errAck = Data([0x23, 0xFF, 0x6F, 0xDC, 0xE7])
        XCTAssertEqual(SibionicsProtocol.parseV120(okAck), .handshake(.streamingReady, status: 0x01, errorCode: 0x00))
        XCTAssertEqual(SibionicsProtocol.parseV120(errAck), .handshake(.streamingReady, status: 0x00, errorCode: 0x05))
    }

    func testSplitNeedleReplacementDistinctSensorIdAndForceResetBridge() {
        let probeA = "EU2VCZUQPSHD5Q"
        XCTAssertNotNil(SibionicsProbeSensitivity.tryDecode(probeA))

        let id1 = SibionicsQrDecoder.buildIdentity(
            probeQrOrCode: probeA,
            transmitterQrOrBleName: "P22603WGPS",
            variant: .sibionics2
        )
        let idNoProbe = SibionicsQrDecoder.buildIdentity(
            probeQrOrCode: "",
            transmitterQrOrBleName: "P22603WGPS",
            variant: .sibionics2
        )
        XCTAssertEqual(id1.bleName, "P22603WGPS")
        XCTAssertEqual(id1.probeCode, probeA)
        XCTAssertEqual(id1.sensorId, "SIBI:P22603WGPS:\(probeA)")
        XCTAssertNotEqual(id1.sensorId, idNoProbe.sensorId)

        // Switching to a new needle with the SAME sensitivity must wipe V116A state when forceReset == true
        let bridge = SibionicsAlgorithmBridge(variant: .sibionics2, sensitivity: 1.44)
        let freshHash = bridge.stateHashHex()
        _ = bridge.processMinuteSample(rawMmol: 6.5, temperatureC: 34.0, index: 1, mode: .live)
        _ = bridge.processMinuteSample(rawMmol: 6.8, temperatureC: 34.0, index: 2, mode: .live)
        let afterSamplesHash = bridge.stateHashHex()
        XCTAssertNotEqual(freshHash, afterSamplesHash)

        bridge.configure(variant: .sibionics2, sensitivity: 1.44, forceReset: false)
        XCTAssertEqual(bridge.stateHashHex(), afterSamplesHash)

        bridge.configure(variant: .sibionics2, sensitivity: 1.44, forceReset: true)
        XCTAssertEqual(bridge.stateHashHex(), freshHash)

        // Warm-up reconnect fallback at index == 1 (previousNextIndex == 2) must NOT trigger a false epoch restart
        XCTAssertFalse(
            SibionicsSessionPolicy.isConfirmedIndexRestart(
                index: 1,
                previousNextIndex: 2,
                isCurrentReading: true,
                isRehydrating: false
            )
        )
        // Genuine restart from minute >= 2 back to index 0 or 1 MUST trigger
        XCTAssertTrue(
            SibionicsSessionPolicy.isConfirmedIndexRestart(
                index: 1,
                previousNextIndex: 5,
                isCurrentReading: true,
                isRehydrating: false
            )
        )
        XCTAssertTrue(
            SibionicsSessionPolicy.isConfirmedIndexRestart(
                index: 0,
                previousNextIndex: 2,
                isCurrentReading: true,
                isRehydrating: false
            )
        )

        // AlarmEvaluator snooze persistence round-trip
        let nowMs: Int64 = 1_796_000_000_000
        let eval1 = AlarmEvaluator()
        eval1.snoozeAll(minutes: 30, nowMs: nowMs)
        let exported = eval1.exportSnoozes(nowMs: nowMs)
        let eval2 = AlarmEvaluator()
        eval2.restoreSnoozes(exported, nowMs: nowMs + 60_000)
        XCTAssertTrue(eval2.isSnoozed(.high, nowMs: nowMs + 60_000))
        XCTAssertFalse(eval2.isSnoozed(.high, nowMs: nowMs + 31 * 60_000))

        // Smoothed 5-min OLS trend rate must suppress 1-minute 0.2 mmol/L jitter from flipping to ↑↑ / ↓↓
        let m: Int64 = 60_000
        let jitterPts: [(timestampMs: Int64, glucoseMgdl: Double)] = [
            (nowMs - 5 * m, 9.5 * 18.0),
            (nowMs - 4 * m, 9.5 * 18.0),
            (nowMs - 3 * m, 9.5 * 18.0),
            (nowMs - 2 * m, 9.3 * 18.0),
            (nowMs - 1 * m, 8.9 * 18.0),
        ]
        let bounceRate = TrendArrow.smoothedRateMgdlPerMin(
            currentMgdl: 9.1 * 18.0,
            currentTimestampMs: nowMs,
            recentPoints: jitterPts
        )
        XCTAssertLessThan(bounceRate, 0.0)
        XCTAssertNotEqual(TrendArrow.fromRate(mgdlPerMin: bounceRate), .risingRapidly)

        // Genuine rapid drop (~0.6 mmol/L per min) must still report ↓↓ immediately
        let dropPts: [(timestampMs: Int64, glucoseMgdl: Double)] = [
            (nowMs - 4 * m, 12.0 * 18.0),
            (nowMs - 3 * m, 11.4 * 18.0),
            (nowMs - 2 * m, 10.8 * 18.0),
            (nowMs - 1 * m, 10.2 * 18.0),
        ]
        let dropRate = TrendArrow.smoothedRateMgdlPerMin(
            currentMgdl: 9.6 * 18.0,
            currentTimestampMs: nowMs,
            recentPoints: dropPts
        )
        XCTAssertEqual(TrendArrow.fromRate(mgdlPerMin: dropRate), .fallingRapidly)
    }
}
