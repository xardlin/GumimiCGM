import Foundation
import Combine
@preconcurrency import UserNotifications
import AVFoundation
import SibionicsKit

@MainActor
public final class NotificationAndAudioAlarmManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate, AVAudioPlayerDelegate {
    private static let signalLossIdentifier = "gumimi.alarm.signal_loss"
    private static let signalRestoredIdentifier = "gumimi.alarm.signal_restored"
    private static let appTerminatedIdentifier = "gumimi.alarm.app_terminated"
    private static let sideloadDay5Identifier = "gumimi.sideload.day5"
    private static let sideloadDay6Identifier = "gumimi.sideload.day6"

    public static let alarmCategoryId = "GUMIMI_ALARM"
    public static let actionSnoozeId = "ACTION_SNOOZE_30M"
    public static let actionCarbs15gId = "ACTION_CARBS_15G"

    @Published public private(set) var keepAliveStatusRu: String = "Выключено"
    @Published public private(set) var isKeepAlivePlaying: Bool = false

    public var onDiagnosticLog: (@MainActor (String) -> Void)?

    private var audioPlayer: AVAudioPlayer?
    private var keepAlivePlayer: AVAudioPlayer?
    private var keepAliveEnabled = false
    private var isAudioInterrupted = false
    private var keepAliveHealthTimer: DispatchSourceTimer?
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var mediaResetObserver: NSObjectProtocol?

