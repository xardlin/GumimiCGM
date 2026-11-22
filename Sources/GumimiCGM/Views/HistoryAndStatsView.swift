import SwiftUI
import UniformTypeIdentifiers
import SibionicsKit

private struct StatsPeriod: Identifiable {
    let label: String
    let days: Int
    var id: Int { days }
}

private struct PdfReportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.pdf] }
    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let d = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = d
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct HistoryAndStatsView: View {
    @EnvironmentObject var appState: AppStateViewModel
    @State private var selectedDays: Int = 14
    @State private var stats: GlucoseStatsSummary?
    @State private var agp: [AgpBucket] = []
    @State private var recentRows: [GlucoseReading] = []
    @State private var pdfDoc: PdfReportDocument?
    @State private var showPdfExporter = false

    private let periods: [StatsPeriod] = [
        StatsPeriod(label: "24ч", days: 1),
        StatsPeriod(label: "7д", days: 7),
        StatsPeriod(label: "14д", days: 14),
        StatsPeriod(label: "30д", days: 30),
        StatsPeriod(label: "90д", days: 90)
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    Picker("Период", selection: $selectedDays) {
                        ForEach(periods) { p in
                            Text(p.label).tag(p.days)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: selectedDays) { _ in reloadStats() }

                    if let st = stats, st.count > 0 {
                        tirCard(st)
                        metricsGrid(st)
                        agpCard
                        recentListCard
                    } else {
                        GumimiTheme.cardStyle(
                            VStack(spacing: 8) {
                                Image(systemName: "chart.xyaxis.line")
                                    .font(.largeTitle)
                                    .foregroundColor(GumimiTheme.textSecondary)
                                Text("За выбранный период пока нет данных")
                                    .foregroundColor(.white)
                                Text("Подключите датчик или включите Демо-режим на вкладке «Датчик».")
                                    .font(.caption)
                                    .foregroundColor(GumimiTheme.textSecondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                        )
                    }
                }
                .padding(14)
            }
            .background(GumimiTheme.background.ignoresSafeArea())
            .navigationTitle("История и статистика")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        exportPdfReport()
                    } label: {
                        Label("PDF", systemImage: "doc.richtext")
                    }
                    .disabled((stats?.count ?? 0) == 0)
                }
            }
            .onAppear { reloadStats() }
            .fileExporter(isPresented: $showPdfExporter, document: pdfDoc, contentType: .pdf, defaultFilename: "GumimiCGM_Report_\(selectedDays)d") { _ in }
        }
    }

    private func exportPdfReport() {
        let nowMs = max(Int64(Date().timeIntervalSince1970 * 1000), appState.latestReading?.timestampMs ?? 0)
        let fromMs = nowMs - Int64(selectedDays) * 86_400_000
        let currentStats = stats ?? appState.store.computeStats(fromMs: fromMs, toMs: nowMs + 60_000)
        let journal = appState.store.fetchJournalEntries(fromMs: fromMs, toMs: nowMs + 60_000)
        let data = PdfReportGenerator.generateReport(
            sensor: appState.activeSensor,
            stats: currentStats,
            agp: agp,
            journal: journal,
            unit: appState.unit,
            days: selectedDays
        )
        pdfDoc = PdfReportDocument(data: data)
        showPdfExporter = true
    }

    private func reloadStats() {
        let nowMs = max(Int64(Date().timeIntervalSince1970 * 1000), appState.latestReading?.timestampMs ?? 0)
        let fromMs = nowMs - Int64(selectedDays) * 86_400_000
        stats = appState.store.computeStats(fromMs: fromMs, toMs: nowMs + 60_000)
        agp = appState.store.computeAgpProfile(fromMs: fromMs, toMs: nowMs + 60_000)
        recentRows = Array(appState.store.fetchReadings(fromMs: nowMs - 6 * 3_600_000, toMs: nowMs + 60_000).reversed().prefix(40))
    }

    private func tirCard(_ st: GlucoseStatsSummary) -> some View {
        GumimiTheme.cardStyle(
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Время в диапазоне (TIR)")
                        .font(.headline)
                        .foregroundColor(.white)
                    Spacer()
                    Text("\(Int(st.inRangePct.rounded()))% в норме")
                        .font(.subheadline.bold())
                        .foregroundColor(GumimiTheme.inRange)
                }

                GeometryReader { geo in
                    HStack(spacing: 2) {
                        tirBarSegment(pct: st.veryLowPct, totalWidth: geo.size.width, color: Color.red)
                        tirBarSegment(pct: st.lowPct, totalWidth: geo.size.width, color: GumimiTheme.low)
                        tirBarSegment(pct: st.inRangePct, totalWidth: geo.size.width, color: GumimiTheme.inRange)
                        tirBarSegment(pct: st.highPct, totalWidth: geo.size.width, color: GumimiTheme.high)
                        tirBarSegment(pct: st.veryHighPct, totalWidth: geo.size.width, color: Color.orange)
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 18)

                VStack(spacing: 4) {
                    tirLegendRow("В норме (3.9–10.0)", pct: st.inRangePct, color: GumimiTheme.inRange)
                    tirLegendRow("Выше (>10.0)", pct: st.highPct, color: GumimiTheme.high)
                    tirLegendRow("Сильно выше (>13.9)", pct: st.veryHighPct, color: .orange)
                    tirLegendRow("Ниже (<3.9)", pct: st.lowPct, color: GumimiTheme.low)
                    tirLegendRow("Опасно низкий (<3.0)", pct: st.veryLowPct, color: .red)
                }
            }
        )
    }

    @ViewBuilder
    private func tirBarSegment(pct: Double, totalWidth: CGFloat, color: Color) -> some View {
        if pct > 0.4 {
            Rectangle()
                .fill(color)
                .frame(width: max(3, totalWidth * CGFloat(pct / 100.0)))
        }
    }

    private func tirLegendRow(_ title: String, pct: Double, color: Color) -> some View {
        HStack {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title).font(.caption).foregroundColor(GumimiTheme.textSecondary)
            Spacer()
            Text(String(format: "%.1f%%", pct)).font(.caption.monospacedDigit().weight(.semibold)).foregroundColor(.white)
        }
    }

    private func metricsGrid(_ st: GlucoseStatsSummary) -> some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            metricTile("Средний сахар", value: "\(appState.unit.format(mgdl: st.averageMgdl)) \(appState.unit.labelRu)", color: .white)
            metricTile("GMI (оценка HbA1c)", value: String(format: "%.1f%%", st.gmiPercent), color: GumimiTheme.forecast)
            metricTile("Вариабельность (CV)", value: String(format: "%.1f%%", st.cvPercent), color: st.cvPercent <= 36 ? GumimiTheme.inRange : GumimiTheme.high)
            metricTile("Охват датчика", value: "\(st.count) точек (\(Int(st.capturePct.rounded()))%)", color: .white)
        }
    }

    private func metricTile(_ title: String, value: String, color: Color) -> some View {
        GumimiTheme.cardStyle(
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.caption).foregroundColor(GumimiTheme.textSecondary)
                Text(value).font(.title3.bold().monospacedDigit()).foregroundColor(color)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        )
    }

    private var agpCard: some View {
        GumimiTheme.cardStyle(
            VStack(alignment: .leading, spacing: 8) {
                Text("Суточный профиль (AGP 00:00–24:00)")
                    .font(.headline)
                    .foregroundColor(.white)
                Text("Медиана (сплошная) и коридор 25–75% / 10–90% по всем дням")
                    .font(.caption)
                    .foregroundColor(GumimiTheme.textSecondary)

                Canvas { ctx, size in
                    guard agp.count >= 2 else { return }
                    let padR: CGFloat = 34
                    let padB: CGFloat = 18
                    let w = max(10, size.width - padR)
                    let h = max(10, size.height - padB)
                    let maxMgdl = max(252.0, (agp.map(\.p90Mgdl).max() ?? 220.0) + 18.0)
                    let minMgdl = 36.0

                    func xOf(_ mod: Int) -> CGFloat { CGFloat(Double(mod) / 1440.0) * w }
                    func yOf(_ mgdl: Double) -> CGFloat {
                        let norm = (min(max(mgdl, minMgdl), maxMgdl) - minMgdl) / (maxMgdl - minMgdl)
                        return h * (1.0 - CGFloat(norm))
                    }

                    // Target green corridor
                    let rect = CGRect(x: 0, y: yOf(180), width: w, height: max(1, yOf(70.2) - yOf(180)))
                    ctx.fill(Path(rect), with: .color(GumimiTheme.inRange.opacity(0.08)))

                    // 10-90 band
                    var p1090 = Path()
                    for (i, b) in agp.enumerated() {
                        let pt = CGPoint(x: xOf(b.minuteOfDay), y: yOf(b.p90Mgdl))
                        if i == 0 { p1090.move(to: pt) } else { p1090.addLine(to: pt) }
                    }
                    for b in agp.reversed() { p1090.addLine(to: CGPoint(x: xOf(b.minuteOfDay), y: yOf(b.p10Mgdl))) }
                    p1090.closeSubpath()
                    ctx.fill(p1090, with: .color(GumimiTheme.forecast.opacity(0.14)))

                    // 25-75 band
                    var p2575 = Path()
                    for (i, b) in agp.enumerated() {
                        let pt = CGPoint(x: xOf(b.minuteOfDay), y: yOf(b.p75Mgdl))
                        if i == 0 { p2575.move(to: pt) } else { p2575.addLine(to: pt) }
                    }
                    for b in agp.reversed() { p2575.addLine(to: CGPoint(x: xOf(b.minuteOfDay), y: yOf(b.p25Mgdl))) }
                    p2575.closeSubpath()
                    ctx.fill(p2575, with: .color(GumimiTheme.forecast.opacity(0.28)))

                    // Median 50% line
                    var med = Path()
                    for (i, b) in agp.enumerated() {
                        let pt = CGPoint(x: xOf(b.minuteOfDay), y: yOf(b.p50Mgdl))
                        if i == 0 { med.move(to: pt) } else { med.addLine(to: pt) }
                    }
                    ctx.stroke(med, with: .color(GumimiTheme.forecast), lineWidth: 2.5)

                    for hr in [0, 6, 12, 18, 24] {
                        let x = CGFloat(Double(hr) / 24.0) * w
                        ctx.draw(Text("\(hr):00").font(.system(size: 9)).foregroundColor(.gray), at: CGPoint(x: min(w - 14, max(14, x)), y: h + 9))
                    }
                    for g in [70.2, 180.0] {
                        ctx.draw(Text(appState.unit.format(mgdl: g)).font(.system(size: 9)).foregroundColor(.gray), at: CGPoint(x: w + 16, y: yOf(g)))
                    }
                }
                .frame(height: 170)
            }
        )
    }

    private var recentListCard: some View {
        GumimiTheme.cardStyle(
            VStack(alignment: .leading, spacing: 8) {
                Text("Последние показания")
                    .font(.headline)
                    .foregroundColor(.white)
                ForEach(recentRows.prefix(20)) { r in
                    HStack {
                        Text(formatDateTime(r.timestampMs))
                            .font(.caption.monospacedDigit())
                            .foregroundColor(GumimiTheme.textSecondary)
                        Spacer()
                        Text("Ц\(r.sessionEpoch + 1) • #\(r.minuteIndex)")
                            .font(.caption2.monospacedDigit())
                            .foregroundColor(.gray)
                        Text("\(appState.unit.format(mgdl: r.glucoseMgdl)) \(r.trend.symbol)")
                            .font(.subheadline.bold().monospacedDigit())
                            .foregroundColor(GumimiTheme.glucoseColor(mgdl: r.glucoseMgdl))
                            .frame(width: 72, alignment: .trailing)
                    }
                    Divider().overlay(Color.white.opacity(0.05))
                }
            }
        )
    }

    private func formatDateTime(_ ms: Int64) -> String {
        let f = DateFormatter()
        f.dateFormat = "dd.MM HH:mm"
        return f.string(from: Date(timeIntervalSince1970: Double(ms) / 1000.0))
    }
}
