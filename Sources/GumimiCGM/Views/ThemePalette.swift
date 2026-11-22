import SwiftUI
import SibionicsKit

enum GumimiTheme {
    static let background = Color(red: 0.043, green: 0.059, blue: 0.078)     // #0B0F14
    static let card = Color(red: 0.082, green: 0.110, blue: 0.141)           // #151C24
    static let cardElevated = Color(red: 0.114, green: 0.149, blue: 0.192)   // #1D2631
    static let inRange = Color(red: 0.180, green: 0.898, blue: 0.616)        // #2EE59D
    static let low = Color(red: 1.000, green: 0.302, blue: 0.427)            // #FF4D6D
    static let high = Color(red: 1.000, green: 0.718, blue: 0.012)           // #FFB703
    static let forecast = Color(red: 0.447, green: 0.937, blue: 0.867)       // #72EFDD
    static let insulinBlue = Color(red: 0.333, green: 0.659, blue: 1.000)
    static let carbsOrange = Color(red: 1.000, green: 0.569, blue: 0.302)
    static let textSecondary = Color(white: 0.65)

    static func glucoseColor(mgdl: Double, lowMgdl: Double = 70.2, highMgdl: Double = 180.0) -> Color {
        if mgdl < lowMgdl { return low }
        if mgdl > highMgdl { return high }
        return inRange
    }

    static func cardStyle<Content: View>(_ content: Content) -> some View {
        content
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(card))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.06), lineWidth: 1)
            )
    }

    static func formatWearDuration(fromMs startMs: Int64, nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> String {
        guard startMs > 0, nowMs >= startMs else { return "0 ч" }
        let totalHours = Int((nowMs - startMs) / 3_600_000)
        let days = totalHours / 24
        let hours = totalHours % 24
        return days > 0 ? "\(days) дн. \(hours) ч" : "\(hours) ч"
    }

    static func formatAge(_ timestampMs: Int64, nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> String {
        guard timestampMs > 0 else { return "нет данных" }
        let sec = max(0, Int((nowMs - timestampMs) / 1000))
        if sec < 60 { return "только что" }
        let min = sec / 60
        if min < 60 { return "\(min) мин назад" }
        let hrs = min / 60
        return "\(hrs) ч \(min % 60) м назад"
    }
}