    public var onSnoozeAction: (@MainActor () async -> Void)?
    public var onQuickCarbsAction: (@MainActor () async -> Void)?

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
            if rawType == AVAudioSession.InterruptionType.began.rawValue {
                Task { @MainActor [weak self] in
                    guard let self, self.keepAliveEnabled else { return }
                    self.isAudioInterrupted = true
                    self.isKeepAlivePlaying = false
                    self.onDiagnosticLog?("AVAudioSession interruption began")
                }
                return
            }
            guard rawType == AVAudioSession.InterruptionType.ended.rawValue else { return }
            Task { @MainActor [weak self] in
                guard let self, self.keepAliveEnabled else { return }
                self.isAudioInterrupted = false
                self.onDiagnosticLog?("AVAudioSession interruption ended -> resuming keep-alive")
                self.ensureKeepAliveRunning()
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                self.ensureKeepAliveRunning()
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                self.ensureKeepAliveRunning()
            }
        }

        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.keepAliveEnabled else { return }
                let wasPlaying = self.keepAlivePlayer?.isPlaying == true
                self.ensureKeepAliveRunning()
                if !wasPlaying {
                    self.onDiagnosticLog?("AVAudioSession route change -> keep-alive restarted")
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self.ensureKeepAliveRunning()
            }
        }

        mediaResetObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.keepAlivePlayer = nil
                self.isKeepAlivePlaying = false
                if self.keepAliveEnabled {
                    self.onDiagnosticLog?("AVAudioSession mediaServicesWereReset -> rebuilding keep-alive")
                    self.ensureKeepAliveRunning()
                }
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
        restoreOrDeactivateAudioSession()
    }

    public func restoreOrDeactivateAudioSession() {
        if keepAliveEnabled {
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                try session.setActive(true)
            } catch {}
            ensureKeepAliveRunning()
        } else if audioPlayer?.isPlaying != true {
            // Release playback session completely so iOS sessionkitd allows background Live Activity updates.
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        }
    }

    public func setBackgroundKeepAlive(enabled: Bool) {
        let changed = (keepAliveEnabled != enabled)
        keepAliveEnabled = enabled
        if enabled {
            isAudioInterrupted = false
            startKeepAliveIfNeeded()
            startKeepAliveHealthTimer()
        } else {
            isAudioInterrupted = false
            stopKeepAliveHealthTimer()
            keepAlivePlayer?.stop()
            keepAlivePlayer = nil
            isKeepAlivePlaying = false
            keepAliveStatusRu = "Нативный Bluetooth (экономичный режим)"
            if changed && audioPlayer?.isPlaying != true {
                try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
            }
        }
    }

    public func ensureKeepAliveRunning() {
        guard keepAliveEnabled else {
            isKeepAlivePlaying = false
            return
        }
        guard !isAudioInterrupted else { return }
        startKeepAliveHealthTimer()
        if keepAlivePlayer?.isPlaying != true {
            startKeepAliveIfNeeded()
        } else {
            isKeepAlivePlaying = true
            keepAliveStatusRu = "Активен (тихий аудио-поток)"
        }
    }

    private func startKeepAliveHealthTimer() {
        guard keepAliveHealthTimer == nil, keepAliveEnabled else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 5.0, repeating: 5.0, leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated {
                guard self.keepAliveEnabled, !self.isAudioInterrupted else { return }
                if self.keepAlivePlayer?.isPlaying != true {
                    let wasPlaying = self.isKeepAlivePlaying
                    self.startKeepAliveIfNeeded()
                    if !wasPlaying && self.isKeepAlivePlaying {
                        self.onDiagnosticLog?("KeepAlive audio restarted by 5s health check")
                    }
                } else {
                    self.isKeepAlivePlaying = true
                }
            }
        }
        keepAliveHealthTimer = timer
        timer.resume()
    }

    private func stopKeepAliveHealthTimer() {
        keepAliveHealthTimer?.cancel()
        keepAliveHealthTimer = nil
    }

    private func startKeepAliveIfNeeded() {
        guard keepAliveEnabled else {
            isKeepAlivePlaying = false
            return
        }
        if keepAlivePlayer?.isPlaying == true {
            isKeepAlivePlaying = true
            keepAliveStatusRu = "Активен (тихий аудио-поток)"
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            let player: AVAudioPlayer
            if let existing = keepAlivePlayer {
                player = existing
                player.currentTime = 0
            } else {
                player = try AVAudioPlayer(data: Self.makeSilentWavData(), fileTypeHint: AVFileType.wav.rawValue)
                player.numberOfLoops = -1
                player.volume = 1.0
                player.prepareToPlay()
                keepAlivePlayer = player
            }
            let started = player.play()
            isKeepAlivePlaying = started && player.isPlaying
            keepAliveStatusRu = isKeepAlivePlaying ? "Активен (тихий аудио-поток)" : "Не удалось запустить аудио-поток"
        } catch {
            isKeepAlivePlaying = false
            keepAliveStatusRu = "Ошибка аудио-сессии: \(error.localizedDescription)"
            onDiagnosticLog?("KeepAlive audio error: \(error.localizedDescription)")
        }
    }

    private static func makeSilentWavData() -> Data {
        let sampleRate: UInt32 = 8000
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let numSamples: UInt32 = sampleRate // 1 second of -84 dBFS inaudible dither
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
        // Continuous ±2 LSB alternating dither (~ -84 dBFS, completely inaudible below hardware DAC noise floor)
        var pcm = Data(count: Int(dataSize))
        pcm.withUnsafeMutableBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for i in stride(from: 0, to: samples.count, by: 4) {
                samples[i] = (i % 8 == 0) ? 2 : -2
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

    /// Schedules an immediate local notification when the app is terminated while monitoring is active,
    /// mirroring Dexcom/Libre/xDrip4iOS so the user notices right away instead of discovering a 2-hour gap.
    /// Runs optional `onInFlight` work (e.g. SQLite WAL checkpoint) while the XPC request is in flight.
    public func scheduleAppTerminatedAlertSync(silent: Bool = false, onInFlight: (() -> Void)? = nil) {
        let content = UNMutableNotificationContent()
        content.title = "Мониторинг GumimiCGM остановлен"
        content.body = "Приложение GumimiCGM было закрыто. Откройте его, чтобы продолжить получать сахар с датчика и обновлять экран блокировки."
        content.sound = silent ? nil : UNNotificationSound(named: UNNotificationSoundName(rawValue: AlarmKind.signalLoss.soundFileName))
        if #available(iOS 15.0, *) {
            content.interruptionLevel = silent ? .active : .timeSensitive
        }
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 2.0, repeats: false)
        let req = UNNotificationRequest(identifier: Self.appTerminatedIdentifier, content: content, trigger: trigger)
        Self.enqueueNotificationSync(req, onInFlight: onInFlight)
    }

    nonisolated private static func enqueueNotificationSync(
        _ request: UNNotificationRequest,
        onInFlight: (() -> Void)?
    ) {
        let sema = DispatchSemaphore(value: 0)
        UNUserNotificationCenter.current().add(request) { @Sendable _ in
            sema.signal()
        }
        onInFlight?()
        _ = sema.wait(timeout: .now() + 0.35)
    }

    public func clearAppTerminatedAlert() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.appTerminatedIdentifier])
        center.removeDeliveredNotifications(withIdentifiers: [Self.appTerminatedIdentifier])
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
            player.delegate = self
            player.numberOfLoops = loops
            player.volume = 1.0
            player.prepareToPlay()
            player.play()
            audioPlayer = player
        } catch {
            // Audio fallback handled by UNNotificationSound
        }
    }

    nonisolated public func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        MainActor.assumeIsolated {
            if self.audioPlayer === player {
                self.audioPlayer = nil
            }
            self.restoreOrDeactivateAudioSession()
        }
    }

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        if notification.request.identifier == Self.appTerminatedIdentifier {
            completionHandler([])
            return
        }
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
                await self?.onSnoozeAction?()
            } else if actionId == Self.actionCarbs15gId {
                await self?.onQuickCarbsAction?()
            }
            completionHandler()
        }
    }
}
