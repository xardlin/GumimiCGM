import SwiftUI
import UIKit
import SibionicsKit

struct NightstandModeView: View {
    @EnvironmentObject var appState: AppStateViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var brightness: Double = 0.75
    @State private var currentTime = Date()
    private let clockTimer = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    private var timeText: String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: currentTime)
    }

    var body: some View {
        let reading = appState.latestReading
        let valStr = reading.map { appState.unit.format(mgdl: $0.glucoseMgdl) } ?? "--"
        let color = reading.map {
            GumimiTheme.glucoseColor(
                mgdl: $0.glucoseMgdl,
                lowMgdl: appState.alarmSettings.lowMgdl,
                highMgdl: appState.alarmSettings.highMgdl
            )
        } ?? .gray
        let fc30 = appState.forecastPoints.first(where: { reading != nil && ($0.timestampMs - reading!.timestampMs) >= 29 * 60_000 })
        let recent3h = Array(appState.chartReadings.suffix(180))

        return ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 18) {
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Label("Закрыть", systemImage: "xmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white.opacity(0.75))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.white.opacity(0.08)))
                    }

                    Spacer()

                    HStack(spacing: 8) {
                        Image(systemName: "sun.min.fill")
                            .font(.caption)
                            .foregroundColor(.gray)
                        Slider(value: $brightness, in: 0.2...1.0)
                            .frame(width: 110)
                            .tint(GumimiTheme.forecast)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)

                Spacer()

                Text(timeText)
                    .font(.system(size: 46, weight: .light, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.white.opacity(0.72))

                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(valStr)
                        .font(.system(size: 108, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(color)
                    Text(reading?.trend.symbol ?? "•")
                        .font(.system(size: 56, weight: .semibold))
                        .foregroundColor(color)
                }

                if let r = reading {
                    HStack(spacing: 12) {
                        Text("\(appState.unit.labelRu) • Δ \(appState.unit.formatDelta(mgdlDelta: r.rateMgdlPerMin * 5.0))/5м")
                        if let f30 = fc30 {
                            Text("• 30м: \(appState.unit.format(mgdl: f30.valueMgdl))")
                                .foregroundColor(GumimiTheme.forecast)
                        }
                    }
                    .font(.headline.monospacedDigit())
                    .foregroundColor(.white.opacity(0.8))

                    Text("Обновлено: \(GumimiTheme.formatAge(r.timestampMs))")
                        .font(.caption)
                        .foregroundColor(.gray)
                }

                if let hint = appState.currentDoseHint {
                    Text(hint.formattedRu(unit: appState.unit))
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(hint.kind == .carbs ? GumimiTheme.low : GumimiTheme.insulinBlue)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Capsule().fill((hint.kind == .carbs ? GumimiTheme.low : GumimiTheme.insulinBlue).opacity(0.18)))
                }

                if recent3h.count >= 2 {
                    Canvas { ctx, size in
                        let vals = recent3h.map(\.glucoseMgdl)
                        let lo = min(appState.alarmSettings.lowMgdl - 18, (vals.min() ?? 54) - 10)
                        let hi = max(appState.alarmSettings.highMgdl + 18, (vals.max() ?? 200) + 10)
                        let t0 = recent3h.first!.timestampMs
                        let span = max(1.0, Double(recent3h.last!.timestampMs - t0))
                        var path = Path()
                        for (i, pt) in recent3h.enumerated() {
                            let x = CGFloat(Double(pt.timestampMs - t0) / span) * size.width
                            let yNorm = (pt.glucoseMgdl - lo) / max(1.0, hi - lo)
                            let y = size.height * (1.0 - CGFloat(yNorm))
                            if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                        }
                        ctx.stroke(path, with: .color(color.opacity(0.85)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    }
                    .frame(height: 80)
                    .padding(.horizontal, 28)
                }

                if let alarm = appState.activeAlarmBanner {
                    Button {
                        appState.snoozeActiveAlarms()
                    } label: {
                        Label("Тише \(appState.alarmSettings.snoozeMinutes) мин: \(alarm.kind.titleRu)", systemImage: "bell.slash.fill")
                            .font(.headline)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                            .background(Capsule().fill(GumimiTheme.low))
                            .foregroundColor(.white)
                    }
                }

                Spacer()
            }
            .opacity(brightness)
        }
        .onReceive(clockTimer) { val in
            currentTime = val
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}
