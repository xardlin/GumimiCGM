import SwiftUI
import SibionicsKit

struct GlucoseCanvasChartView: View {
    private static let shortTimeFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f
    }()
    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "dd.MM"; return f
    }()
    private static let fullDateTimeFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "dd.MM HH:mm"; return f
    }()

    let readings: [GlucoseReading]
    let forecast: [GlucoseForecastPoint]
    let personalMlForecast: [GlucoseForecastPoint]
    let journal: [JournalEntry]
    let unit: GlucoseUnit
    let windowHours: Double
    let panOffsetHours: Double
    let lowThresholdMgdl: Double
    let highThresholdMgdl: Double

    @State private var scrubbedReading: GlucoseReading?
    @State private var scrubClearWork: DispatchWorkItem?
    @State private var showTreatmentTrack = true
    @GestureState private var pinchScale: CGFloat = 1.0

    var onZoomHoursChanged: ((Double) -> Void)?
    var onPanByHours: ((Double) -> Void)?
    var onResetPan: (() -> Void)?

    private var timeBounds: (startMs: Int64, endMs: Int64) {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let baseRight = max(nowMs, max(readings.last?.timestampMs ?? 0, max(forecast.last?.timestampMs ?? 0, personalMlForecast.last?.timestampMs ?? 0)))
        let rightEdge = baseRight + Int64(panOffsetHours * 3_600_000)
        let spanMs = Int64(max(1.0, windowHours / Double(pinchScale)) * 3_600_000)
        return (rightEdge - spanMs, rightEdge)
    }

    private var yBoundsMgdl: (minV: Double, maxV: Double) {
        let vals = readings.map(\.glucoseMgdl)
            + readings.compactMap(\.upperUncertaintyMgdl)
            + readings.compactMap(\.lowerUncertaintyMgdl)
            + (panOffsetHours >= -0.2 ? forecast.map(\.upperMgdl) + forecast.map(\.lowerMgdl) + personalMlForecast.map(\.valueMgdl) : [])
        let maxData = vals.max() ?? 180.0
        let minData = vals.min() ?? 60.0
        let top = max(234.0, min(540.0, ceil((maxData + 25.0) / 18.0) * 18.0))
        let bottom = max(27.0, min(54.0, floor((minData - 15.0) / 18.0) * 18.0))
        return (bottom, top)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    onPanByHours?(-max(0.5, windowHours * 0.5))
                } label: {
                    Image(systemName: "chevron.left.circle.fill")
                        .font(.subheadline)
                        .foregroundColor(GumimiTheme.textSecondary)
                }

                if panOffsetHours < -0.05 {
                    Button {
                        onPanByHours?(max(0.5, windowHours * 0.5))
                    } label: {
                        Image(systemName: "chevron.right.circle.fill")
                            .font(.subheadline)
                            .foregroundColor(GumimiTheme.textSecondary)
                    }

                    Button {
                        onResetPan?()
                    } label: {
                        Text("К текущему •")
                            .font(.caption2.bold())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(GumimiTheme.forecast.opacity(0.2)))
                            .foregroundColor(GumimiTheme.forecast)
                    }
                }

                Spacer()

                Toggle(isOn: $showTreatmentTrack) {
                    Text("IOB/COB")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(GumimiTheme.textSecondary)
                }
                .toggleStyle(.button)
                .tint(showTreatmentTrack ? GumimiTheme.insulinBlue : .gray)
                .controlSize(.mini)
            }

            if let s = scrubbedReading {
                HStack {
                    Text(formatTime(s.timestampMs))
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.white)
                    Spacer()
                    Text("\(unit.format(mgdl: s.glucoseMgdl)) \(unit.labelRu) \(s.trend.symbol)")
                        .font(.caption.bold().monospacedDigit())
                        .foregroundColor(GumimiTheme.glucoseColor(mgdl: s.glucoseMgdl, lowMgdl: lowThresholdMgdl, highMgdl: highThresholdMgdl))
                    Text("• \(String(format: "%.1f°C", s.temperatureC)) • Цикл #\(s.sessionEpoch + 1)")
                        .font(.caption2)
                        .foregroundColor(GumimiTheme.textSecondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8).fill(GumimiTheme.cardElevated))
            }

            GeometryReader { geo in
                let bounds = timeBounds
                let yb = yBoundsMgdl
                Canvas { ctx, size in
                    let leftPad: CGFloat = 4
                    let rightPad: CGFloat = 40
                    let topPad: CGFloat = 10
                    let bottomPad: CGFloat = 22
                    let plotW = max(10, size.width - leftPad - rightPad)
                    let plotH = max(10, size.height - topPad - bottomPad)

                    func xFor(_ ms: Int64) -> CGFloat {
                        let span = max(1.0, Double(bounds.endMs - bounds.startMs))
                        let ratio = Double(ms - bounds.startMs) / span
                        return leftPad + CGFloat(ratio) * plotW
                    }

                    func yFor(_ mgdl: Double) -> CGFloat {
                        let clamped = min(max(mgdl, yb.minV), yb.maxV)
                        let norm = (clamped - yb.minV) / max(1.0, yb.maxV - yb.minV)
                        return topPad + plotH * (1.0 - CGFloat(norm))
                    }

                    // Target range green band
                    let yHigh = yFor(highThresholdMgdl)
                    let yLow = yFor(lowThresholdMgdl)
                    let targetRect = CGRect(x: leftPad, y: yHigh, width: plotW, height: max(1, yLow - yHigh))
                    ctx.fill(Path(targetRect), with: .color(GumimiTheme.inRange.opacity(0.09)))

                    // Horizontal grid lines + Y labels
                    let gridStepMgdl: Double = unit == .mmolL ? 36.0 : 50.0
                    var g = ceil(yb.minV / gridStepMgdl) * gridStepMgdl
                    while g <= yb.maxV {
                        let y = yFor(g)
                        var line = Path()
                        line.move(to: CGPoint(x: leftPad, y: y))
                        line.addLine(to: CGPoint(x: leftPad + plotW, y: y))
                        ctx.stroke(line, with: .color(.white.opacity(0.08)), lineWidth: 1)

                        let label = Text(unit.format(mgdl: g)).font(.system(size: 10, design: .rounded)).foregroundColor(.gray)
                        ctx.draw(label, at: CGPoint(x: leftPad + plotW + 20, y: y), anchor: .center)
                        g += gridStepMgdl
                    }

                    // Target boundary dashed lines
                    for boundMgdl in [lowThresholdMgdl, highThresholdMgdl] {
                        let y = yFor(boundMgdl)
                        var p = Path()
                        p.move(to: CGPoint(x: leftPad, y: y))
                        p.addLine(to: CGPoint(x: leftPad + plotW, y: y))
                        let color = boundMgdl == lowThresholdMgdl ? GumimiTheme.low.opacity(0.45) : GumimiTheme.high.opacity(0.45)
                        ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    }

                    // Time axis labels
                    let tickCount = 4
                    for tIdx in 0...tickCount {
                        let ts = bounds.startMs + Int64(Double(bounds.endMs - bounds.startMs) * (Double(tIdx) / Double(tickCount)))
                        let x = xFor(ts)
                        let lbl = Text(shortTimeLabel(ts, hours: windowHours)).font(.system(size: 10)).foregroundColor(.gray)
                        ctx.draw(lbl, at: CGPoint(x: x, y: topPad + plotH + 12), anchor: .center)
                    }

                    // Clip all data curves, ribbons, and markers to plot box so zoomed charts never bleed over axis labels
                    var plotCtx = ctx
                    plotCtx.clip(to: Path(CGRect(x: leftPad, y: topPad, width: plotW, height: plotH)))

                    // Sensor / reset epoch boundary lines
                    var lastSensorId: String?
                    var lastEpoch: Int?
                    for r in readings {
                        let sensorChanged = (lastSensorId != nil && r.sensorId != lastSensorId)
                        let epochChanged = (!sensorChanged && lastEpoch != nil && r.sessionEpoch != lastEpoch)
                        if sensorChanged || epochChanged {
                            let x = xFor(r.timestampMs)
                            if x >= leftPad && x <= leftPad + plotW {
                                var epPath = Path()
                                epPath.move(to: CGPoint(x: x, y: topPad))
                                epPath.addLine(to: CGPoint(x: x, y: topPad + plotH))
                                let lineCol = sensorChanged ? GumimiTheme.inRange : GumimiTheme.forecast
                                plotCtx.stroke(epPath, with: .color(lineCol.opacity(0.65)), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                                let labelText = sensorChanged ? "Новая игла" : "Сброс #\(r.sessionEpoch + 1)"
                                let epLabel = Text(labelText)
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundColor(lineCol)
                                plotCtx.draw(epLabel, at: CGPoint(x: x + 4, y: topPad + 8), anchor: .leading)
                            }
                        }
                        lastSensorId = r.sensorId
                        lastEpoch = r.sessionEpoch
                    }

                    // Forecast uncertainty ribbon + dashed line
                    if forecast.count >= 2 && panOffsetHours >= -1.0 {
                        var band = Path()
                        for (idx, pt) in forecast.enumerated() {
                            let x = xFor(pt.timestampMs)
                            let y = yFor(pt.upperMgdl)
                            if idx == 0 { band.move(to: CGPoint(x: x, y: y)) }
                            else { band.addLine(to: CGPoint(x: x, y: y)) }
                        }
                        for pt in forecast.reversed() {
                            band.addLine(to: CGPoint(x: xFor(pt.timestampMs), y: yFor(pt.lowerMgdl)))
                        }
                        band.closeSubpath()
                        plotCtx.fill(band, with: .color(GumimiTheme.forecast.opacity(0.14)))

                        var fcPath = Path()
                        for (idx, pt) in forecast.enumerated() {
                            let p = CGPoint(x: xFor(pt.timestampMs), y: yFor(pt.valueMgdl))
                            if idx == 0 { fcPath.move(to: p) } else { fcPath.addLine(to: p) }
                        }
                        plotCtx.stroke(fcPath, with: .color(GumimiTheme.forecast), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    }

                    // Personal ML Ridge Forecast secondary curve (dotted purple)
                    if personalMlForecast.count >= 2 && panOffsetHours >= -1.0 {
                        var mlPath = Path()
                        for (idx, pt) in personalMlForecast.enumerated() {
                            let p = CGPoint(x: xFor(pt.timestampMs), y: yFor(pt.valueMgdl))
                            if idx == 0 { mlPath.move(to: p) } else { mlPath.addLine(to: p) }
                        }
                        plotCtx.stroke(mlPath, with: .color(Color.purple.opacity(0.85)), style: StrokeStyle(lineWidth: 2, dash: [2, 4]))
                    }

                    // Adaptive filter 90% credible interval ribbon (split across >20m gaps)
                    let uncReadings = readings.filter { $0.lowerUncertaintyMgdl != nil && $0.upperUncertaintyMgdl != nil }
                    if uncReadings.count >= 2 {
                        var segment: [GlucoseReading] = []
                        func flushUncSegment(_ seg: [GlucoseReading]) {
                            guard seg.count >= 2 else { return }
                            var uncBand = Path()
                            for (idx, r) in seg.enumerated() {
                                let pt = CGPoint(x: xFor(r.timestampMs), y: yFor(r.upperUncertaintyMgdl ?? r.glucoseMgdl))
                                if idx == 0 { uncBand.move(to: pt) } else { uncBand.addLine(to: pt) }
                            }
                            for r in seg.reversed() {
                                uncBand.addLine(to: CGPoint(x: xFor(r.timestampMs), y: yFor(r.lowerUncertaintyMgdl ?? r.glucoseMgdl)))
                            }
                            uncBand.closeSubpath()
                            plotCtx.fill(uncBand, with: .color(GumimiTheme.inRange.opacity(0.14)))
                        }
                        for r in uncReadings {
                            if let prev = segment.last,
                               (r.timestampMs - prev.timestampMs) > 20 * 60_000
                                || r.sensorId != prev.sensorId
                                || r.sessionEpoch != prev.sessionEpoch {
                                flushUncSegment(segment)
                                segment.removeAll(keepingCapacity: true)
                            }
                            segment.append(r)
                        }
                        flushUncSegment(segment)
                    }

                    // Readings segments colored by zone (break segments across >20m gaps or needle/epoch changes)
                    if readings.count >= 2 {
                        for i in 1..<readings.count {
                            let prev = readings[i - 1]
                            let curr = readings[i]
                            if curr.timestampMs - prev.timestampMs > 20 * 60_000
                                || curr.sensorId != prev.sensorId
                                || curr.sessionEpoch != prev.sessionEpoch { continue }
                            let p1 = CGPoint(x: xFor(prev.timestampMs), y: yFor(prev.glucoseMgdl))
                            let p2 = CGPoint(x: xFor(curr.timestampMs), y: yFor(curr.glucoseMgdl))
                            var seg = Path()
                            seg.move(to: p1)
                            seg.addLine(to: p2)
                            let col = GumimiTheme.glucoseColor(mgdl: curr.glucoseMgdl, lowMgdl: lowThresholdMgdl, highMgdl: highThresholdMgdl)
                            plotCtx.stroke(seg, with: .color(col), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        }
                    }

                    // Journal markers at bottom of plot
                    for j in journal where j.timestampMs >= bounds.startMs && j.timestampMs <= bounds.endMs {
                        let x = xFor(j.timestampMs)
                        if (j.carbsGrams ?? 0) > 0 {
                            let circle = Path(ellipseIn: CGRect(x: x - 5, y: topPad + plotH - 14, width: 10, height: 10))
                            plotCtx.fill(circle, with: .color(GumimiTheme.carbsOrange))
                        }
                        if (j.insulinUnits ?? 0) > 0 {
                            let rect = Path(CGRect(x: x - 4, y: topPad + 4, width: 8, height: 8))
                            plotCtx.fill(rect, with: .color(GumimiTheme.insulinBlue))
                        }
                        if let fg = j.fingerstickMgdl, fg > 10 {
                            let y = yFor(fg)
                            let dot = Path(ellipseIn: CGRect(x: x - 5, y: y - 5, width: 10, height: 10))
                            plotCtx.fill(dot, with: .color(.white))
                            plotCtx.stroke(dot, with: .color(GumimiTheme.low), lineWidth: 2)
                        }
                    }

                    // Active point dot + scrub crosshair
                    if let last = readings.last {
                        let pt = CGPoint(x: xFor(last.timestampMs), y: yFor(last.glucoseMgdl))
                        if pt.x >= leftPad && pt.x <= leftPad + plotW {
                            let outer = Path(ellipseIn: CGRect(x: pt.x - 6, y: pt.y - 6, width: 12, height: 12))
                            plotCtx.fill(outer, with: .color(GumimiTheme.glucoseColor(mgdl: last.glucoseMgdl, lowMgdl: lowThresholdMgdl, highMgdl: highThresholdMgdl).opacity(0.3)))
                            let inner = Path(ellipseIn: CGRect(x: pt.x - 3.5, y: pt.y - 3.5, width: 7, height: 7))
                            plotCtx.fill(inner, with: .color(.white))
                        }
                    }

                    if let s = scrubbedReading {
                        let x = xFor(s.timestampMs)
                        let y = yFor(s.glucoseMgdl)
                        var vline = Path()
                        vline.move(to: CGPoint(x: x, y: topPad))
                        vline.addLine(to: CGPoint(x: x, y: topPad + plotH))
                        plotCtx.stroke(vline, with: .color(.white.opacity(0.45)), lineWidth: 1)
                        let dot = Path(ellipseIn: CGRect(x: x - 5, y: y - 5, width: 10, height: 10))
                        plotCtx.fill(dot, with: .color(.white))
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            scrubClearWork?.cancel()
                            scrubClearWork = nil
                            let x = value.location.x
                            let span = max(1.0, Double(bounds.endMs - bounds.startMs))
                            let plotW = max(10.0, Double(geo.size.width - 44))
                            let ratio = min(max((Double(x) - 4.0) / plotW, 0.0), 1.0)
                            let targetMs = bounds.startMs + Int64(ratio * span)
                            scrubbedReading = readings.min(by: { abs($0.timestampMs - targetMs) < abs($1.timestampMs - targetMs) })
                        }
                        .onEnded { _ in
                            scrubClearWork?.cancel()
                            let work = DispatchWorkItem {
                                scrubbedReading = nil
                            }
                            scrubClearWork = work
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
                        }
                )
                .simultaneousGesture(
                    MagnificationGesture()
                        .updating($pinchScale) { val, state, _ in
                            state = min(max(val, 0.4), 3.0)
                        }
                        .onEnded { val in
                            let next = min(max(windowHours / Double(val), 1.0), 720.0)
                            onZoomHoursChanged?(next)
                        }
                )
            }
            .frame(height: 235)

            if showTreatmentTrack && !journal.isEmpty {
                treatmentSubTrackCanvas
                    .frame(height: 36)
            }
        }
    }

    private var treatmentSubTrackCanvas: some View {
        let bounds = timeBounds
        let hasActiveEvents = journal.contains { ($0.insulinUnits ?? 0) > 0 || ($0.carbsGrams ?? 0) > 0 }
        return Canvas { ctx, size in
            guard hasActiveEvents else { return }
            let leftPad: CGFloat = 4
            let rightPad: CGFloat = 40
            let plotW = max(10, size.width - leftPad - rightPad)
            let steps = 32
            let spanMs = max(1, bounds.endMs - bounds.startMs)
            var summaries: [ActiveTreatmentSummary] = []
            summaries.reserveCapacity(steps + 1)
            for k in 0...steps {
                let ts = bounds.startMs + Int64(Double(spanMs) * (Double(k) / Double(steps)))
                summaries.append(GlucoseForecastEngine.activeSummary(atMs: ts, journal: journal))
            }
            let maxIob = max(1.0, summaries.map(\.iobUnits).max() ?? 1.0)
            let maxCob = max(15.0, summaries.map(\.cobGrams).max() ?? 15.0)

            var iobArea = Path()
            iobArea.move(to: CGPoint(x: leftPad, y: size.height))
            for k in 0...steps {
                let x = leftPad + CGFloat(Double(k) / Double(steps)) * plotW
                let y = size.height - CGFloat(summaries[k].iobUnits / maxIob) * (size.height - 6)
                iobArea.addLine(to: CGPoint(x: x, y: y))
            }
            iobArea.addLine(to: CGPoint(x: leftPad + plotW, y: size.height))
            iobArea.closeSubpath()
            ctx.fill(iobArea, with: .color(GumimiTheme.insulinBlue.opacity(0.28)))

            var cobArea = Path()
            cobArea.move(to: CGPoint(x: leftPad, y: size.height))
            for k in 0...steps {
                let x = leftPad + CGFloat(Double(k) / Double(steps)) * plotW
                let y = size.height - CGFloat(summaries[k].cobGrams / maxCob) * (size.height - 6)
                cobArea.addLine(to: CGPoint(x: x, y: y))
            }
            cobArea.addLine(to: CGPoint(x: leftPad + plotW, y: size.height))
            cobArea.closeSubpath()
            ctx.fill(cobArea, with: .color(GumimiTheme.carbsOrange.opacity(0.24)))

            ctx.draw(Text("IOB/COB").font(.system(size: 8.5)).foregroundColor(.gray), at: CGPoint(x: leftPad + plotW + 20, y: size.height / 2))
        }
    }

    private func formatTime(_ ms: Int64) -> String {
        let f = windowHours > 48 ? Self.fullDateTimeFormatter : Self.shortTimeFormatter
        return f.string(from: Date(timeIntervalSince1970: Double(ms) / 1000.0))
    }

    private func shortTimeLabel(_ ms: Int64, hours: Double) -> String {
        let f = hours > 48 ? Self.shortDateFormatter : Self.shortTimeFormatter
        return f.string(from: Date(timeIntervalSince1970: Double(ms) / 1000.0))
    }
}
