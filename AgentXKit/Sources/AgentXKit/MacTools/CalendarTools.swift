import EventKit
import Foundation

/// Calendar and Reminders through EventKit. macOS asks once for each, on first use.
actor CalendarService {
    static let shared = CalendarService()
    private let store = EKEventStore()

    struct UpcomingEvent: Sendable {
        var id: String
        var title: String
        var start: Date
        var location: String?
        var attendees: [String]
    }

    /// Timed events starting between `from` and `to`, for automation triggers. Never asks
    /// for access: without full Calendar access there are none.
    func upcomingTimedEvents(from: Date, to: Date) -> [UpcomingEvent] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: nil)
        return store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.startDate >= from && $0.status != .canceled }
            .map { event in
                UpcomingEvent(id: event.eventIdentifier ?? event.calendarItemIdentifier,
                              title: event.title ?? "Untitled event",
                              start: event.startDate,
                              location: event.location,
                              attendees: (event.attendees ?? []).compactMap { $0.name ?? $0.url.absoluteString.replacingOccurrences(of: "mailto:", with: "") })
            }
    }

    private func ensureAccess(to type: EKEntityType) async throws {
        let name = type == .event ? "Calendars" : "Reminders"
        switch EKEventStore.authorizationStatus(for: type) {
        case .fullAccess:
            return
        case .notDetermined:
            let granted: Bool = try await withCheckedThrowingContinuation { cont in
                let done: @Sendable (Bool, (any Error)?) -> Void = { granted, error in
                    if let error { cont.resume(throwing: error) } else { cont.resume(returning: granted) }
                }
                if type == .event { store.requestFullAccessToEvents(completion: done) }
                else { store.requestFullAccessToReminders(completion: done) }
            }
            if !granted { throw ToolError("You didn't allow access to \(name). Turn it on in System Settings › Privacy & Security › \(name) › AgentX.") }
        default:
            throw ToolError("AgentX doesn't have full access to \(name). Turn it on in System Settings › Privacy & Security › \(name) › AgentX.")
        }
    }

    static func access(to type: EKEntityType) -> CalendarAccess {
        switch EKEventStore.authorizationStatus(for: type) {
        case .fullAccess: .granted
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    /// Everything in that time; nothing without full access.
    func events(from: Date, to: Date) -> [EKEvent] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        return store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: nil))
    }

    func requestCalendarAccess() async { _ = try? await ensureAccess(to: .event) }

    /// Ask macOS for Calendar and Reminders access (only shows prompts not answered before).
    func requestAccess() async {
        for type in [EKEntityType.event, .reminder] where Self.access(to: type) == .notDetermined {
            _ = try? await ensureAccess(to: type)
        }
    }

    /// Events and open reminders between `start` and `end`. When the range
    /// starts today or earlier, overdue reminders are included too: macOS
    /// Calendar shows scheduled reminders, so "what's on my calendar" means both.
    /// With `prompt` false (the dashboard), it never shows a permission prompt.
    func agenda(from start: Date, to end: Date, matching text: String? = nil, calendar: String? = nil, prompt: Bool) async throws -> Agenda {
        var agenda = Agenda(start: start, end: end)
        let now = Date()

        if prompt { try await ensureAccess(to: .event) }
        agenda.eventsAccess = Self.access(to: .event)
        if agenda.eventsAccess == .granted {
            let calendars = try calendar.map { [try findCalendar(named: $0, for: .event)] }
            var events = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: calendars))
                .sorted { $0.startDate < $1.startDate }
            if let text, !text.isEmpty {
                events = events.filter { ($0.title ?? "").localizedCaseInsensitiveContains(text) || ($0.location ?? "").localizedCaseInsensitiveContains(text) || ($0.notes ?? "").localizedCaseInsensitiveContains(text) }
            }
            agenda.events = events.map { e in
                Agenda.Event(id: e.calendarItemIdentifier + "\(e.startDate.timeIntervalSince1970)", title: e.title ?? "(no title)",
                             start: e.startDate, end: e.endDate, isAllDay: e.isAllDay, calendar: e.calendar.title,
                             color: Self.rgb(e.calendar.cgColor), location: e.location, notes: e.notes)
            }
        }

        // Reminders are a bonus here: if access is missing, say so instead of failing.
        if prompt, Self.access(to: .reminder) == .notDetermined { _ = try? await ensureAccess(to: .reminder) }
        agenda.remindersAccess = Self.access(to: .reminder)
        // Asked about one calendar: only a Reminders list of the same name counts.
        let lists: [EKCalendar]? = calendar.flatMap { name in try? [findCalendar(named: name, for: .reminder)] }
        if agenda.remindersAccess == .granted, calendar == nil || lists != nil {
            let predicate = store.predicateForIncompleteReminders(withDueDateStarting: start <= now ? nil : start, ending: end, calendars: lists)
            let found: [Agenda.Reminder] = await withCheckedContinuation { cont in
                store.fetchReminders(matching: predicate) { reminders in
                    cont.resume(returning: (reminders ?? []).compactMap { r in
                        guard let due = Agenda.dueDate(r.dueDateComponents) else { return nil }
                        return Agenda.Reminder(id: r.calendarItemIdentifier, title: r.title ?? "(no title)", due: due.date,
                                               hasTime: due.hasTime, list: r.calendar.title, color: Self.rgb(r.calendar.cgColor),
                                               isOverdue: Agenda.isOverdue(due.date, today: now), notes: r.notes)
                    })
                }
            }
            var reminders = found.filter { ($0.due ?? .distantPast) < end }.sorted { ($0.due ?? .distantPast) < ($1.due ?? .distantPast) }
            if let text, !text.isEmpty { reminders = reminders.filter { $0.title.localizedCaseInsensitiveContains(text) } }
            agenda.reminders = reminders
        }
        return agenda
    }

    static func rgb(_ color: CGColor?) -> Agenda.RGB? {
        guard let c = color?.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
              let comps = c.components, comps.count >= 3 else { return nil }
        return Agenda.RGB(red: Double(comps[0]), green: Double(comps[1]), blue: Double(comps[2]))
    }

    func createEvent(title: String, start: Date, end: Date, location: String?, notes: String?, calendar: String?) async throws -> String {
        try await ensureAccess(to: .event)
        let event = EKEvent(eventStore: store)
        event.title = title
        event.startDate = start
        event.endDate = end
        event.location = location
        event.notes = notes
        event.calendar = try calendar.map { try findCalendar(named: $0, for: .event) } ?? store.defaultCalendarForNewEvents
        guard event.calendar != nil else { throw ToolError("There's no default calendar to add events to.") }
        try store.save(event, span: .thisEvent, commit: true)
        lastAdded = event.calendarItemIdentifier
        return "Added \"\(title)\" on \(ToolDates.describe(start))–\(ToolDates.time(end)) to \(event.calendar.title)."
    }

    func reminders(list: String?, includeCompleted: Bool) async throws -> String {
        try await ensureAccess(to: .reminder)
        let calendars = try list.map { [try findCalendar(named: $0, for: .reminder)] }
        let predicate = includeCompleted
            ? store.predicateForReminders(in: calendars)
            : store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: calendars)
        let lines: [String] = await withCheckedContinuation { cont in
            store.fetchReminders(matching: predicate) { reminders in
                let sorted = (reminders ?? []).sorted {
                    (Agenda.dueDate($0.dueDateComponents)?.date ?? .distantFuture) < (Agenda.dueDate($1.dueDateComponents)?.date ?? .distantFuture)
                }
                cont.resume(returning: sorted.prefix(80).map { r in
                    var line = "• \(r.isCompleted ? "[done] " : "")\(r.title ?? "(no title)") [\(r.calendar.title)]"
                    if let due = Agenda.dueDate(r.dueDateComponents) {
                        line += " due " + (due.hasTime ? ToolDates.describe(due.date) : ToolDates.describe(due.date, allDay: true))
                    }
                    return line
                })
            }
        }
        return lines.isEmpty ? "No reminders\(list.map { " in \($0)" } ?? "")." : lines.joined(separator: "\n")
    }

    func createReminder(title: String, due: Date?, list: String?, notes: String?) async throws -> String {
        try await ensureAccess(to: .reminder)
        let reminder = EKReminder(eventStore: store)
        reminder.title = title
        reminder.notes = notes
        reminder.calendar = try list.map { try findCalendar(named: $0, for: .reminder) } ?? store.defaultCalendarForNewReminders()
        guard reminder.calendar != nil else { throw ToolError("There's no default Reminders list.") }
        if let due {
            reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: due)
            reminder.addAlarm(EKAlarm(absoluteDate: due))
        }
        try store.save(reminder, commit: true)
        lastAdded = reminder.calendarItemIdentifier
        return "Added reminder \"\(title)\"\(due.map { " for \(ToolDates.describe($0))" } ?? "") to \(reminder.calendar.title)."
    }

    /// The event or reminder added last, so what the launcher just added can be taken back.
    private(set) var lastAdded: String?

    /// Take back an event or reminder that was just added (the launcher's Undo).
    func remove(_ id: String) async throws -> String {
        guard let item = store.calendarItem(withIdentifier: id) else { throw ToolError("It's already gone.") }
        if let event = item as? EKEvent {
            try store.remove(event, span: .thisEvent, commit: true)
        } else if let reminder = item as? EKReminder {
            try store.remove(reminder, commit: true)
        }
        if lastAdded == id { lastAdded = nil }
        return "Removed “\(item.title ?? "it")”."
    }

    /// Tick a reminder off (or back on) by its id. Used by the Today card,
    /// where you click it yourself, so it doesn't go through Claude.
    func setCompleted(_ id: String, _ completed: Bool) async throws {
        try await ensureAccess(to: .reminder)
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
            throw ToolError("That reminder doesn't exist any more.")
        }
        reminder.isCompleted = completed
        try store.save(reminder, commit: true)
    }

    func completeReminder(title: String) async throws -> String {
        try await ensureAccess(to: .reminder)
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        let ids: [String] = await withCheckedContinuation { cont in
            store.fetchReminders(matching: predicate) { reminders in
                cont.resume(returning: (reminders ?? []).filter { ($0.title ?? "").localizedCaseInsensitiveContains(title) }.map(\.calendarItemIdentifier))
            }
        }
        guard ids.count == 1, let reminder = store.calendarItem(withIdentifier: ids[0]) as? EKReminder else {
            throw ToolError(ids.isEmpty ? "No open reminder matches \"\(title)\"." : "\(ids.count) open reminders match \"\(title)\". Use a more specific title.")
        }
        reminder.isCompleted = true
        try store.save(reminder, commit: true)
        return "Marked \"\(reminder.title ?? title)\" as done."
    }

    private func findCalendar(named name: String, for type: EKEntityType) throws -> EKCalendar {
        let all = store.calendars(for: type)
        if let match = all.first(where: { $0.title.caseInsensitiveCompare(name) == .orderedSame }) { return match }
        throw ToolError("No \(type == .event ? "calendar" : "Reminders list") named \"\(name)\". Available: \(all.map(\.title).joined(separator: ", ")).")
    }
}

