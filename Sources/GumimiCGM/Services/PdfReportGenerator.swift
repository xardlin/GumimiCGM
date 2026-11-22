import Foundation
import UIKit
import SibionicsKit

/// Generates a crisp A4 Russian clinical report PDF containing KPIs (Mean, GMI, CV%, TIR%),
/// a vector 24h AGP chart, and recent calibrations & treatments.
public enum PdfReportGenerator {
    public static func generateReport(
        sensor: SensorRecord?,
        stats: GlucoseStatsSummary,
        agp: [AgpBucket],
        journal: [JournalEntry],
        unit: GlucoseUnit,
        days: Int
    ) -> Data {
        let pageRect = CGRect(x: 0, y: 0, width: 595.2, height: 841.8) // A4
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)

        return renderer.pdfData { ctx in
            ctx.beginPage()
            let cg = ctx.cgContext
            let margin: CGFloat = 36
            let contentW = pageRect.width - margin * 2
            var y: CGFloat = 36

            // Header
            drawText("Отчёт мониторинга глюкозы — GumimiCGM", at: CGPoint(x: margin, y: y), size: 20, bold: true, color: .black)
            y += 28
            let df = DateFormatter()
            df.dateFormat = "dd.MM.yyyy HH:mm"
            let sensorDesc = sensor.map { "\($0.displayName) (\($0.variant.shortLabelRu), Цикл #\($0.sessionEpoch + 1))" } ?? "Нет активного датчика"
            drawText("Период: последние \(days) дн. • Сформирован: \(df.string(from: Date()))", at: CGPoint(x: margin, y: y), size: 11, bold: false, color: .darkGray)
            y += 16
            drawText("Датчик: \(sensorDesc)", at: CGPoint(x: margin, y: y), size: 11, bold: false, color: .darkGray)
            y += 24

            // KPI Summary Boxes
            let cardW = (contentW - 24) / 4
            let cardH: CGFloat = 62
            let kpis: [(String, String)] = [
                ("Средний сахар", "\(unit.format(mgdl: stats.averageMgdl)) \(unit.labelRu)"),
                ("GMI (оценка HbA1c)", String(format: "%.1f%%", stats.gmiPercent)),
                ("Вариабельность CV", String(format: "%.1f%%", stats.cvPercent)),
                ("Время в норме TIR", String(format: "%.0f%%", stats.inRangePct)),
            ]
            for (idx, item) in kpis.enumerated() {
                let bx = margin + CGFloat(idx) * (cardW + 8)
                let box = CGRect(x: bx, y: y, width: cardW, height: cardH)
                cg.setFillColor(UIColor(white: 0.96, alpha: 1).cgColor)
                cg.fill(box)
                cg.setStrokeColor(UIColor(white: 0.82, alpha: 1).cgColor)
                cg.stroke(box, width: 0.8)
                drawText(item.0, at: CGPoint(x: bx + 8, y: y + 10), size: 9.5, bold: false, color: .darkGray)
                drawText(item.1, at: CGPoint(x: bx + 8, y: y + 28), size: 15, bold: true, color: .black)
            }
            y += cardH + 22

            // Time in Range horizontal stacked bar
            drawText("Распределение времени по диапазонам (TIR, \(stats.count) измерений)", at: CGPoint(x: margin, y: y), size: 13, bold: true, color: .black)
            y += 20
            let barH: CGFloat = 20
            let zones: [(String, Double, UIColor)] = [
                ("<3.0", stats.veryLowPct, UIColor.systemRed),
                ("3.0–3.9", stats.lowPct, UIColor(red: 0.92, green: 0.25, blue: 0.38, alpha: 1)),
                ("3.9–10.0", stats.inRangePct, UIColor(red: 0.14, green: 0.72, blue: 0.48, alpha: 1)),
                ("10.0–13.9", stats.highPct, UIColor(red: 0.95, green: 0.65, blue: 0.05, alpha: 1)),
                (">13.9", stats.veryHighPct, UIColor.systemOrange),
            ]
            var curX = margin
            for z in zones where z.1 > 0.2 {
                let w = max(2.0, contentW * CGFloat(z.1 / 100.0))
                cg.setFillColor(z.2.cgColor)
                cg.fill(CGRect(x: curX, y: y, width: w, height: barH))
                curX += w
            }
            y += barH + 8
            let legendText = zones.map { String(format: "%@: %.1f%%", $0.0, $0.1) }.joined(separator: "   •   ")
            drawText(legendText, at: CGPoint(x: margin, y: y), size: 9.5, bold: false, color: .darkGray)
            y += 26

            // Vector AGP 24h Plot
            drawText("Амбулаторный гликемический профиль (AGP 00:00–24:00)", at: CGPoint(x: margin, y: y), size: 13, bold: true, color: .black)
            y += 18
            let plotRect = CGRect(x: margin + 32, y: y, width: contentW - 42, height: 220)
            drawAgpVectorPlot(cg: cg, rect: plotRect, agp: agp, unit: unit)
            y += 248

            // Recent journal treatments & calibrations
            drawText("Последние записи дневника и калибровки", at: CGPoint(x: margin, y: y), size: 13, bold: true, color: .black)
            y += 18
            let jDf = DateFormatter()
            jDf.dateFormat = "dd.MM HH:mm"
            for entry in journal.prefix(12) {
                var parts: [String] = [jDf.string(from: Date(timeIntervalSince1970: Double(entry.timestampMs) / 1000.0))]
                if let c = entry.carbsGrams { parts.append("Углеводы: \(Int(c)) г") }
                if let u = entry.insulinUnits { parts.append(String(format: "Инсулин: %.1f Ед", u)) }
                if let fg = entry.fingerstickMgdl {
                    let calTag = entry.isCalibration ? " (калибровка)" : ""
                    parts.append("Глюкометр: \(unit.format(mgdl: fg)) \(unit.labelRu)\(calTag)")
                }
                if !entry.note.isEmpty { parts.append(entry.note) }
                drawText("• " + parts.joined(separator: "  |  "), at: CGPoint(x: margin, y: y), size: 9.5, bold: false, color: .black)
                y += 15
                if y > pageRect.height - 60 { break }
            }

            // Footer disclaimer
            let footer = "GumimiCGM — экспериментальное приложение (GPL-3.0, алгоритмы JugglucoNG). Не является медицинским изделием."
            drawText(footer, at: CGPoint(x: margin, y: pageRect.height - 34), size: 8.5, bold: false, color: .gray)
        }
    }

    private static func drawAgpVectorPlot(cg: CGContext, rect: CGRect, agp: [AgpBucket], unit: GlucoseUnit) {
        cg.setFillColor(UIColor(white: 0.985, alpha: 1).cgColor)
        cg.fill(rect)
        cg.setStrokeColor(UIColor(white: 0.80, alpha: 1).cgColor)
        cg.stroke(rect, width: 0.8)

        guard agp.count >= 2 else {
            drawText("Недостаточно данных для построения AGP", at: CGPoint(x: rect.minX + 16, y: rect.midY - 8), size: 11, bold: false, color: .gray)
            return
        }

        let minMgdl = 36.0
        let maxMgdl = max(252.0, (agp.map(\.p90Mgdl).max() ?? 220.0) + 18.0)
        func xOf(_ mod: Int) -> CGFloat { rect.minX + CGFloat(Double(mod) / 1440.0) * rect.width }
        func yOf(_ mgdl: Double) -> CGFloat {
            let norm = (min(max(mgdl, minMgdl), maxMgdl) - minMgdl) / (maxMgdl - minMgdl)
            return rect.maxY - CGFloat(norm) * rect.height
        }

        // Target range [3.9..10.0 mmol/L]
        let yTop = yOf(180.0)
        let yBot = yOf(70.2)
        cg.setFillColor(UIColor(red: 0.14, green: 0.72, blue: 0.48, alpha: 0.12).cgColor)
        cg.fill(CGRect(x: rect.minX, y: yTop, width: rect.width, height: max(1, yBot - yTop)))

        // Y grid + axis labels
        for g in [70.2, 108.0, 144.0, 180.0, 216.0] where g <= maxMgdl {
            let yy = yOf(g)
            cg.setStrokeColor(UIColor(white: 0.85, alpha: 1).cgColor)
            cg.setLineWidth(0.5)
            cg.move(to: CGPoint(x: rect.minX, y: yy))
            cg.addLine(to: CGPoint(x: rect.maxX, y: yy))
            cg.strokePath()
            drawText(unit.format(mgdl: g), at: CGPoint(x: rect.minX - 28, y: yy - 6), size: 8.5, bold: false, color: .darkGray)
        }

        // X hour labels
        for hr in [0, 6, 12, 18, 24] {
            let xx = rect.minX + CGFloat(Double(hr) / 24.0) * rect.width
            drawText("\(hr):00", at: CGPoint(x: min(rect.maxX - 22, max(rect.minX - 6, xx - 10)), y: rect.maxY + 4), size: 8.5, bold: false, color: .darkGray)
        }

        // 10-90 band
        let p1090 = UIBezierPath()
        for (i, b) in agp.enumerated() {
            let pt = CGPoint(x: xOf(b.minuteOfDay), y: yOf(b.p90Mgdl))
            if i == 0 { p1090.move(to: pt) } else { p1090.addLine(to: pt) }
        }
        for b in agp.reversed() { p1090.addLine(to: CGPoint(x: xOf(b.minuteOfDay), y: yOf(b.p10Mgdl))) }
        p1090.close()
        cg.addPath(p1090.cgPath)
        cg.setFillColor(UIColor(red: 0.12, green: 0.56, blue: 0.72, alpha: 0.16).cgColor)
        cg.fillPath()

        // 25-75 band
        let p2575 = UIBezierPath()
        for (i, b) in agp.enumerated() {
            let pt = CGPoint(x: xOf(b.minuteOfDay), y: yOf(b.p75Mgdl))
            if i == 0 { p2575.move(to: pt) } else { p2575.addLine(to: pt) }
        }
        for b in agp.reversed() { p2575.addLine(to: CGPoint(x: xOf(b.minuteOfDay), y: yOf(b.p25Mgdl))) }
        p2575.close()
        cg.addPath(p2575.cgPath)
        cg.setFillColor(UIColor(red: 0.12, green: 0.56, blue: 0.72, alpha: 0.30).cgColor)
        cg.fillPath()

        // Median 50% line
        let med = UIBezierPath()
        for (i, b) in agp.enumerated() {
            let pt = CGPoint(x: xOf(b.minuteOfDay), y: yOf(b.p50Mgdl))
            if i == 0 { med.move(to: pt) } else { med.addLine(to: pt) }
        }
        cg.addPath(med.cgPath)
        cg.setStrokeColor(UIColor(red: 0.04, green: 0.42, blue: 0.60, alpha: 1).cgColor)
        cg.setLineWidth(2.0)
        cg.strokePath()
    }

    private static func drawText(_ text: String, at origin: CGPoint, size: CGFloat, bold: Bool, color: UIColor) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size),
            .foregroundColor: color,
        ]
        NSAttributedString(string: text, attributes: attrs).draw(at: origin)
    }
}
