import EventKit
import Foundation

/// Promemoria e Calendario dell'iPhone.
enum Agenda {
    private static let store = EKEventStore()
    private static let remindersInfo = "NSRemindersFullAccessUsageDescription"
    private static let calendarInfo = "NSCalendarsFullAccessUsageDescription"

    private static func isDeclared(_ key: String) -> Bool {
        Bundle.main.object(forInfoDictionaryKey: key) != nil
    }

    /// Chiede i permessi mentre l'app è sullo schermo: a iPhone bloccato la richiesta non compare.
    static func requestAccess() async {
        _ = await canUseReminders()
        _ = await canUseCalendar()
    }

    private static func canUseReminders() async -> Bool {
        guard isDeclared(remindersInfo) else { return false }
        return (try? await store.requestFullAccessToReminders()) == true
    }

    private static func canUseCalendar() async -> Bool {
        guard isDeclared(calendarInfo) else { return false }
        return (try? await store.requestFullAccessToEvents()) == true
    }

    static func addReminder(title: String, when: String) async throws -> String {
        guard await canUseReminders() else {
            throw AppError("Occhio non ha il permesso per i Promemoria. Si attiva nelle Impostazioni dell'iPhone, alla voce Occhio.")
        }
        guard let list = store.defaultCalendarForNewReminders() else {
            throw AppError("Sull'iPhone non c'è un elenco di promemoria.")
        }
        let reminder = EKReminder(eventStore: store)
        reminder.title = title
        reminder.calendar = list
        var note = "senza scadenza"
        if !when.isEmpty {
            guard let due = parse(when) else { throw AppError("Data non valida: \(when).") }
            var units: Set<Calendar.Component> = [.year, .month, .day]
            if due.hasTime {
                units.formUnion([.hour, .minute])
                reminder.addAlarm(EKAlarm(absoluteDate: due.date))
            }
            reminder.dueDateComponents = Calendar.current.dateComponents(units, from: due.date)
            note = "per " + describe(due.date, withTime: due.hasTime)
        }
        try store.save(reminder, commit: true)
        return "Promemoria «\(title)» creato \(note)."
    }

    static func addEvent(title: String, start: String, end: String) async throws -> String {
        guard await canUseCalendar() else {
            throw AppError("Occhio non ha il permesso per il Calendario. Si attiva nelle Impostazioni dell'iPhone, alla voce Occhio.")
        }
        guard let begin = parse(start) else { throw AppError("Data di inizio non valida: \(start).") }
        guard let calendar = store.defaultCalendarForNewEvents else {
            throw AppError("Sull'iPhone non c'è un calendario su cui scrivere.")
        }
        let event = EKEvent(eventStore: store)
        event.title = title
        event.calendar = calendar
        event.startDate = begin.date
        if begin.hasTime {
            let finish = parse(end)?.date ?? begin.date.addingTimeInterval(3600)
            event.endDate = finish > begin.date ? finish : begin.date.addingTimeInterval(3600)
        } else {
            event.isAllDay = true
            event.endDate = begin.date
        }
        try store.save(event, span: .thisEvent)
        return "Evento «\(title)» aggiunto al calendario per \(describe(begin.date, withTime: begin.hasTime))."
    }

    /// Eventi e promemoria da adesso ai prossimi giorni.
    static func read(days: Int) async throws -> String {
        let now = Date()
        let end = Calendar.current.date(byAdding: .day, value: min(max(days, 1), 14), to: now) ?? now
        var lines: [String] = []

        if await canUseCalendar() {
            let start = Calendar.current.startOfDay(for: now)
            let events = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
            lines.append(events.isEmpty ? "Nessun evento in calendario." : "Eventi:")
            for event in events.prefix(25) {
                lines.append("- \(describe(event.startDate, withTime: !event.isAllDay)): \(event.title ?? "senza titolo")")
            }
        } else {
            lines.append("Calendario non accessibile: manca il permesso.")
        }

        if await canUseReminders() {
            let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: end, calendars: nil)
            let reminders: [String] = await withCheckedContinuation { continuation in
                store.fetchReminders(matching: predicate) { found in
                    let items = (found ?? []).prefix(25).map { reminder -> String in
                        let due = reminder.dueDateComponents.flatMap { Calendar.current.date(from: $0) }
                        let hasTime = reminder.dueDateComponents?.hour != nil
                        let when = due.map { Agenda.describe($0, withTime: hasTime) + ": " } ?? ""
                        return "- \(when)\(reminder.title ?? "senza titolo")"
                    }
                    continuation.resume(returning: Array(items))
                }
            }
            lines.append(reminders.isEmpty ? "Nessun promemoria da fare." : "Promemoria da fare:")
            lines.append(contentsOf: reminders)
        } else {
            lines.append("Promemoria non accessibili: manca il permesso.")
        }
        return lines.joined(separator: "\n")
    }

    /// Accetta "2026-12-29T09:00" oppure solo la data "2026-12-29".
    private static func parse(_ text: String) -> (date: Date, hasTime: Bool)? {
        let clean = text.trimmed.replacingOccurrences(of: " ", with: "T")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: clean) { return (date, true) }
        }
        formatter.dateFormat = "yyyy-MM-dd"
        if let date = formatter.date(from: clean) { return (date, false) }
        return nil
    }

    private static func describe(_ date: Date, withTime: Bool) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "it_IT")
        formatter.dateFormat = withTime ? "EEEE d MMMM 'alle' HH:mm" : "EEEE d MMMM"
        return formatter.string(from: date)
    }
}
