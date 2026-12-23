import Foundation
#if canImport(EventKit)
import EventKit
#endif

public actor EventKitManager {
    #if canImport(EventKit)
    private let store = EKEventStore()
    #endif

    public init() {}

    public func authorizationStates() -> (calendar: DeviceSystemAuthStatus, reminders: DeviceSystemAuthStatus) {
        #if canImport(EventKit)
        return (
            Self.mapEKStatus(EKEventStore.authorizationStatus(for: .event)),
            Self.mapEKStatus(EKEventStore.authorizationStatus(for: .reminder))
        )
        #else
        return (.unsupported, .unsupported)
        #endif
    }

    public func requestCalendarAccess() async -> Bool {
        #if canImport(EventKit)
        do {
            return try await store.requestFullAccessToEvents()
        } catch {
            return false
        }
        #else
        return false
        #endif
    }

    public func requestRemindersAccess() async -> Bool {
        #if canImport(EventKit)
        do {
            return try await store.requestFullAccessToReminders()
        } catch {
            return false
        }
        #else
        return false
        #endif
    }

    public func requestAccess() async -> (calendarGranted: Bool, remindersGranted: Bool) {
        let calGranted = await requestCalendarAccess()
        let remGranted = await requestRemindersAccess()
        return (calGranted, remGranted)
    }

    #if canImport(EventKit)
    private static func mapEKStatus(_ status: EKAuthorizationStatus) -> DeviceSystemAuthStatus {
        switch status {
        case .fullAccess, .writeOnly:
            return .authorized
        case .denied:
            return .denied
        case .restricted:
            return .restricted
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .notDetermined
        }
    }
    #endif

    public func fetchUpcomingEvents(
        daysAhead: Int = 7,
        includeCalendar: Bool = true,
        includeReminders: Bool = true
    ) async -> [SyncedEventPayload] {
        #if canImport(EventKit)
        var results: [SyncedEventPayload] = []

        // Calendar events
        let eventStatus = EKEventStore.authorizationStatus(for: .event)
        if includeCalendar && eventStatus == .fullAccess {
            let now = Date()
            let start = Calendar.current.startOfDay(for: now)
            let end = Calendar.current.date(byAdding: .day, value: daysAhead, to: start) ?? now.addingTimeInterval(86400 * 7)
            let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
            let events = store.events(matching: predicate)
            for ev in events {
                results.append(
                    SyncedEventPayload(
                        externalID: ev.eventIdentifier ?? UUID().uuidString,
                        kind: "calendar",
                        title: ev.title ?? "无标题日程",
                        notes: ev.notes ?? "",
                        location: ev.location ?? "",
                        startAt: ev.startDate,
                        endAt: ev.endDate,
                        isAllDay: ev.isAllDay,
                        isCompleted: false,
                        calendarName: ev.calendar?.title ?? ""
                    )
                )
            }
        }

        // Incomplete reminders
        let remStatus = EKEventStore.authorizationStatus(for: .reminder)
        if includeReminders && remStatus == .fullAccess {
            let predicate = store.predicateForIncompleteReminders(
                withDueDateStarting: nil,
                ending: nil,
                calendars: nil
            )
            let reminderPayloads: [SyncedEventPayload] = await withCheckedContinuation { cont in
                store.fetchReminders(matching: predicate) { fetched in
                    let mapped = (fetched ?? []).prefix(30).map { rem in
                        let due = rem.dueDateComponents.flatMap { Calendar.current.date(from: $0) }
                        return SyncedEventPayload(
                            externalID: rem.calendarItemIdentifier,
                            kind: "reminder",
                            title: rem.title ?? "未命名提醒",
                            notes: rem.notes ?? "",
                            location: "",
                            startAt: due,
                            endAt: nil,
                            isAllDay: false,
                            isCompleted: rem.isCompleted,
                            calendarName: rem.calendar?.title ?? ""
                        )
                    }
                    cont.resume(returning: mapped)
                }
            }
            results.append(contentsOf: reminderPayloads)
        }

        return results.sorted {
            ($0.startAt ?? .distantFuture) < ($1.startAt ?? .distantFuture)
        }
        #else
        return []
        #endif
    }

    /// Rich snapshot for deep memory synthesis: 90-day past + 14-day future events,
    /// full calendar list structure (writable vs subscribed), all reminder lists,
    /// incomplete reminders, and recent completed reminders.
    public func fetchRichCalendarSnapshot(
        pastDays: Int = 90,
        futureDays: Int = 14,
        includeCalendar: Bool = true,
        includeReminders: Bool = true,
        deviceName: String = ""
    ) async -> (events: [SyncedEventPayload], upcoming: [SyncedEventPayload], metadata: CalendarStructureMetaPayload) {
        #if canImport(EventKit)
        let now = Date()
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: now)
        let windowStartDate = cal.date(byAdding: .day, value: -pastDays, to: todayStart) ?? now.addingTimeInterval(-86400 * 90)
        let windowEndDate = cal.date(byAdding: .day, value: futureDays, to: todayStart) ?? now.addingTimeInterval(86400 * 14)
        let upcomingEndDate = cal.date(byAdding: .day, value: 7, to: todayStart) ?? now.addingTimeInterval(86400 * 7)

        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        df.locale = Locale(identifier: "en_US_POSIX")

        var allEvents: [SyncedEventPayload] = []
        var upcomingOnly: [SyncedEventPayload] = []
        var calendarLists: [CalendarListMetaPayload] = []
        var reminderLists: [ReminderListMetaPayload] = []
        var completedSamples: [CompletedReminderSamplePayload] = []
        var attendeeEventCount = 0
        var calEventCount = 0

        let eventStatus = EKEventStore.authorizationStatus(for: .event)
        if includeCalendar && eventStatus == .fullAccess {
            let ekCalendars = store.calendars(for: .event)
            calendarLists = ekCalendars.map { c in
                let typeLabel: String
                switch c.type {
                case .local: typeLabel = "local"
                case .calDAV: typeLabel = "caldav"
                case .exchange: typeLabel = "exchange"
                case .subscription: typeLabel = "subscription"
                case .birthday: typeLabel = "birthday"
                @unknown default: typeLabel = "other"
                }
                return CalendarListMetaPayload(
                    title: c.title,
                    isWritable: c.allowsContentModifications,
                    sourceTitle: c.source?.title ?? "",
                    calendarType: typeLabel
                )
            }

            let pred = store.predicateForEvents(withStart: windowStartDate, end: windowEndDate, calendars: nil)
            let fetched = store.events(matching: pred)
            calEventCount = fetched.count
            for ev in fetched {
                if ev.hasAttendees {
                    attendeeEventCount += 1
                }
                let payload = SyncedEventPayload(
                    externalID: ev.eventIdentifier ?? UUID().uuidString,
                    kind: "calendar",
                    title: ev.title ?? "无标题日程",
                    notes: String((ev.notes ?? "").prefix(300)),
                    location: ev.location ?? "",
                    startAt: ev.startDate,
                    endAt: ev.endDate,
                    isAllDay: ev.isAllDay,
                    isCompleted: false,
                    calendarName: ev.calendar?.title ?? ""
                )
                allEvents.append(payload)
                if let start = ev.startDate, start >= todayStart && start <= upcomingEndDate {
                    upcomingOnly.append(payload)
                }
            }
        }

        let remStatus = EKEventStore.authorizationStatus(for: .reminder)
        if includeReminders && remStatus == .fullAccess {
            let incompletePred = store.predicateForIncompleteReminders(
                withDueDateStarting: nil,
                ending: nil,
                calendars: nil
            )
            let incompleteMapped: (payloads: [SyncedEventPayload], counts: [String: Int]) = await withCheckedContinuation { cont in
                store.fetchReminders(matching: incompletePred) { list in
                    let items = list ?? []
                    var counts: [String: Int] = [:]
                    for r in items {
                        counts[r.calendar?.title ?? "提醒", default: 0] += 1
                    }
                    let payloads = items.prefix(100).map { rem in
                        let due = rem.dueDateComponents.flatMap { Calendar.current.date(from: $0) }
                        return SyncedEventPayload(
                            externalID: rem.calendarItemIdentifier,
                            kind: "reminder",
                            title: rem.title ?? "未命名提醒",
                            notes: String((rem.notes ?? "").prefix(300)),
                            location: "",
                            startAt: due,
                            endAt: nil,
                            isAllDay: false,
                            isCompleted: false,
                            calendarName: rem.calendar?.title ?? ""
                        )
                    }
                    cont.resume(returning: (payloads, counts))
                }
            }

            let completedPred = store.predicateForCompletedReminders(
                withCompletionDateStarting: nil,
                ending: nil,
                calendars: nil
            )
            let completedMapped: (samples: [CompletedReminderSamplePayload], counts: [String: Int]) = await withCheckedContinuation { cont in
                store.fetchReminders(matching: completedPred) { list in
                    let items = list ?? []
                    var counts: [String: Int] = [:]
                    for r in items {
                        counts[r.calendar?.title ?? "提醒", default: 0] += 1
                    }
                    let sorted = items.sorted {
                        ($0.completionDate ?? .distantPast) > ($1.completionDate ?? .distantPast)
                    }
                    let samples = sorted.prefix(150).map { rem in
                        CompletedReminderSamplePayload(
                            title: String((rem.title ?? "未命名提醒").prefix(200)),
                            listName: rem.calendar?.title ?? "提醒",
                            completedAt: rem.completionDate,
                            createdAt: rem.creationDate,
                            notes: String((rem.notes ?? "").prefix(180))
                        )
                    }
                    cont.resume(returning: (samples, counts))
                }
            }

            let remCals = store.calendars(for: .reminder)
            reminderLists = remCals.map { c in
                ReminderListMetaPayload(
                    title: c.title,
                    incompleteCount: incompleteMapped.counts[c.title] ?? 0,
                    completedCount: completedMapped.counts[c.title] ?? 0
                )
            }

            for payload in incompleteMapped.payloads {
                allEvents.append(payload)
                if upcomingOnly.filter({ $0.kind == "reminder" }).count < 30 {
                    upcomingOnly.append(payload)
                }
            }
            completedSamples = completedMapped.samples
        }

        let sortedAll = allEvents.sorted { ($0.startAt ?? .distantFuture) < ($1.startAt ?? .distantFuture) }
        let sortedUpcoming = upcomingOnly.sorted { ($0.startAt ?? .distantFuture) < ($1.startAt ?? .distantFuture) }
        let meta = CalendarStructureMetaPayload(
            deviceName: deviceName,
            windowStart: df.string(from: windowStartDate),
            windowEnd: df.string(from: windowEndDate),
            totalEventsInWindow: calEventCount,
            eventsWithAttendees: attendeeEventCount,
            calendarLists: calendarLists,
            reminderLists: reminderLists,
            completedReminders: completedSamples
        )
        return (sortedAll, sortedUpcoming, meta)
        #else
        return ([], [], CalendarStructureMetaPayload())
        #endif
    }

    public func executeAction(_ action: NomiClientAction) async throws {
        #if canImport(EventKit)
        if action.action == "create_calendar_event" {
            let granted = try await store.requestFullAccessToEvents()
            guard granted else {
                throw NSError(domain: "NomiEventKit", code: 1, userInfo: [NSLocalizedDescriptionKey: "未获得系统日历写入权限"])
            }
            let event = EKEvent(eventStore: store)
            event.title = action.title
            event.notes = action.notes
            let start = action.startAt.flatMap { NomiJSON.parseISO8601($0) } ?? Date().addingTimeInterval(3600)
            let end = action.endAt.flatMap { NomiJSON.parseISO8601($0) } ?? start.addingTimeInterval(3600)
            event.startDate = start
            event.endDate = end
            event.calendar = store.defaultCalendarForNewEvents
            try store.save(event, span: .thisEvent)
        } else if action.action == "create_reminder" {
            let granted = try await store.requestFullAccessToReminders()
            guard granted else {
                throw NSError(domain: "NomiEventKit", code: 2, userInfo: [NSLocalizedDescriptionKey: "未获得提醒事项写入权限"])
            }
            let reminder = EKReminder(eventStore: store)
            reminder.title = action.title
            reminder.notes = action.notes
            if let startStr = action.startAt, let dueDate = NomiJSON.parseISO8601(startStr) {
                reminder.dueDateComponents = Calendar.current.dateComponents(
                    [.year, .month, .day, .hour, .minute],
                    from: dueDate
                )
            }
            reminder.calendar = store.defaultCalendarForNewReminders()
            try store.save(reminder, commit: true)
        }
        #endif
    }
}
