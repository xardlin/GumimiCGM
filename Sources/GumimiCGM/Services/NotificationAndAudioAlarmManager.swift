import Foundation
import Combine
@preconcurrency import UserNotifications
import AVFoundation
import SibionicsKit

@MainActor
public final class NotificationAndAudioAlarmManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    private static let signalLossIdentifier = "gumimi.alarm.signal_loss"
    private static let signalRestoredIdentifier = "gumimi.alarm.signal_restored"
    private static let sideloadDay5Identifier = "gumimi.sideload.day5"
    private static let sideloadDay6Identifier = "gumimi.sideload.day6"

    public static let alarmCategoryId = "GUMIMI_ALARM"
    public static let actionSnoozeId = "ACTION_SNOOZE_30M"
    public static let actionCarbs15gId = "ACTION_CARBS_15G"

    @Published public private(set) var keepAliveStatusRu: String = "Выключено"

    private var audioPlayer: AVAudioPlayer?
    private var keepAlivePlayer: AVAudioPlayer?
    private var keepAliveEnabled = false
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var mediaResetObserver: NSObjectProtocol?

    public var onSnoozeAction: (@MainActor () -> Void)?
    public var onQuickCarbsAction: (@MainActor () -> Void)?

    public override init() {
        super.init()
        let center = UNUserNotificationCenter.current()
        center.delegate = self

        let snoozeAction = UNNotificationAction(
            identifier: Self.actionSnoozeId,
            title: "Тише на 30 мин",
            options: []
        )
        let carbsAction = UNNotificationAction(
            identifier: Self.actionCarbs15gId,
            title: "+15 г быстрых углеводов",
            options: []
        )
        let category = UNNotificationCategory(
            identifier: Self.alarmCategoryId,
            actions: [snoozeAction, carbsAction],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([category])

        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let rawType = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) ?? 0
            guard rawType == AVAudioSession.InterruptionType.ended.rawValue else { return }
            Task { @MainActor [weak self] in
                self?.ensureKeepAliveRunning()
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                self?.ensureKeepAliveRunning()
            }
        }

        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.ensureKeepAliveRunning()
            }
        }

        mediaResetObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.keepAlivePlayer = nil
                self?.ensureKeepAliveRunning()
            }
        }
    }

    public func requestPermissions() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    public func fireAlarm(_ alarm: TriggeredAlarm, backgroundAudioOverride: Bool, playAudio: Bool = true) {
        let content = UNMutableNotificationContent()
        content.title = alarm.kind.titleRu
        content.body = alarm.messageRu
        content.categoryIdentifier = Self.alarmCategoryId
        content.sound = playAudio ? UNNotificationSound(named: UNNotificationSoundName(rawValue: alarm.kind.soundFileName)) : nil
        if #available(iOS 15.0, *) {
            content.interruptionLevel = alarm.kind.isUrgent ? .timeSensitive : .active
        }

        let req = UNNotificationRequest(
            identifier: "gumimi.alarm.\(alarm.kind.rawValue)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req)

        if playAudio && backgroundAudioOverride && alarm.kind.isUrgent {
            playSoundFile(named: alarm.kind.soundFileName, loops: 0)
        }
    }

    public func fireSignalRestoredNotification(messageRu: String, playAudio: Bool = true) {
        let content = UNMutableNotificationContent()
        content.title = AlarmKind.signalRestored.titleRu
        content.body = messageRu
        content.sound = playAudio ? UNNotificationSound(named: UNNotificationSoundName(rawValue: AlarmKind.signalRestored.soundFileName)) : nil
        if #available(iOS 15.0, *) {
            content.interruptionLevel = .active
        }
        let req = UNNotificationRequest(
            identifier: Self.signalRestoredIdentifier,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req)
    }

    public func testAlarmSound(urgent: Bool = true) {
        let name = urgent ? "alarm_urgent.wav" : "alarm_high.wav"
        playSoundFile(named: name, loops: 0)
    }

    public func stopAudio() {
        audioPlayer?.stop()
        audioPlayer = nil
    }

    public func setBackgroundKeepAlive(enabled: Bool) {
        keepAliveEnabled = enabled
        if enabled {
            startKeepAliveIfNeeded()
        } else {
            keepAlivePlayer?.stop()
            keepAlivePlayer = nil
            keepAliveStatusRu = "Выключено"
        }
    }

    public func ensureKeepAliveRunning() {
        guard keepAliveEnabled else { return }
        if keepAlivePlayer?.isPlaying != true {
            startKeepAliveIfNeeded()
        }
    }

    private func startKeepAliveIfNeeded() {
        guard keepAliveEnabled else { return }
        if keepAlivePlayer?.isPlaying == true {
            keepAliveStatusRu = "Активен (фон 24/7)"
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            let player = try AVAudioPlayer(data: Self.makeSilentWavData(), fileTypeHint: AVFileType.wav.rawValue)
            player.numberOfLoops = -1
            player.volume = 0.01
            player.prepareToPlay()
            let started = player.play()
            keepAlivePlayer = player
            keepAliveStatusRu = started ? "Активен (фон 24/7)" : "Не удалось запустить аудио-поток"
        } catch {
            keepAliveStatusRu = "Ошибка аудио-сессии: \(error.localizedDescription)"
        }
    }

    private static func makeSilentWavData() -> Data {
        let sampleRate: UInt32 = 8000
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let numSamples: UInt32 = sampleRate // 1 second of -90 dBFS inaudible dither
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataSize = numSamples * UInt32(blockAlign)
        let chunkSize = 36 + dataSize

        var d = Data()
        d.append(contentsOf: "RIFF".utf8)
        appendLE(&d, chunkSize)
        d.append(contentsOf: "WAVEfmt ".utf8)
        appendLE(&d, UInt32(16))
        appendLE(&d, UInt16(1))
        appendLE(&d, channels)
        appendLE(&d, sampleRate)
        appendLE(&d, byteRate)
        appendLE(&d, blockAlign)
        appendLE(&d, bitsPerSample)
        d.append(contentsOf: "data".utf8)
        appendLE(&d, dataSize)
        // Minimal 1-LSB alternating sample (~ -90 dBFS, completely inaudible, prevents iOS zero-energy audio suspension)
        var pcm = Data(count: Int(dataSize))
        pcm.withUnsafeMutableBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for i in stride(from: 0, to: samples.count, by: 64) {
                samples[i] = (i % 128 == 0) ? 1 : -1
            }
        }
        d.append(pcm)
        return d
    }

    private static func appendLE<T: FixedWidthInteger>(_ data: inout Data, _ value: T) {
        var v = value.littleEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }

    /// Reschedules the dead-man's switch Signal-Loss local notification so iOS fires it reliably even if the app is suspended in background.
    public func rescheduleSignalLossDeadManSwitch(enabled: Bool, timeoutMinutes: Int, silent: Bool = false) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.signalLossIdentifier])
        guard enabled else { return }

        let seconds = TimeInterval(max(timeoutMinutes, 5) * 60)
        let content = UNMutableNotificationContent()
        content.title = AlarmKind.signalLoss.titleRu
        content.body = "Нет новых показаний с датчика Sibionics уже \(timeoutMinutes) мин. Проверьте Bluetooth и близость телефона."
        content.sound = silent ? nil : UNNotificationSound(named: UNNotificationSoundName(rawValue: AlarmKind.signalLoss.soundFileName))
        if #available(iOS 15.0, *) {
            content.interruptionLevel = .timeSensitive
        }
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)
        let req = UNNotificationRequest(identifier: Self.signalLossIdentifier, content: content, trigger: trigger)
        center.add(req)
    }

    public func scheduleSideloadExpiryReminders(signedAtDate: Date) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.sideloadDay5Identifier, Self.sideloadDay6Identifier])

        let intervals: [(String, TimeInterval, String)] = [
            (Self.sideloadDay5Identifier, 5.5 * 86400, "Через 1,5 дня истечёт бесплатная 7-дневная подпись iOS. Откройте SideStore по Wi‑Fi или Sideloadly на ПК."),
            (Self.sideloadDay6Identifier, 6.5 * 86400, "Менее чем через 12 часов истечёт 7-дневная подпись GumimiCGM! Продлите приложение прямо сейчас, чтобы не потерять мониторинг.")
        ]
        for (id, offset, body) in intervals {
            let fireDate = signedAtDate.addingTimeInterval(offset)
            let remaining = fireDate.timeIntervalSinceNow
            guard remaining > 60 else { continue }
            let content = UNMutableNotificationContent()
            content.title = AlarmKind.sideloadExpiring.titleRu
            content.body = body
            content.sound = UNNotificationSound(named: UNNotificationSoundName(rawValue: AlarmKind.sideloadExpiring.soundFileName))
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: remaining, repeats: false)
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        }
    }

    private func playSoundFile(named fileName: String, loops: Int) {
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        guard let url = Bundle.main.url(forResource: base, withExtension: ext)
            ?? Bundle.main.url(forResource: base, withExtension: ext, subdirectory: "Sounds") else {
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, options: [.mixWithOthers, .duckOthers])
            try session.setActive(true)
            let player = try AVAudioPlayer(contentsOf: url)
            player.numberOfLoops = loops
            player.volume = 1.0
            player.prepareToPlay()
            player.play()
            audioPlayer = player
        } catch {
            // Audio fallback handled by UNNotificationSound
        }
    }

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let actionId = response.actionIdentifier
        Task { @MainActor [weak self] in
            if actionId == Self.actionSnoozeId {
                self?.onSnoozeAction?()
            } else if actionId == Self.actionCarbs15gId {
                self?.onQuickCarbsAction?()
            }
            completionHandler()
        }
    }
}
