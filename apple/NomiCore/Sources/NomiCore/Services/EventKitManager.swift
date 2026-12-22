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
