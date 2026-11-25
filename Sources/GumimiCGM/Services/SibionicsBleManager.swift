import Foundation
import Combine
@preconcurrency import CoreBluetooth
#if canImport(UIKit)
import UIKit
#endif
import SibionicsKit

public struct DiscoveredBleDevice: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let rssi: Int
    public let candidateMac: String?
}

public enum BleConnectionState: Equatable, Sendable {
    case idle
    case bluetoothOff(String)
    case scanning
    case connecting(String)
    case authenticating
    case streaming
    case needsMacAddress
    case error(String)

    public var labelRu: String {
        switch self {
        case .idle: return "Отключено"
        case .bluetoothOff(let msg): return msg
        case .scanning: return "Поиск датчика..."
        case .connecting(let name): return "Подключение к \(name)..."
        case .authenticating: return "Авторизация..."
        case .streaming: return "На связи"
        case .needsMacAddress: return "Нужен MAC-адрес трансмиттера"
        case .error(let msg): return msg
        }
    }

    public var isConnected: Bool {
        if case .streaming = self { return true }
        return false
    }
}

public struct BlePacketSample: Sendable {
    public let index: Int
    public let eventTimeMs: Int64
    public let rawMmol: Double
    public let temperatureC: Double
    public let impedance: Double
    public let trend: TrendArrow
    public let isLive: Bool

    public init(
        index: Int,
        eventTimeMs: Int64,
        rawMmol: Double,
        temperatureC: Double,
        impedance: Double = 0.0,
        trend: TrendArrow,
        isLive: Bool
    ) {
        self.index = index
        self.eventTimeMs = eventTimeMs
        self.rawMmol = rawMmol
        self.temperatureC = temperatureC
        self.impedance = impedance
        self.trend = trend
        self.isLive = isLive
    }
}

@MainActor
public final class SibionicsBleManager: NSObject, ObservableObject {
    private static let uuidServiceFF30 = CBUUID(string: SibionicsBleUUIDs.serviceFF30)
    private static let uuidNotifyFF31 = CBUUID(string: SibionicsBleUUIDs.charNotifyFF31)
    private static let uuidWriteFF32 = CBUUID(string: SibionicsBleUUIDs.charWriteFF32)
    private static let uuidServiceBattery = CBUUID(string: SibionicsBleUUIDs.serviceBattery)
    private static let uuidBatteryLevel = CBUUID(string: SibionicsBleUUIDs.charBatteryLevel)
    private static let uuidServiceDeviceInfo = CBUUID(string: SibionicsBleUUIDs.serviceDeviceInfo)
    private static let uuidSystemId = CBUUID(string: SibionicsBleUUIDs.charSystemId)
    private static let maxPersistedLogBytes = 64 * 1024
    private static let keptPersistedLogLines = 200

