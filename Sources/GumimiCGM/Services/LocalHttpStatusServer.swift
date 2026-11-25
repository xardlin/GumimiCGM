import Foundation
import Combine
import Network
import SibionicsKit

/// Loopback-only (`127.0.0.1:17580`) HTTP server providing zero-entitlement endpoints
/// for Apple Shortcuts / Siri (`GET /spoken.txt`) and xDrip-compatible clients (`GET /sgv.json`, `GET /pebble`).
@MainActor
public final class LocalHttpStatusServer: ObservableObject {
    public static let defaultPort: UInt16 = 17580

    public struct Snapshot: Sendable {
        public let mgdl: Int
        public let mmol: Double
        public let trendSymbol: String
        public let direction: String
        public let deltaMgdl5m: Double
        public let timestampMs: Int64
        public let iobUnits: Double
        public let cobGrams: Double
        public let forecast30Mmol: Double?
        public let hintRu: String?
        public let spokenRu: String
        public let unitRaw: String
        public let lowMgdl: Double
        public let highMgdl: Double
        public let sensorName: String
        public let historyMgdl: [Int]
    }

    private final class PayloadStore: @unchecked Sendable {
        private let lock = NSLock()
        private var current: Snapshot?

        func update(_ snap: Snapshot) {
            lock.lock()
            current = snap
            lock.unlock()
        }

        func read() -> Snapshot? {
            lock.lock()
            let s = current
            lock.unlock()
            return s
        }
    }

    @Published public private(set) var isListening = false
    private var shouldBeRunning = false
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.gumimi.cgm.loopback_http", qos: .utility)
    private let store = PayloadStore()

    public init() {}

    public func updatePayload(
        reading: GlucoseReading?,
        forecast30: GlucoseForecastPoint?,
        treatment: ActiveTreatmentSummary,
        hint: StateDoseHint?,
        unit: GlucoseUnit,
        lowMgdl: Double = 70.0,
        highMgdl: Double = 180.0,
        sensorName: String = "Sibionics",
        recentReadings: [GlucoseReading] = []
    ) {
        guard let r = reading else { return }
        let spoken = VoiceReadingsService.formatSpeechTextRu(reading: r, forecast30: forecast30, unit: unit)
        let dir: String
        switch r.trend {
        case .risingRapidly: dir = "DoubleUp"
        case .rising: dir = "SingleUp"
        case .risingSlowly: dir = "FortyFiveUp"
        case .stable: dir = "Flat"
        case .fallingSlowly: dir = "FortyFiveDown"
        case .falling: dir = "SingleDown"
        case .fallingRapidly: dir = "DoubleDown"
        case .notDetermined: dir = "NONE"
        }
        let history = Array(recentReadings.suffix(24)).map { Int($0.glucoseMgdl.rounded()) }
        store.update(
            Snapshot(
                mgdl: Int(r.glucoseMgdl.rounded()),
                mmol: (r.mmolL * 10.0).rounded() / 10.0,
                trendSymbol: r.trend.symbol,
                direction: dir,
                deltaMgdl5m: r.rateMgdlPerMin * 5.0,
                timestampMs: r.timestampMs,
                iobUnits: treatment.iobUnits,
                cobGrams: treatment.cobGrams,
                forecast30Mmol: forecast30.map { (($0.valueMgdl / GlucoseUnit.mgdlPerMmol) * 10.0).rounded() / 10.0 },
                hintRu: hint?.formattedRu(unit: unit),
                spokenRu: spoken,
                unitRaw: unit.rawValue,
                lowMgdl: lowMgdl,
                highMgdl: highMgdl,
                sensorName: sensorName,
                historyMgdl: history
            )
        )
    }

    public func start() {
        shouldBeRunning = true
        guard listener == nil else { return }
        guard let port = NWEndpoint.Port(rawValue: Self.defaultPort) else { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: port)
        guard let newListener = try? NWListener(using: params) else { return }

        newListener.stateUpdateHandler = { [weak self] state in
            let running: Bool
            let terminal: Bool
            switch state {
            case .ready:
                running = true
                terminal = false
            case .failed, .cancelled:
                running = false
                terminal = true
            default:
                running = false
                terminal = false
            }
            Task { @MainActor in
                guard let self else { return }
                self.isListening = running
                if terminal {
                    self.listener = nil
                }
            }
        }
        let payloadStore = self.store
        let workQueue = self.queue
        newListener.newConnectionHandler = { conn in
            Self.handleConnection(conn, store: payloadStore, queue: workQueue)
        }
        listener = newListener
        newListener.start(queue: queue)
    }

    public func ensureListening() {
        guard shouldBeRunning else { return }
        if listener == nil {
            start()
        }
    }

    public func pauseForSuspension() {
        listener?.cancel()
        listener = nil
        isListening = false
    }