enum CalendarTools {
    static var all: [MacTool] {[
        MacTool("calendar_events", area: "Calendar", summary: "List events and reminders due", risk: .read,
                description: "List Calendar events and the open reminders due in a time range (local time), like the Calendar app shows them. Defaults to today, and then also lists overdue reminders. Use for questions like \"what's on my calendar\", \"what do I have today\" or \"what's my day like\".",
                parameters: [
                    .init("start", .string, "Range start, local ISO 8601 (e.g. 2026-11-16T00:00). Defaults to the start of today.", required: false),
                    .init("end", .string, "Range end, local ISO 8601. Defaults to the end of the start day.", required: false),
                    .init("search", .string, "Only events whose title, location or notes contain this text.", required: false),
                    .init("calendar", .string, "Only this calendar (by name).", required: false),
                ], untrustedSource: "calendar events (invites can come from anyone)") { args in
            let start = try args.optionalDate("start") ?? Calendar.current.startOfDay(for: Date())
            let end = try args.optionalDate("end") ?? Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: start))!
            guard end > start else { throw ToolError("The end must be after the start.") }
            return try await CalendarService.shared.agenda(from: start, to: end, matching: args.optionalString("search"),
                                                           calendar: args.optionalString("calendar"), prompt: true).text
        },
        MacTool("calendar_create_event", area: "Calendar", summary: "Create an event", risk: .create,
                description: "Create a Calendar event. Give start and either end or durationMinutes (default 60).",
                parameters: [
                    .init("title", .string, "Event title."),
                    .init("start", .string, "Start, local ISO 8601 (e.g. 2026-11-17T15:00)."),
                    .init("end", .string, "End, local ISO 8601.", required: false),
                    .init("durationMinutes", .integer, "Length in minutes if no end is given.", required: false),
                    .init("location", .string, "Location.", required: false),
                    .init("notes", .string, "Notes.", required: false),
                    .init("calendar", .string, "Calendar name. Defaults to your default calendar.", required: false),
                ]) { args in
            let start = try args.date("start")
            let end = try args.optionalDate("end") ?? start.addingTimeInterval(TimeInterval(args.int("durationMinutes", default: 60) * 60))
            guard end > start else { throw ToolError("The end must be after the start.") }
            return try await CalendarService.shared.createEvent(title: args.string("title"), start: start, end: end,
                                                                 location: args.optionalString("location"), notes: args.optionalString("notes"),
                                                                 calendar: args.optionalString("calendar"))
        },
        MacTool("reminders_list", area: "Reminders", summary: "List reminders", risk: .read,
                description: "List open reminders (or all, including completed), sorted by due date. For what's due today, calendar_events already includes reminders.",
                parameters: [
                    .init("list", .string, "Only this Reminders list (by name).", required: false),
                    .init("includeCompleted", .boolean, "Include completed reminders.", required: false),
                ]) { args in
            try await CalendarService.shared.reminders(list: args.optionalString("list"), includeCompleted: args.bool("includeCompleted", default: false))
        },
        MacTool("reminders_create", area: "Reminders", summary: "Create a reminder", risk: .create,
                description: "Create a reminder, optionally with a due date and time (an alert fires then).",
                parameters: [
                    .init("title", .string, "What to be reminded of."),
                    .init("due", .string, "Due date/time, local ISO 8601.", required: false),
                    .init("list", .string, "Reminders list name. Defaults to your default list.", required: false),
                    .init("notes", .string, "Notes.", required: false),
                ]) { args in
            try await CalendarService.shared.createReminder(title: args.string("title"), due: args.optionalDate("due"),
                                                             list: args.optionalString("list"), notes: args.optionalString("notes"))
        },
        MacTool("reminders_complete", area: "Reminders", summary: "Mark a reminder done", risk: .ask,
                description: "Mark one open reminder as completed, found by (part of) its title.",
                parameters: [.init("title", .string, "Title of the reminder, or a unique part of it.")]) { args in
            try await CalendarService.shared.completeReminder(title: args.string("title"))
        },
    ]}
}