    private static var diagLogURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ble_diag.log")
    }

    @Published public private(set) var connectionState: BleConnectionState = .idle
    @Published public private(set) var discoveredDevices: [DiscoveredBleDevice] = []
    @Published public private(set) var batteryLevel: Int?
    @Published public private(set) var logs: [String] = []

    public var onSamplesReceived: (@MainActor ([BlePacketSample]) -> Void)?
    public var onResetConfirmedBySensor: (@MainActor () -> Void)?
    public var onPeripheralBound: (@MainActor (UUID, String?, String?) -> Void)?

    private var central: CBCentralManager!
    private var activePeripheral: CBPeripheral?
    private var notifyChar: CBCharacteristic?
    private var writeChar: CBCharacteristic?
    private var batteryChar: CBCharacteristic?
    private var systemIdChar: CBCharacteristic?

    private var targetSensor: SensorRecord?
    private var cursorIndex: Int = 1
    private var authAttemptedThisConnection = false
    private var chinesePollTimer: Timer?
    private var candidateMacFromAdv: String?
    private var candidateMacFromSystemId: String?

    private var batteryReadAttempts = 0
    private var batterySamples: [Int] = []
    private var lastActivityDate = Date()
    private var lastDataSampleDate: Date?
    private var streamingEnteredDate: Date?
    private var lastDataRequestIndexSent: Int = 0
    private var dataRequestFallbackAttempts: Int = 0
    private var watchdogPollAttemptedForStall = false
    #if canImport(UIKit)
    private var bgTaskId: UIBackgroundTaskIdentifier = .invalid
    private var bgTaskReleaseTimer: Timer?
    #endif

    private let logFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    public override init() {
        super.init()
        loadPersistedLogs()
        central = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [
                CBCentralManagerOptionRestoreIdentifierKey: "com.gumimi.cgm.central",
                CBCentralManagerOptionShowPowerAlertKey: true,
            ]
        )
    }

    public func appendExternalLog(_ msg: String) {
        log(msg)
    }

    private func log(_ msg: String) {
        let line = "[\(logFormatter.string(from: Date()))] \(msg)"
        logs.append(line)
        if logs.count > 300 { logs.removeFirst(logs.count - 300) }
        appendPersistedLog(line)
    }

    private func loadPersistedLogs() {
        guard let url = Self.diagLogURL,
              let content = try? String(contentsOf: url, encoding: .utf8) else { return }
        let loaded = content.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        if loaded.count > 150 {
            logs = Array(loaded.suffix(150))
        } else {
            logs = loaded
        }
    }

    private func appendPersistedLog(_ line: String) {
        guard let url = Self.diagLogURL else { return }
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            #if os(iOS)
            let attrs: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
            fm.createFile(atPath: url.path, contents: Data((line + "\n").utf8), attributes: attrs)
            #else
            fm.createFile(atPath: url.path, contents: Data((line + "\n").utf8), attributes: nil)
            #endif
            return
        }
        if let fh = try? FileHandle(forWritingTo: url) {
            _ = try? fh.seekToEnd()
            try? fh.write(contentsOf: Data((line + "\n").utf8))
            try? fh.close()
        }
        if let attrs = try? fm.attributesOfItem(atPath: url.path),
           let size = (attrs[.size] as? NSNumber)?.intValue,
           size > Self.maxPersistedLogBytes,
           let text = try? String(contentsOf: url, encoding: .utf8) {
            let trimmed = text.split(separator: "\n", omittingEmptySubsequences: true).suffix(Self.keptPersistedLogLines)
            try? (trimmed.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func holdBackgroundExecutionBurst() {
        #if canImport(UIKit)
        bgTaskReleaseTimer?.invalidate()
        if bgTaskId == .invalid {
            bgTaskId = UIApplication.shared.beginBackgroundTask(withName: "SibionicsBLE") { [weak self] in
                MainActor.assumeIsolated {
                    self?.endBackgroundExecutionBurst()
                }
            }
        }
        bgTaskReleaseTimer = Timer.scheduledTimer(withTimeInterval: 8.0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.endBackgroundExecutionBurst()
            }
        }
        #endif
    }

    private func endBackgroundExecutionBurst() {
        #if canImport(UIKit)
        bgTaskReleaseTimer?.invalidate()
        bgTaskReleaseTimer = nil
        if bgTaskId != .invalid {
            UIApplication.shared.endBackgroundTask(bgTaskId)
            bgTaskId = .invalid
        }
        #endif
    }

    public func clearLogs() {
        logs.removeAll()
        if let url = Self.diagLogURL {
            try? FileManager.default.removeItem(at: url)
        }
    }

    public func startScanForWizard() {
        discoveredDevices.removeAll()
        guard central.state == .poweredOn else {
            connectionState = .bluetoothOff("Включите Bluetooth на iPhone")
            return
        }
        connectionState = .scanning
        log("BLE scan started (wizard)")
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    public func stopScan() {
        central.stopScan()
        if case .scanning = connectionState { connectionState = .idle }
    }

    public func connect(to sensor: SensorRecord, cursorIndex: Int) {
        let clampedCursor = max(cursorIndex, 0)
        if let uuid = UUID(uuidString: sensor.blePeripheralUUID),
           let active = activePeripheral,
           active.identifier == uuid {
            if active.state == .connected {
                if notifyChar?.isNotifying == true, writeChar != nil {
                    self.targetSensor = sensor
                    self.cursorIndex = clampedCursor
                    self.authAttemptedThisConnection = false
                    self.lastActivityDate = Date()
                    log("Re-authenticating active connection for \(sensor.displayName) idx=\(clampedCursor)")
                    beginAuthenticationOrChinesePoll()
                    return
                }
                self.targetSensor = sensor
                self.cursorIndex = clampedCursor
                self.authAttemptedThisConnection = false
                self.lastActivityDate = Date()
                self.connectionState = .connecting(sensor.displayName)
                log("Discovering services on connected peripheral \(uuid.uuidString)")
                active.discoverServices([Self.uuidServiceFF30, Self.uuidServiceBattery, Self.uuidServiceDeviceInfo])
                return
            } else if active.state == .connecting {
                self.targetSensor = sensor
                self.cursorIndex = clampedCursor
                self.lastActivityDate = Date()
                self.connectionState = .connecting(sensor.displayName)
                return
            }
        }

        self.targetSensor = sensor
        self.cursorIndex = clampedCursor
        self.lastActivityDate = Date()

        guard central.state == .poweredOn else {
            if central.state == .poweredOff {
                connectionState = .bluetoothOff("Bluetooth выключен")
            }
            return
        }

        disconnectInternal(keepTarget: true)

        if let uuid = UUID(uuidString: sensor.blePeripheralUUID),
           let known = central.retrievePeripherals(withIdentifiers: [uuid]).first {
            log("Connecting to saved peripheral \(uuid.uuidString)")
            attachAndConnect(known)
            return
        }

        connectionState = .scanning
        log("Scanning for sensor \(sensor.displayName) (\(sensor.bleName))")
        #if canImport(UIKit)
        let inBackground = UIApplication.shared.applicationState == .background
        #else
        let inBackground = false
        #endif
        central.scanForPeripherals(
            withServices: inBackground ? [Self.uuidServiceFF30] : nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
    }

    public func ensureHealthyConnection() {
        guard let s = targetSensor, central.state == .poweredOn else { return }
        let elapsed = Date().timeIntervalSince(lastActivityDate)
        switch connectionState {
        case .idle:
            log("Watchdog: idle with target -> reconnecting")
            connect(to: s, cursorIndex: cursorIndex)
        case .error:
            if elapsed > 15 {
                log("Watchdog: retrying after error")
                connect(to: s, cursorIndex: cursorIndex)
            }
        case .connecting:
            // Do not cancel an active pending CoreBluetooth connect() — iOS wakes the app when the transmitter advertises.
            if activePeripheral == nil || activePeripheral?.state == .disconnected {
                log("Watchdog: peripheral not pending connect -> reconnecting")
                connect(to: s, cursorIndex: cursorIndex)
            }
        case .authenticating:
            if elapsed > 35 {
                log("Watchdog: stalled in \(connectionState.labelRu) -> reconnecting")
                disconnectInternal(keepTarget: true)
                connect(to: s, cursorIndex: cursorIndex)
            }
        case .streaming:
            let lastDataOrStart = max(lastDataSampleDate ?? .distantPast, streamingEnteredDate ?? lastActivityDate)
            let dataSilentSec = Date().timeIntervalSince(lastDataOrStart)
            if activePeripheral == nil || activePeripheral?.state != .connected || writeChar == nil {
                log("Watchdog: streaming peripheral disconnected -> reconnecting")
                connect(to: s, cursorIndex: cursorIndex)
            } else if dataSilentSec > 115 {
                log("Watchdog: no new data for \(Int(dataSilentSec))s -> full reconnect")
                disconnectInternal(keepTarget: true)
                connect(to: s, cursorIndex: cursorIndex)
            } else if dataSilentSec > 75 && !watchdogPollAttemptedForStall, let p = activePeripheral, let wc = writeChar {
                watchdogPollAttemptedForStall = true
                dataRequestFallbackAttempts = 0
                lastDataRequestIndexSent = cursorIndex
                log("Watchdog: no new data for \(Int(dataSilentSec))s -> polling idx=\(cursorIndex)")
                if s.variant.prefersChineseProtocol {
                    writePacket(
                        SibionicsProtocol.buildChineseDataRequest(lastIndex: cursorIndex, macAddress: resolvedMacBytes(for: s)),
                        to: p,
                        char: wc,
                        label: "WATCHDOG_CN(\(cursorIndex))"
                    )
                } else {
                    writePacket(
                        SibionicsProtocol.buildDataRequestPacket(lastIndex: cursorIndex),
                        to: p,
                        char: wc,
                        label: "WATCHDOG_REQ(\(cursorIndex))"
                    )
                }
            }
        default:
            break
        }
    }

    public func updateCursor(_ nextIndex: Int) {
        cursorIndex = max(nextIndex, 0)
    }

    public func disconnect() {
        targetSensor = nil
        disconnectInternal(keepTarget: false)
        connectionState = .idle
    }

    private func disconnectInternal(keepTarget: Bool) {
        chinesePollTimer?.invalidate()
        chinesePollTimer = nil
        central.stopScan()
        if let p = activePeripheral {
            central.cancelPeripheralConnection(p)
        }
        activePeripheral = nil
        notifyChar = nil
        writeChar = nil
        batteryChar = nil
        systemIdChar = nil
        authAttemptedThisConnection = false
        batteryReadAttempts = 0
        batterySamples.removeAll()
        streamingEnteredDate = nil
        dataRequestFallbackAttempts = 0
        watchdogPollAttemptedForStall = false
        if !keepTarget { targetSensor = nil }
    }

    private func attachAndConnect(_ peripheral: CBPeripheral) {
        central.stopScan()
        activePeripheral = peripheral
        peripheral.delegate = self
        authAttemptedThisConnection = false
        batteryReadAttempts = 0
        batterySamples.removeAll()
        lastActivityDate = Date()
        let name = peripheral.name ?? targetSensor?.displayName ?? "Sibionics"
        connectionState = .connecting(name)
        central.connect(peripheral, options: [
            CBConnectPeripheralOptionNotifyOnDisconnectionKey: true,
            CBConnectPeripheralOptionNotifyOnNotificationKey: true
        ])
    }

    @discardableResult
    public func sendResetCommand() -> Bool {
        guard let sensor = targetSensor, let p = activePeripheral, let wc = writeChar else {
            log("Reset aborted: not connected")
            return false
        }
        let packet = SibionicsProtocol.buildMaintenanceResetPacket(variant: sensor.variant)
        writePacket(packet, to: p, char: wc, label: "RESET")
        return true
    }

    private func writePacket(_ data: Data, to peripheral: CBPeripheral, char: CBCharacteristic, label: String) {
        let type: CBCharacteristicWriteType = char.properties.contains(.write) ? .withResponse : .withoutResponse
        log("TX [\(label)] (\(data.count)B): \(SibionicsProtocol.toHex(data))")
        peripheral.writeValue(data, for: char, type: type)
    }

    private func resolvedMacBytes(for sensor: SensorRecord) -> Data? {
        if let explicit = SibionicsProtocol.macBytes(sensor.macAddress) { return explicit }
        if let sys = SibionicsProtocol.macBytes(candidateMacFromSystemId) { return sys }
        if let adv = SibionicsProtocol.macBytes(candidateMacFromAdv) { return adv }
        return nil
    }

    private func beginAuthenticationOrChinesePoll() {
        guard let sensor = targetSensor, let p = activePeripheral, let wc = writeChar else { return }
        if sensor.variant.prefersChineseProtocol {
            connectionState = .streaming
            let req = SibionicsProtocol.buildChineseDataRequest(lastIndex: cursorIndex, macAddress: resolvedMacBytes(for: sensor))
            writePacket(req, to: p, char: wc, label: "CN_REQ(\(cursorIndex))")
            chinesePollTimer?.invalidate()
            chinesePollTimer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let s = self.targetSensor, let periph = self.activePeripheral, let w = self.writeChar else { return }
                    let pkt = SibionicsProtocol.buildChineseDataRequest(lastIndex: self.cursorIndex, macAddress: self.resolvedMacBytes(for: s))
                    self.writePacket(pkt, to: periph, char: w, label: "CN_POLL(\(self.cursorIndex))")
                }
            }
            return
        }

        guard !authAttemptedThisConnection else { return }
        authAttemptedThisConnection = true
        guard let sessionKey = SibionicsProtocol.deriveSessionKey(variant: sensor.variant) else {
            connectionState = .error("Ошибка ключа сессии")
            return
        }
        let mac = resolvedMacBytes(for: sensor)
        log("Authenticating \(sensor.variant.rawValue) with MAC=\(mac.map { SibionicsProtocol.toHex($0) } ?? "00:00:00:00:00:00 (fallback)")")
        connectionState = .authenticating
        let pkt = SibionicsProtocol.buildAuthPacket(macAddress: mac, sessionKey: sessionKey)
        writePacket(pkt, to: p, char: wc, label: "AUTH")
    }

    private func handleNotification(_ data: Data) {
        lastActivityDate = Date()
        holdBackgroundExecutionBurst()
        log("RX (\(data.count)B): \(SibionicsProtocol.toHex(data))")
        guard let sensor = targetSensor, let p = activePeripheral, let wc = writeChar else { return }

        if sensor.variant.prefersChineseProtocol {
            switch SibionicsProtocol.parseChinese(data) {
            case .chineseData(let entries):
                connectionState = .streaming
                if entries.contains(where: { $0.index >= cursorIndex }) {
                    lastDataSampleDate = Date()
                    watchdogPollAttemptedForStall = false
                }
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                let mapped = entries.map { e in
                    BlePacketSample(
                        index: e.index,
                        eventTimeMs: e.eventTimeMs(nowMs: nowMs),
                        rawMmol: e.rawMmol,
                        temperatureC: e.temperatureC,
                        impedance: Double(e.rawImpedance),
                        trend: .notDetermined,
                        isLive: e.isLive
                    )
                }
                if !mapped.isEmpty { onSamplesReceived?(mapped) }
            case .chineseEcho:
                log("CN echo received")
            case .v120AuthRequired:
                connectionState = .needsMacAddress
                log("Sensor requested auth (V120 marker)")
            case .checksumError:
                log("Checksum error on CN packet")
            default:
                break
            }
            return
        }

        switch SibionicsProtocol.parseV120(data) {
        case .handshake(let resp, let status, let errorCode):
            switch resp {
            case .authAccepted:
                log("Auth accepted -> sending activation")
                writePacket(SibionicsProtocol.buildActivationPacket(), to: p, char: wc, label: "ACTIVATE")
            case .timeSyncNeeded:
                log("Activation ACK -> sending time sync")
                writePacket(SibionicsProtocol.buildTimeSyncPacket(), to: p, char: wc, label: "TIME_SYNC")
            case .dataRequested:
                dataRequestFallbackAttempts = 0
                lastDataRequestIndexSent = cursorIndex
                log("Time sync ACK -> requesting data idx=\(cursorIndex)")
                writePacket(SibionicsProtocol.buildDataRequestPacket(lastIndex: cursorIndex), to: p, char: wc, label: "DATA_REQ(\(cursorIndex))")
            case .streamingReady:
                if status == 0x01 {
                    connectionState = .streaming
                    streamingEnteredDate = Date()
                    watchdogPollAttemptedForStall = false
                    log("V120 streaming ready (idx=\(lastDataRequestIndexSent))")
                } else {
                    log("V120 DATA_REQ(\(lastDataRequestIndexSent)) rejected (status=\(status) err=\(errorCode))")
                    if dataRequestFallbackAttempts == 0 && lastDataRequestIndexSent > 0 {
                        dataRequestFallbackAttempts = 1
                        let fallbackIdx = lastDataRequestIndexSent - 1
                        lastDataRequestIndexSent = fallbackIdx
                        writePacket(
                            SibionicsProtocol.buildDataRequestPacket(lastIndex: fallbackIdx),
                            to: p,
                            char: wc,
                            label: "DATA_REQ_FALLBACK(\(fallbackIdx))"
                        )
                    } else if dataRequestFallbackAttempts == 1 && lastDataRequestIndexSent > 0 {
                        dataRequestFallbackAttempts = 2
                        lastDataRequestIndexSent = 0
                        writePacket(
                            SibionicsProtocol.buildDataRequestPacket(lastIndex: 0),
                            to: p,
                            char: wc,
                            label: "DATA_REQ_ZERO(0)"
                        )
                    } else {
                        connectionState = .streaming
                        streamingEnteredDate = Date()
                        log("V120 waiting for next reading (err=\(errorCode))")
                    }
                }
            }
        case .v120Data(let entries):
            connectionState = .streaming
            if entries.contains(where: { $0.index >= cursorIndex }) {
                lastDataSampleDate = Date()
                watchdogPollAttemptedForStall = false
            }
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            let mapped = entries.map { e in
                BlePacketSample(
                    index: e.index,
                    eventTimeMs: e.eventTimeMs,
                    rawMmol: e.rawMmol,
                    temperatureC: e.temperatureC,
                    impedance: Double(e.rawImpedance),
                    trend: e.trend,
                    isLive: e.isLive(nowMs: nowMs)
                )
            }
            if !mapped.isEmpty { onSamplesReceived?(mapped) }
        case .v120AuthRequired:
            if SibionicsProtocol.macBytes(sensor.macAddress) == nil {
                log("V120 Auth rejected / required!")
                connectionState = .needsMacAddress
                targetSensor = nil
                central.cancelPeripheralConnection(p)
            } else if !authAttemptedThisConnection {
                log("V120 auth required on restored link -> re-authenticating")
                beginAuthenticationOrChinesePoll()
            } else {
                log("V120 Auth rejected / required!")
                connectionState = .error("Отклонена авторизация (проверьте MAC и выберите правильный тип датчика)")
            }
        case .checksumError(let plain):
            log("Checksum error on V120 packet: \(SibionicsProtocol.toHex(plain))")
        case .unknown(let plain):
            if plain.count >= 2 && plain[1] == 0x10 {
                log("Reset ACK received from sensor!")
                onResetConfirmedBySensor?()
            } else {
                log("Unknown packet: \(SibionicsProtocol.toHex(plain))")
            }
        case .chineseData, .chineseEcho:
            break
        }
    }

    private func handleBatteryValue(_ data: Data) {
        batteryReadAttempts += 1
        if let pct = SibionicsBattery.parsePercent(data) {
            batterySamples.append(pct)
            if batteryLevel != pct {
                log("Battery level sample #\(batteryReadAttempts): \(pct)%")
            }
            batteryLevel = pct
        }
        let decision = SibionicsBattery.stabilizationDecision(attemptCount: batteryReadAttempts, successfulSamples: batterySamples)
        if decision == .continueReading && connectionState == .streaming {
            DispatchQueue.main.asyncAfter(deadline: .now() + 60.0) { [weak self] in
                guard let self, let p = self.activePeripheral, let bc = self.batteryChar, p.state == .connected, self.connectionState == .streaming else { return }
                p.readValue(for: bc)
            }
        }
    }

    nonisolated private static func extractCandidateMac(fromManufacturerData mfg: Data?) -> String? {
        guard let mfg else { return nil }
        let bytes = Array(mfg)
        // Common BLE CGM advertising patterns: [2B companyId + 6B MAC] or [6B MAC]
        if bytes.count == 8 {
            return bytes[2..<8].map { String(format: "%02X", $0) }.joined(separator: ":")
        }
        if bytes.count == 6 {
            return bytes.map { String(format: "%02X", $0) }.joined(separator: ":")
        }
        return nil
    }
}

