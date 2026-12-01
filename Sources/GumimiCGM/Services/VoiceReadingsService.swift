import Foundation
import AVFoundation
import SibionicsKit

/// Announces live CGM readings, trend, 30-min forecast, and urgent alarms in Russian using AVSpeechSynthesizer.
@MainActor
public final class VoiceReadingsService: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var lastSpokenAt: Date?

    public var onSpeechFinished: (@MainActor () -> Void)?

    public override init() {
        super.init()
        synthesizer.delegate = self
    }

    public func speakReadingIfDue(
        _ reading: GlucoseReading,
        forecast30: GlucoseForecastPoint?,
        unit: GlucoseUnit,
        enabled: Bool,
        intervalMinutes: Int,
        onlyOutOfRange: Bool,
        lowMgdl: Double,
        highMgdl: Double
    ) {
        guard enabled else { return }
        let outOfRange = reading.glucoseMgdl <= lowMgdl || reading.glucoseMgdl >= highMgdl
        if onlyOutOfRange && !outOfRange { return }

        let now = Date()
        let minSec = TimeInterval(max(intervalMinutes, 1) * 60 - 5)
        if let last = lastSpokenAt, now.timeIntervalSince(last) < minSec {
            return
        }
        lastSpokenAt = now
        let text = Self.formatSpeechTextRu(reading: reading, forecast30: forecast30, unit: unit)
        speakText(text, interrupt: false)
    }

    public func speakAlarm(_ alarm: TriggeredAlarm) {
        let cleaned = alarm.messageRu
            .replacingOccurrences(of: "↑↑", with: "стремительно вверх")
            .replacingOccurrences(of: "↑", with: "вверх")
            .replacingOccurrences(of: "↗", with: "плавно вверх")
            .replacingOccurrences(of: "→", with: "стабильно")
            .replacingOccurrences(of: "↘", with: "плавно вниз")
            .replacingOccurrences(of: "↓", with: "вниз")
            .replacingOccurrences(of: "↓↓", with: "стремительно вниз")
        speakText("\(alarm.kind.titleRu). \(cleaned)", interrupt: true)
    }

    public func speakTestSample(reading: GlucoseReading?, forecast30: GlucoseForecastPoint?, unit: GlucoseUnit) {
        if let r = reading {
            speakText(Self.formatSpeechTextRu(reading: r, forecast30: forecast30, unit: unit), interrupt: true)
        } else {
            speakText("Голосовое оповещение Гумими Си Джи Эм работает. Сахар 5 и 6, стабильно.", interrupt: true)
        }
    }

    public static func formatSpeechTextRu(
        reading: GlucoseReading,
        forecast30: GlucoseForecastPoint?,
        unit: GlucoseUnit
    ) -> String {
        let spokenVal = spokenNumberRu(mgdl: reading.glucoseMgdl, unit: unit)
        var text = "Сахар \(spokenVal), \(reading.trend.titleRu.lowercased())."
        if let f30 = forecast30 {
            let spokenFc = spokenNumberRu(mgdl: f30.valueMgdl, unit: unit)
            text += " Прогноз через 30 минут: \(spokenFc)."
        }
        return text
    }

    private static func spokenNumberRu(mgdl: Double, unit: GlucoseUnit) -> String {
        switch unit {
        case .mmolL:
            let mmol = mgdl / GlucoseUnit.mgdlPerMmol
            let formatted = String(format: "%.1f", mmol)
            return formatted.replacingOccurrences(of: ".", with: " и ")
        case .mgdL:
            return String(format: "%.0f", mgdl.rounded())
        }
    }

    private func speakText(_ text: String, interrupt: Bool) {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers, .duckOthers])
            try session.setActive(true)
        } catch {
            // Best-effort audio session activation
        }
        if interrupt && synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "ru-RU")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.96
        synthesizer.speak(utterance)
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, !self.synthesizer.isSpeaking else { return }
            self.onSpeechFinished?()
        }
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, !self.synthesizer.isSpeaking else { return }
            self.onSpeechFinished?()
        }
    }
}