    public func stop() {
        shouldBeRunning = false
        listener?.cancel()
        listener = nil
        isListening = false
    }

    nonisolated private static func handleConnection(_ conn: NWConnection, store: PayloadStore, queue: DispatchQueue) {
        conn.start(queue: queue)
        let timeoutWork = DispatchWorkItem { [weak conn] in
            conn?.cancel()
        }
        queue.asyncAfter(deadline: .now() + 5.0, execute: timeoutWork)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, isComplete, error in
            if error != nil {
                timeoutWork.cancel()
                conn.cancel()
                return
            }
            guard let data, !data.isEmpty || !isComplete else {
                timeoutWork.cancel()
                conn.cancel()
                return
            }
            let reqStr = String(data: data, encoding: .utf8) ?? ""
            let reqLines = reqStr.split(whereSeparator: \.isNewline).map(String.init)
            let firstLine = reqLines.first ?? reqStr
            let parts = firstLine.split(separator: " ")
            let method = parts.first.map { String($0).uppercased() } ?? "GET"
            let rawPath = parts.dropFirst().first.map(String.init) ?? "/sgv.json"
            let cleanPath = rawPath.split(separator: "?").first.map(String.init) ?? rawPath

            // Protect against Safari DNS rebinding: if Host header is present, require loopback
            if let hostLine = reqLines.first(where: { $0.lowercased().hasPrefix("host:") }) {
                let hostVal = hostLine.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let isLoopback = hostVal.hasPrefix("127.0.0.1") || hostVal.hasPrefix("localhost") || hostVal.hasPrefix("[::1]")
                if !hostVal.isEmpty && !isLoopback {
                    timeoutWork.cancel()
                    let forbidden = "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    conn.send(content: Data(forbidden.utf8), completion: .contentProcessed { _ in conn.cancel() })
                    return
                }
            }

            guard method == "GET" else {
                timeoutWork.cancel()
                let notAllowed = "HTTP/1.1 405 Method Not Allowed\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                conn.send(content: Data(notAllowed.utf8), completion: .contentProcessed { _ in conn.cancel() })
                return
            }

            let supported = cleanPath == "/" || cleanPath == "/sgv.json" || cleanPath == "/pebble" || cleanPath == "/spoken.txt"
            guard supported else {
                timeoutWork.cancel()
                let notFound = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                conn.send(content: Data(notFound.utf8), completion: .contentProcessed { _ in conn.cancel() })
                return
            }

            let (contentType, bodyData) = buildResponse(forPath: cleanPath, snap: store.read())
            let header = "HTTP/1.1 200 OK\r\nContent-Type: \(contentType)\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
            var full = Data(header.utf8)
            full.append(bodyData)
            conn.send(content: full, completion: .contentProcessed { _ in
                timeoutWork.cancel()
                conn.cancel()
            })
        }
    }

    nonisolated private static func buildResponse(forPath path: String, snap: Snapshot?) -> (String, Data) {
        if path == "/spoken.txt" {
            let text = snap?.spokenRu ?? "Данных о сахаре пока нет."
            return ("text/plain; charset=utf-8", Data(text.utf8))
        }

        if path == "/pebble" {
            let bgs: [[String: Any]]
            if let s = snap {
                bgs = [[
                    "sgv": "\(s.mgdl)",
                    "bgdelta": String(format: "%.1f", s.deltaMgdl5m),
                    "direction": s.direction,
                    "datetime": s.timestampMs,
                    "iob": String(format: "%.2f", s.iobUnits),
                    "cob": Int(s.cobGrams.rounded()),
                ]]
            } else {
                bgs = []
            }
            let obj: [String: Any] = ["status": [["now": Int64(Date().timeIntervalSince1970 * 1000)]], "bgs": bgs]
            let data = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
            return ("application/json; charset=utf-8", data)
        }

        // Default /sgv.json
        if let s = snap {
            var entry: [String: Any] = [
                "sgv": s.mgdl,
                "mmol": s.mmol,
                "direction": s.direction,
                "trendSymbol": s.trendSymbol,
                "deltaMgdl5m": s.deltaMgdl5m,
                "date": s.timestampMs,
                "iob": s.iobUnits,
                "cob": s.cobGrams,
                "unit": s.unitRaw,
                "lowMgdl": s.lowMgdl,
                "highMgdl": s.highMgdl,
                "sensorName": s.sensorName,
                "historyMgdl": s.historyMgdl,
            ]
            if let f30 = s.forecast30Mmol { entry["forecast30Mmol"] = f30 }
            if let h = s.hintRu { entry["hintRu"] = h }
            let data = (try? JSONSerialization.data(withJSONObject: [entry])) ?? Data("[]".utf8)
            return ("application/json; charset=utf-8", data)
        }
        return ("application/json; charset=utf-8", Data("[]".utf8))
    }
}
