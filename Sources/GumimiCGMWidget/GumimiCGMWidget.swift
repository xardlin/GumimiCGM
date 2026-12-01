import WidgetKit
import SwiftUI
#if canImport(ActivityKit)
import ActivityKit
import SibionicsKit
#endif

struct WidgetGlucosePayload: Codable, Equatable {
    let sgv: Int
    let mmol: Double
    let trendSymbol: String?
    let direction: String?
    let deltaMgdl5m: Double?
    let date: Int64
    let iob: Double?
    let cob: Double?
    let forecast30Mmol: Double?
    let unit: String?
    let lowMgdl: Double?
    let highMgdl: Double?
    let sensorName: String?
    let historyMgdl: [Int]?

    var isMmol: Bool { (unit ?? "mmol") != "mgdl" }

    var resolvedTrendSymbol: String {
        if let s = trendSymbol, !s.isEmpty { return s }
        switch direction {
        case "DoubleUp": return "↑↑"
        case "SingleUp": return "↑"
        case "FortyFiveUp": return "↗"
        case "Flat": return "→"
        case "FortyFiveDown": return "↘"
        case "SingleDown": return "↓"
        case "DoubleDown": return "↓↓"
        default: return "•"
        }
    }

    func formattedValue(mgdl: Double) -> String {
        if isMmol {
            return String(format: "%.1f", mgdl / 18.0)
        } else {
            return String(format: "%.0f", mgdl.rounded())
        }
    }

    var displayValue: String {
        isMmol ? String(format: "%.1f", mmol) : "\(sgv)"
    }

    var displayDelta: String {
        let deltaMgdl = deltaMgdl5m ?? 0
        let val = isMmol ? (deltaMgdl / 18.0) : deltaMgdl
        let sign = val >= 0 ? "+" : ""
        return isMmol ? String(format: "%@%.1f", sign, val) : String(format: "%@%.0f", sign, val.rounded())
    }

    var displayForecast30: String? {
        guard let f30 = forecast30Mmol else { return nil }
        return isMmol ? String(format: "%.1f", f30) : String(format: "%.0f", (f30 * 18.0).rounded())
    }

    var readingDate: Date {
        Date(timeIntervalSince1970: Double(date) / 1000.0)
    }

    var statusColor: Color {
        let lo = lowMgdl ?? 70.0
        let hi = highMgdl ?? 180.0
        let val = Double(sgv)
        if val < lo { return Color(red: 1.0, green: 0.29, blue: 0.34) }
        if val > hi { return Color(red: 1.0, green: 0.67, blue: 0.22) }
        return Color(red: 0.22, green: 0.87, blue: 0.56)
    }

    static let placeholder = WidgetGlucosePayload(
        sgv: 104,
        mmol: 5.8,
        trendSymbol: "→",
        direction: "Flat",
        deltaMgdl5m: 1.8,
        date: Int64(Date().timeIntervalSince1970 * 1000),
        iob: 0.5,
        cob: 12,
        forecast30Mmol: 6.0,
        unit: "mmol",
        lowMgdl: 70,
        highMgdl: 180,
        sensorName: "Sibionics 2",
        historyMgdl: [96, 98, 100, 102, 103, 104, 105, 104]
    )
}

struct GlucoseWidgetEntry: TimelineEntry {
    let date: Date
    let payload: WidgetGlucosePayload?
    let isPlaceholder: Bool
}

struct GlucoseTimelineProvider: TimelineProvider {
    private static let cacheKey = "gumimi.widget.cachedSgvJson"
    private static let endpointURL = URL(string: "http://127.0.0.1:17580/sgv.json")!