extension SibionicsBleManager: CBCentralManagerDelegate {
    nonisolated public func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        MainActor.assumeIsolated {
            let restoredList = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral]) ?? []
            self.holdBackgroundExecutionBurst()
            self.log("CoreBluetooth restored \(restoredList.count) peripheral(s) in background")
            if let first = restoredList.first {
                self.activePeripheral = first
                first.delegate = self
                self.lastActivityDate = Date()
                if central.state == .poweredOn {
                    self.resumeRestoredPeripheral(first)
                }
            }
        }
    }

    private func resumeRestoredPeripheral(_ peripheral: CBPeripheral) {
        if peripheral.state == .connected {
            if let services = peripheral.services,
               let ff30 = services.first(where: { $0.uuid == Self.uuidServiceFF30 }),
               let chars = ff30.characteristics {
                for ch in chars {
                    if ch.uuid == Self.uuidNotifyFF31 { self.notifyChar = ch }
                    else if ch.uuid == Self.uuidWriteFF32 { self.writeChar = ch }
                }
                if let n = self.notifyChar, n.isNotifying, let wc = self.writeChar {
                    self.connectionState = .streaming
                    self.streamingEnteredDate = Date()
                    self.watchdogPollAttemptedForStall = false
                    self.log("Resumed already-notifying FF31 peripheral in background")
                    if let s = self.targetSensor {
                        if s.variant.prefersChineseProtocol {
                            writePacket(
                                SibionicsProtocol.buildChineseDataRequest(lastIndex: cursorIndex, macAddress: resolvedMacBytes(for: s)),
                                to: peripheral,
                                char: wc,
                                label: "RESUME_CN(\(cursorIndex))"
                            )
                        } else {
                            dataRequestFallbackAttempts = 0
                            lastDataRequestIndexSent = cursorIndex
                            writePacket(
                                SibionicsProtocol.buildDataRequestPacket(lastIndex: cursorIndex),
                                to: peripheral,
                                char: wc,
                                label: "RESUME_REQ(\(cursorIndex))"
                            )
                        }
                    }
                    return
                }
            }
            self.connectionState = .connecting(self.targetSensor?.displayName ?? peripheral.name ?? "Sibionics")
            peripheral.discoverServices([
                Self.uuidServiceFF30,
                Self.uuidServiceBattery,
                Self.uuidServiceDeviceInfo
            ])
        } else if peripheral.state == .disconnected && self.targetSensor != nil {
            self.log("Reconnecting restored peripheral \(peripheral.identifier.uuidString)")
            self.connectionState = .connecting(self.targetSensor?.displayName ?? peripheral.name ?? "Sibionics")
            self.central.connect(peripheral, options: [
                CBConnectPeripheralOptionNotifyOnDisconnectionKey: true,
                CBConnectPeripheralOptionNotifyOnNotificationKey: true
            ])
        } else if peripheral.state == .connecting {
            self.connectionState = .connecting(self.targetSensor?.displayName ?? peripheral.name ?? "Sibionics")
        }
    }

    nonisolated public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            switch central.state {
            case .poweredOn:
                if let active = self.activePeripheral {
                    self.resumeRestoredPeripheral(active)
                } else if let s = self.targetSensor {
                    self.connect(to: s, cursorIndex: self.cursorIndex)
                }
            case .poweredOff:
                self.connectionState = .bluetoothOff("Включите Bluetooth на iPhone")
            case .unauthorized:
                self.connectionState = .bluetoothOff("Нет разрешения Bluetooth (см. Настройки iOS)")
            case .unsupported:
                self.connectionState = .bluetoothOff("Bluetooth LE не поддерживается")
            default:
                break
            }
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        MainActor.assumeIsolated {
            let advName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
            let serviceUUIDs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
            let hasFF30 = serviceUUIDs.contains(Self.uuidServiceFF30)
            let looksLikeSibionics = hasFF30 ||
                SibionicsSensitivity.isSibionics2TransmitterName(advName) ||
                advName.uppercased().contains("SIBIO") ||
                advName.uppercased().hasPrefix("LT")

            guard looksLikeSibionics else { return }

            let peripheralId = peripheral.identifier
            let rssiValue = RSSI.intValue
            let mfgData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
            let candMac = Self.extractCandidateMac(fromManufacturerData: mfgData)

            if let idx = self.discoveredDevices.firstIndex(where: { $0.id == peripheralId }) {
                self.discoveredDevices[idx] = DiscoveredBleDevice(id: peripheralId, name: advName.isEmpty ? "Sibionics" : advName, rssi: rssiValue, candidateMac: candMac)
            } else {
                self.discoveredDevices.append(DiscoveredBleDevice(id: peripheralId, name: advName.isEmpty ? "Sibionics" : advName, rssi: rssiValue, candidateMac: candMac))
            }

            if let target = self.targetSensor {
                let normAdv = SibionicsSensitivity.normalizeBleName(advName)
                let normTarget = SibionicsSensitivity.normalizeBleName(target.bleName)
                let matched = (!normTarget.isEmpty && (normAdv == normTarget || normAdv.hasSuffix(String(normTarget.suffix(6)))))
                    || peripheralId.uuidString == target.blePeripheralUUID
                    || (target.bleName.isEmpty && SibionicsSensitivity.isSibionics2TransmitterName(advName))
                if matched {
                    self.candidateMacFromAdv = candMac
                    self.onPeripheralBound?(peripheralId, advName, candMac)
                    self.attachAndConnect(peripheral)
                }
            }
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            guard self.activePeripheral?.identifier == peripheral.identifier else { return }
            self.lastActivityDate = Date()
            self.holdBackgroundExecutionBurst()
            self.log("Connected to \(peripheral.name ?? peripheral.identifier.uuidString)")
            peripheral.discoverServices([
                Self.uuidServiceFF30,
                Self.uuidServiceBattery,
                Self.uuidServiceDeviceInfo
            ])
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            guard self.activePeripheral?.identifier == peripheral.identifier else { return }
            self.lastActivityDate = Date()
            self.log("Failed to connect: \(error?.localizedDescription ?? "unknown")")
            if self.targetSensor != nil {
                self.central.connect(peripheral, options: [
                    CBConnectPeripheralOptionNotifyOnDisconnectionKey: true,
                    CBConnectPeripheralOptionNotifyOnNotificationKey: true
                ])
            } else {
                self.activePeripheral = nil
            }
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            guard self.activePeripheral?.identifier == peripheral.identifier else { return }
            self.lastActivityDate = Date()
            self.holdBackgroundExecutionBurst()
            self.log("Disconnected: \(error?.localizedDescription ?? "clean")")
            self.notifyChar = nil
            self.writeChar = nil
            self.batteryChar = nil
            self.systemIdChar = nil
            self.authAttemptedThisConnection = false
            self.batteryReadAttempts = 0
            self.batterySamples.removeAll()
            self.streamingEnteredDate = nil
            self.dataRequestFallbackAttempts = 0
            self.watchdogPollAttemptedForStall = false
            self.chinesePollTimer?.invalidate()
            if let s = self.targetSensor {
                self.connectionState = .connecting(s.displayName)
                self.central.connect(peripheral, options: [
                    CBConnectPeripheralOptionNotifyOnDisconnectionKey: true,
                    CBConnectPeripheralOptionNotifyOnNotificationKey: true
                ])
            } else {
                self.activePeripheral = nil
                self.connectionState = .idle
            }
        }
    }
}

