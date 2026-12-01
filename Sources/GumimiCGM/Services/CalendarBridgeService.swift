import Foundation
import Combine
import EventKit
import SibionicsKit

/// Mirrors live glucose, trend, +30m forecast, and IOB/COB into a dedicated EventKit calendar
/// ("Сахар GumimiCGM") so Apple Watch complications, Lock Screen widgets, and CarPlay display
/// live CGM values even under free 7-day Personal Team signing (zero paid WidgetKit/WatchKit targets).
@MainActor
public final class CalendarBridgeService: ObservableObject {
    public static let calendarTitle = "Сахар GumimiCGM"
    private static let statusTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
    private let eventStore = EKEventStore()
    private var lastPublishedAt: Date?

    @Published public private(set) var lastStatusRu: String = "Выключено"

    public init() {}

    public func requestAccess() async -> Bool {
        if #available(iOS 17.0, *) {
            do {
                let granted = try await eventStore.requestFullAccessToEvents()
                lastStatusRu = granted ? "Доступ к календарю выдан" : "Нет доступа к календарю"
                return granted
            } catch {
                lastStatusRu = "Ошибка доступа к календарю: \(error.localizedDescription)"
                return false
            }
        } else {
            let granted = await withCheckedContinuation { cont in
                eventStore.requestAccess(to: .event) { ok, _ in
                    cont.resume(returning: ok)
                }
            }
            lastStatusRu = granted ? "Доступ к календарю выдан" : "Нет доступа к календарю"
            return granted
        }
    }

    public var hasCalendarPermission: Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        if #available(iOS 17.0, *) {
            return status == .fullAccess || status == .authorized
        } else {
            return status == .authorized
        }
    }

    public func publishReading(
        _ reading: GlucoseReading,
        forecast30: GlucoseForecastPoint?,
        treatment: ActiveTreatmentSummary,
        hint: StateDoseHint?,
        unit: GlucoseUnit,
        sensor: SensorRecord?,
        force: Bool = false
    ) {
        guard hasCalendarPermission else {
            lastStatusRu = "Нужен доступ к Календарю в Настройках"
            return
        }
        let now = Date()
        if !force, let last = lastPublishedAt, now.timeIntervalSince(last) < 175.0 {
            return
        }
        guard let calendar = ensureCalendar() else {
            lastStatusRu = "Не найден источник календаря на iPhone"
            return
        }

        // Remove previous mirror events in [-24h, +4h] to keep calendar clean
        let clearFrom = now.addingTimeInterval(-24 * 3600)
        let clearTo = now.addingTimeInterval(4 * 3600)
        let predicate = eventStore.predicateForEvents(withStart: clearFrom, end: clearTo, calendars: [calendar])
        for oldEvent in eventStore.events(matching: predicate) {
            try? eventStore.remove(oldEvent, span: .thisEvent, commit: false)
        }

        let valText = unit.format(mgdl: reading.glucoseMgdl)
        let deltaText = unit.formatDelta(mgdlDelta: reading.rateMgdlPerMin * 5.0)
        var title = "\(valText) \(reading.trend.symbol) \(deltaText)"
        if let f30 = forecast30 {
            title += " (30м: \(unit.format(mgdl: f30.valueMgdl)))"
        }

        var notesLines: [String] = [
            "Единицы: \(unit.labelRu)",
            String(format: "IOB: %.1f Ед • COB: %.0f г", treatment.iobUnits, treatment.cobGrams)
        ]
        if let s = sensor {
            notesLines.append("Датчик: \(s.displayName) (Цикл #\(s.sessionEpoch + 1))")
        }
        if let h = hint {
            notesLines.append(h.formattedRu(unit: unit))
        }

        let event = EKEvent(eventStore: eventStore)
        event.calendar = calendar
        event.title = title
        event.location = forecast30.map { "30м: \(unit.format(mgdl: $0.valueMgdl)) \(unit.labelRu)" } ?? unit.labelRu
        event.startDate = now
        event.endDate = now.addingTimeInterval(30 * 60)
        event.notes = notesLines.joined(separator: "\n")

        do {
            try eventStore.save(event, span: .thisEvent, commit: true)
            lastPublishedAt = now
            lastStatusRu = "Обновлено в \(Self.statusTimeFormatter.string(from: now)): \(title)"
        } catch {
            eventStore.reset()
            lastStatusRu = "Ошибка записи события: \(error.localizedDescription)"
        }
    }

    public func clearMirrorEvents() {
        guard hasCalendarPermission, let calendar = ensureCalendar(createIfMissing: false) else { return }
        let now = Date()
        let pred = eventStore.predicateForEvents(
            withStart: now.addingTimeInterval(-7 * 86400),
            end: now.addingTimeInterval(2 * 86400),
            calendars: [calendar]
        )
        for ev in eventStore.events(matching: pred) {
            try? eventStore.remove(ev, span: .thisEvent, commit: false)
        }
        try? eventStore.commit()
        lastStatusRu = "Очищено"
    }

    private func ensureCalendar(createIfMissing: Bool = true) -> EKCalendar? {
        if let existing = eventStore.calendars(for: .event).first(where: { $0.title == Self.calendarTitle && $0.allowsContentModifications }) {
            return existing
        }
        guard createIfMissing else { return nil }
        let cal = EKCalendar(for: .event, eventStore: eventStore)
        cal.title = Self.calendarTitle

        if let def = eventStore.defaultCalendarForNewEvents, def.allowsContentModifications, let defSource = def.source {
            cal.source = defSource
        } else if let writableSource = eventStore.sources.first(where: { $0.sourceType == .local || $0.sourceType == .calDAV }) {
            cal.source = writableSource
        } else {
            return nil
        }

        do {
            try eventStore.saveCalendar(cal, commit: true)
            return cal
        } catch {
            eventStore.reset()
            return nil
        }
    }
}