    func placeholder(in context: Context) -> GlucoseWidgetEntry {
        GlucoseWidgetEntry(date: Date(), payload: .placeholder, isPlaceholder: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (GlucoseWidgetEntry) -> Void) {
        if context.isPreview {
            completion(GlucoseWidgetEntry(date: Date(), payload: .placeholder, isPlaceholder: true))
            return
        }
        fetchPayload { payload in
            completion(GlucoseWidgetEntry(date: Date(), payload: payload ?? loadCachedPayload(), isPlaceholder: false))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<GlucoseWidgetEntry>) -> Void) {
        fetchPayload { fresh in
            let resolved = fresh ?? loadCachedPayload()
            let now = Date()
            let entry = GlucoseWidgetEntry(date: now, payload: resolved, isPlaceholder: false)
            let nextUpdate = Calendar.current.date(byAdding: .minute, value: 15, to: now) ?? now.addingTimeInterval(900)
            completion(Timeline(entries: [entry], policy: .after(nextUpdate)))
        }
    }

    private func fetchPayload(completion: @escaping (WidgetGlucosePayload?) -> Void) {
        var req = URLRequest(url: Self.endpointURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2.0)
        req.httpMethod = "GET"
        URLSession.shared.dataTask(with: req) { data, _, _ in
            if let data,
               let items = try? JSONDecoder().decode([WidgetGlucosePayload].self, from: data),
               let first = items.first {
                UserDefaults.standard.set(data, forKey: Self.cacheKey)
                completion(first)
            } else {
                completion(nil)
            }
        }.resume()
    }

    private func loadCachedPayload() -> WidgetGlucosePayload? {
        guard let data = UserDefaults.standard.data(forKey: Self.cacheKey),
              let items = try? JSONDecoder().decode([WidgetGlucosePayload].self, from: data) else {
            return nil
        }
        return items.first
    }
}

struct GumimiWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: GlucoseWidgetEntry

    private var widgetBg: Color {
        Color(red: 0.06, green: 0.08, blue: 0.12)
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    var body: some View {
        switch family {
        case .systemMedium:
            mediumView.widgetBackground(widgetBg)
        case .accessoryCircular:
            circularLockView.widgetBackground(.clear)
        case .accessoryRectangular:
            rectangularLockView.widgetBackground(.clear)
        case .accessoryInline:
            inlineLockView.widgetBackground(.clear)
        default:
            smallView.widgetBackground(widgetBg)
        }
    }

    private func ageMinutes(for payload: WidgetGlucosePayload) -> Int {
        max(0, Int(entry.date.timeIntervalSince(payload.readingDate) / 60.0))
    }

    @ViewBuilder
    private var smallView: some View {
        if let p = entry.payload {
            let age = ageMinutes(for: p)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(age > 10 ? Color.gray : p.statusColor)
                        .frame(width: 7, height: 7)
                    Text(p.sensorName ?? "GumimiCGM")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.white.opacity(0.75))
                        .lineLimit(1)
                    Spacer()
                    Text(Self.timeFormatter.string(from: p.readingDate))
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(age > 10 ? .orange : .white.opacity(0.6))
                }

                Spacer(minLength: 2)

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(p.displayValue)
                        .font(.system(size: 40, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(age > 15 ? .gray : p.statusColor)
                        .minimumScaleFactor(0.65)
                        .lineLimit(1)
                    Text(p.resolvedTrendSymbol)
                        .font(.system(size: 24, weight: .bold))
                        .foregroundColor(age > 15 ? .gray : p.statusColor)
                }

                Text(p.isMmol ? "ммоль/л • Δ \(p.displayDelta)" : "мг/дл • Δ \(p.displayDelta)")
                    .font(.caption2.monospacedDigit())
                    .foregroundColor(.white.opacity(0.75))
                    .lineLimit(1)

                Spacer(minLength: 2)

                HStack {
                    if let f30 = p.displayForecast30 {
                        Text("30м: \(f30)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundColor(Color(red: 0.36, green: 0.72, blue: 1.0))
                    }
                    Spacer()
                    Text(age == 0 ? "сейчас" : "\(age)м наз.")
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(age > 10 ? .orange : .white.opacity(0.55))
                }
            }
            .padding(2)
        } else {
            emptyWidgetView
        }
    }