extension SibionicsBleManager: CBPeripheralDelegate {
    nonisolated public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard self.activePeripheral?.identifier == peripheral.identifier,
                  let services = peripheral.services else { return }
            for svc in services {
                if svc.uuid == Self.uuidServiceFF30 {
                    peripheral.discoverCharacteristics([
                        Self.uuidNotifyFF31,
                        Self.uuidWriteFF32
                    ], for: svc)
                } else if svc.uuid == Self.uuidServiceBattery {
                    peripheral.discoverCharacteristics([Self.uuidBatteryLevel], for: svc)
                } else if svc.uuid == Self.uuidServiceDeviceInfo {
                    peripheral.discoverCharacteristics([Self.uuidSystemId], for: svc)
                }
            }
        }
    }

    nonisolated public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            guard self.activePeripheral?.identifier == peripheral.identifier,
                  let chars = service.characteristics else { return }
            for ch in chars {
                if ch.uuid == Self.uuidNotifyFF31 {
                    self.notifyChar = ch
                    peripheral.setNotifyValue(true, for: ch)
                } else if ch.uuid == Self.uuidWriteFF32 {
                    self.writeChar = ch
                } else if ch.uuid == Self.uuidBatteryLevel {
                    self.batteryChar = ch
                    peripheral.readValue(for: ch)
                } else if ch.uuid == Self.uuidSystemId {
                    self.systemIdChar = ch
                    peripheral.readValue(for: ch)
                }
            }
            if let n = self.notifyChar, n.isNotifying, self.writeChar != nil {
                self.beginAuthenticationOrChinesePoll()
            }
        }
    }

    nonisolated public func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard self.activePeripheral?.identifier == peripheral.identifier else { return }
            if let error {
                self.log("Notification state error (\(characteristic.uuid.uuidString)): \(error.localizedDescription)")
            }
            if characteristic.uuid == Self.uuidNotifyFF31 && characteristic.isNotifying {
                self.log("FF31 notify enabled")
                if self.writeChar != nil {
                    self.beginAuthenticationOrChinesePoll()
                }
            }
        }
    }

    nonisolated public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard self.activePeripheral?.identifier == peripheral.identifier,
                  let value = characteristic.value else { return }
            if characteristic.uuid == Self.uuidNotifyFF31 {
                self.handleNotification(value)
            } else if characteristic.uuid == Self.uuidBatteryLevel {
                self.handleBatteryValue(value)
            } else if characteristic.uuid == Self.uuidSystemId, value.count >= 6 {
                let b = Array(value)
                let macStr: String
                if b.count == 8 && b[3] == 0xFF && b[4] == 0xFE {
                    macStr = [b[7], b[6], b[5], b[2], b[1], b[0]].map { String(format: "%02X", $0) }.joined(separator: ":")
                } else {
                    macStr = b.prefix(6).map { String(format: "%02X", $0) }.joined(separator: ":")
                }
                self.candidateMacFromSystemId = macStr
                self.log("GATT System ID candidate MAC: \(macStr)")
            }
        }
    }
}