    @ViewBuilder
    private var mediumView: some View {
        if let p = entry.payload {
            let age = ageMinutes(for: p)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(age > 10 ? Color.gray : p.statusColor)
                            .frame(width: 7, height: 7)
                        Text(p.sensorName ?? "GumimiCGM")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.white.opacity(0.75))
                            .lineLimit(1)
                    }

                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(p.displayValue)
                            .font(.system(size: 42, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(age > 15 ? .gray : p.statusColor)
                            .minimumScaleFactor(0.65)
                            .lineLimit(1)
                        Text(p.resolvedTrendSymbol)
                            .font(.system(size: 24, weight: .bold))
                            .foregroundColor(age > 15 ? .gray : p.statusColor)
                    }

                    Text("Δ \(p.displayDelta) • \(Self.timeFormatter.string(from: p.readingDate))")
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(.white.opacity(0.75))

                    if let f30 = p.displayForecast30 {
                        Text("Прогноз 30м: \(f30)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundColor(Color(red: 0.36, green: 0.72, blue: 1.0))
                    }

                    Text(String(format: "IOB %.1f • COB %.0fг", p.iob ?? 0, p.cob ?? 0))
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(.white.opacity(0.55))
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                WidgetSparklineView(
                    valuesMgdl: (p.historyMgdl ?? []).isEmpty ? [p.sgv] : (p.historyMgdl ?? [p.sgv]),
                    lowMgdl: p.lowMgdl ?? 70,
                    highMgdl: p.highMgdl ?? 180,
                    accentColor: age > 15 ? .gray : p.statusColor
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(2)
        } else {
            emptyWidgetView
        }
    }

    @ViewBuilder
    private var circularLockView: some View {
        if let p = entry.payload {
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Text(p.displayValue)
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .minimumScaleFactor(0.7)
                    Text(p.resolvedTrendSymbol)
                        .font(.system(size: 11, weight: .semibold))
                }
            }
        } else {
            ZStack {
                AccessoryWidgetBackground()
                Text("--")
                    .font(.headline)
            }
        }
    }

    @ViewBuilder
    private var rectangularLockView: some View {
        if let p = entry.payload {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(p.displayValue)
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text(p.resolvedTrendSymbol)
                        .font(.headline)
                    Text(p.displayDelta)
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(.secondary)
                }
                if let f30 = p.displayForecast30 {
                    Text("30м: \(f30) • \(Self.timeFormatter.string(from: p.readingDate))")
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(.secondary)
                } else {
                    Text("Замер: \(Self.timeFormatter.string(from: p.readingDate))")
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text("GumimiCGM: нет данных")
                .font(.caption)
        }
    }

    @ViewBuilder
    private var inlineLockView: some View {
        if let p = entry.payload {
            if let f30 = p.displayForecast30 {
                Text("\(p.displayValue) \(p.resolvedTrendSymbol) • 30м \(f30)")
            } else {
                Text("\(p.displayValue) \(p.resolvedTrendSymbol) (\(p.displayDelta))")
            }
        } else {
            Text("GumimiCGM: --")
        }
    }

    private var emptyWidgetView: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("GumimiCGM")
                .font(.caption.bold())
                .foregroundColor(.white.opacity(0.7))
            Spacer()
            Text("--")
                .font(.system(size: 36, weight: .bold, design: .rounded))
                .foregroundColor(.gray)
            Text("Откройте приложение для синхронизации")
                .font(.caption2)
                .foregroundColor(.white.opacity(0.55))
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct WidgetSparklineView: View {
    let valuesMgdl: [Int]
    let lowMgdl: Double
    let highMgdl: Double
    let accentColor: Color

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let minVal = min(Double(valuesMgdl.min() ?? 70), lowMgdl, 60.0)
            let maxVal = max(Double(valuesMgdl.max() ?? 180), highMgdl, 200.0)
            let span = max(maxVal - minVal, 20.0)

            let yFor: (Double) -> CGFloat = { mgdl in
                let norm = (mgdl - minVal) / span
                return h - CGFloat(norm) * (h - 12) - 6
            }

            ZStack {
                let yHigh = yFor(highMgdl)
                let yLow = yFor(lowMgdl)
                Rectangle()
                    .fill(Color(red: 0.22, green: 0.87, blue: 0.56).opacity(0.14))
                    .frame(height: max(1, yLow - yHigh))
                    .position(x: w / 2, y: (yHigh + yLow) / 2)

                if valuesMgdl.count >= 2 {
                    Path { path in
                        for (idx, v) in valuesMgdl.enumerated() {
                            let x = w * CGFloat(idx) / CGFloat(max(valuesMgdl.count - 1, 1))
                            let y = yFor(Double(v))
                            if idx == 0 {
                                path.move(to: CGPoint(x: x, y: y))
                            } else {
                                path.addLine(to: CGPoint(x: x, y: y))
                            }
                        }
                    }
                    .stroke(accentColor, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                }

                if let last = valuesMgdl.last {
                    Circle()
                        .fill(accentColor)
                        .frame(width: 6, height: 6)
                        .position(x: w - 3, y: yFor(Double(last)))
                }
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.05)))
        }
    }
}

private extension View {
    @ViewBuilder
    func widgetBackground(_ color: Color) -> some View {
        if #available(iOS 17.0, *) {
            containerBackground(color, for: .widget)
        } else {
            background(color)
        }
    }
}

struct GumimiCGMWidget: Widget {
    let kind: String = "GumimiCGMWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: GlucoseTimelineProvider()) { entry in
            GumimiWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Сахар GumimiCGM")
        .description("Показывает текущий уровень глюкозы, стрелку тренда, дельту и прогноз.")
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline
        ])
    }
}

#if canImport(ActivityKit) && os(iOS)
@available(iOS 16.1, *)
private extension GumimiLiveActivityAttributes.ContentState {
    var statusColor: Color {
        let val = Double(sgv)
        if val < lowMgdl { return Color(red: 1.0, green: 0.29, blue: 0.34) }
        if val > highMgdl { return Color(red: 1.0, green: 0.67, blue: 0.22) }
        return Color(red: 0.22, green: 0.87, blue: 0.56)
    }
}

@available(iOS 16.1, *)
struct GumimiGlucoseLiveActivity: Widget {
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static func isStale(_ context: ActivityViewContext<GumimiLiveActivityAttributes>) -> Bool {
        if #available(iOS 16.2, *) {
            return context.isStale
        }
        return false
    }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: GumimiLiveActivityAttributes.self) { context in
            let state = context.state
            let isStale = Self.isStale(context)
            let color = isStale ? Color.gray : state.statusColor
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(color)
                            .frame(width: 7, height: 7)
                        Text(context.attributes.sensorName)
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.white.opacity(0.75))
                            .lineLimit(1)
                        Spacer()
                        Text(Self.timeFormatter.string(from: state.readingDate))
                            .font(.caption2.monospacedDigit())
                            .foregroundColor(isStale ? .orange : .white.opacity(0.65))
                    }

                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(state.displayValue)
                            .font(.system(size: 36, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(color)
                        Text(state.trendSymbol)
                            .font(.system(size: 22, weight: .bold))
                            .foregroundColor(color)
                        Text("Δ \(state.displayDelta)")
                            .font(.caption.monospacedDigit().weight(.medium))
                            .foregroundColor(.white.opacity(0.8))
                    }

                    HStack(spacing: 8) {
                        if let f30 = state.displayForecast30 {
                            Text("30м: \(f30)")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundColor(Color(red: 0.36, green: 0.72, blue: 1.0))
                        }
                        if state.iobUnits > 0.05 || state.cobGrams > 0.5 {
                            Text(String(format: "IOB %.1f • COB %.0fг", state.iobUnits, state.cobGrams))
                                .font(.caption2.monospacedDigit())
                                .foregroundColor(.white.opacity(0.6))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                WidgetSparklineView(
                    valuesMgdl: state.historyMgdl.isEmpty ? [state.sgv] : state.historyMgdl,
                    lowMgdl: state.lowMgdl,
                    highMgdl: state.highMgdl,
                    accentColor: color
                )
                .frame(width: 112, height: 64)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .activityBackgroundTint(Color(red: 0.06, green: 0.08, blue: 0.12))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            let color = state.statusColor
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(state.displayValue)
                            .font(.system(size: 30, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(color)
                        Text(state.trendSymbol)
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(color)
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("Δ \(state.displayDelta) • \(Self.timeFormatter.string(from: state.readingDate))")
                            .font(.caption2.monospacedDigit().weight(.medium))
                            .foregroundColor(.white.opacity(0.85))
                        if let f30 = state.displayForecast30 {
                            Text("30м: \(f30)")
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .foregroundColor(Color(red: 0.36, green: 0.72, blue: 1.0))
                        }
                    }
                    .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        WidgetSparklineView(
                            valuesMgdl: state.historyMgdl.isEmpty ? [state.sgv] : state.historyMgdl,
                            lowMgdl: state.lowMgdl,
                            highMgdl: state.highMgdl,
                            accentColor: color
                        )
                        .frame(height: 44)
                        HStack {
                            Text(context.attributes.sensorName)
                                .font(.caption2)
                                .foregroundColor(.white.opacity(0.65))
                            Spacer()
                            Text(String(format: "IOB %.1f Ед • COB %.0f г", state.iobUnits, state.cobGrams))
                                .font(.caption2.monospacedDigit())
                                .foregroundColor(.white.opacity(0.65))
                        }
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                Text(state.displayValue)
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(color)
            } compactTrailing: {
                Text("\(state.trendSymbol)\(state.displayDelta)")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(color)
            } minimal: {
                Text(state.displayValue)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(color)
            }
            .keylineTint(color)
        }
    }
}
#endif

@main
struct GumimiCGMWidgetBundle: WidgetBundle {
    var body: some Widget {
        GumimiCGMWidget()
        #if canImport(ActivityKit) && os(iOS)
        if #available(iOS 16.1, *) {
            GumimiGlucoseLiveActivity()
        }
        #endif
    }
}
