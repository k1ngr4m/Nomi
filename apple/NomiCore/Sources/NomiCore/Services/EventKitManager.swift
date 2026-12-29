import Foundation
#if canImport(EventKit)
import EventKit
#endif

private final class EventKitObserverTokenBox: @unchecked Sendable {
    var token: NSObjectProtocol?
}

public actor EventKitManager {
    #if canImport(EventKit)
    private let store = EKEventStore()
    private let observerBox = EventKitObserverTokenBox()
    #endif

    public init() {}

    public func startChangeObserver(onChanged: @escaping @Sendable () async -> Void) {
        #if canImport(EventKit)
        guard observerBox.token == nil else { return }
        observerBox.token = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: nil,
            queue: nil
        ) { _ in
            Task {
                await onChanged()
            }
        }
        #endif
    }

    public func stopChangeObserver() {
        #if canImport(EventKit)
        if let token = observerBox.token {
            NotificationCenter.default.removeObserver(token)
            observerBox.token = nil
        }
        #endif
    }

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
        case .fullAccess:
            return .authorized
        case .writeOnly, .denied:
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
                withCompletionDateStarting: windowStartDate,
                ending: now,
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

            var upcomingReminderCount = 0
            for payload in incompleteMapped.payloads {
                allEvents.append(payload)
                if upcomingReminderCount < 30 {
                    upcomingOnly.append(payload)
                    upcomingReminderCount += 1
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

    public func fetchWritableCalendars() -> [WritableSystemCalendar] {
        #if canImport(EventKit)
        let status = EKEventStore.authorizationStatus(for: .event)
        guard status == .fullAccess || status == .writeOnly else { return [] }
        let defaultID = store.defaultCalendarForNewEvents?.calendarIdentifier
        return store.calendars(for: .event)
            .filter { $0.allowsContentModifications }
            .map { cal in
                WritableSystemCalendar(
                    id: cal.calendarIdentifier,
                    title: cal.title,
                    sourceTitle: cal.source?.title ?? "",
                    isSystemDefault: cal.calendarIdentifier == defaultID
                )
            }
            .sorted { lhs, rhs in
                if lhs.sourceTitle != rhs.sourceTitle {
                    return lhs.sourceTitle.localizedStandardCompare(rhs.sourceTitle) == .orderedAscending
                }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        #else
        return []
        #endif
    }

    public struct BatchActionExecutionResult: Sendable {
        public let succeededActionIDs: [String]
        public let succeededTitles: [String]
        public let targetCalendars: Set<String>
        public let firstErrorMessage: String?

        public init(
            succeededActionIDs: [String],
            succeededTitles: [String],
            targetCalendars: Set<String>,
            firstErrorMessage: String?
        ) {
            self.succeededActionIDs = succeededActionIDs
            self.succeededTitles = succeededTitles
            self.targetCalendars = targetCalendars
            self.firstErrorMessage = firstErrorMessage
        }
    }

    public func executeActionsBatch(
        _ actions: [NomiClientAction],
        preferredCalendarID: String? = nil,
        preferredCalendarTitle: String? = nil
    ) async -> BatchActionExecutionResult {
        #if canImport(EventKit)
        let needsCalendar = actions.contains { $0.action == "create_calendar_event" }
        let needsReminder = actions.contains { $0.action == "create_reminder" }

        var calendarGranted = false
        var reminderGranted = false
        var firstError: String?

        if needsCalendar {
            do {
                calendarGranted = try await store.requestFullAccessToEvents()
                if !calendarGranted {
                    firstError = "未获得系统日历写入权限"
                }
            } catch {
                firstError = error.localizedDescription
            }
        }

        if needsReminder {
            do {
                reminderGranted = try await store.requestFullAccessToReminders()
                if !reminderGranted && firstError == nil {
                    firstError = "未获得提醒事项写入权限"
                }
            } catch {
                if firstError == nil {
                    firstError = error.localizedDescription
                }
            }
        }

        var stagedIDs: [String] = []
        var stagedTitles: [String] = []
        var targetCalendars: Set<String> = []

        for action in actions {
            do {
                if action.action == "create_calendar_event" {
                    guard calendarGranted else { continue }
                    let targetCal = try stageCalendarEvent(
                        action,
                        preferredCalendarID: preferredCalendarID,
                        preferredCalendarTitle: preferredCalendarTitle,
                        commit: false
                    )
                    stagedIDs.append(action.id)
                    stagedTitles.append(action.title)
                    if let targetCal, !targetCal.isEmpty {
                        targetCalendars.insert(targetCal)
                    }
                } else if action.action == "create_reminder" {
                    guard reminderGranted else { continue }
                    let targetList = try stageReminder(action, commit: false)
                    stagedIDs.append(action.id)
                    stagedTitles.append(action.title)
                    if let targetList, !targetList.isEmpty {
                        targetCalendars.insert(targetList)
                    }
                }
            } catch {
                if firstError == nil {
                    firstError = error.localizedDescription
                }
            }
        }

        if !stagedIDs.isEmpty {
            do {
                try store.commit()
            } catch {
                store.reset()
                return BatchActionExecutionResult(
                    succeededActionIDs: [],
                    succeededTitles: [],
                    targetCalendars: [],
                    firstErrorMessage: error.localizedDescription
                )
            }
        }

        return BatchActionExecutionResult(
            succeededActionIDs: stagedIDs,
            succeededTitles: stagedTitles,
            targetCalendars: targetCalendars,
            firstErrorMessage: firstError
        )
        #else
        return BatchActionExecutionResult(
            succeededActionIDs: [],
            succeededTitles: [],
            targetCalendars: [],
            firstErrorMessage: "当前平台不支持系统日历写入"
        )
        #endif
    }

    @discardableResult
    public func executeAction(
        _ action: NomiClientAction,
        preferredCalendarID: String? = nil,
        preferredCalendarTitle: String? = nil
    ) async throws -> String? {
        #if canImport(EventKit)
        if action.action == "create_calendar_event" {
            let granted = try await store.requestFullAccessToEvents()
            guard granted else {
                throw NSError(domain: "NomiEventKit", code: 1, userInfo: [NSLocalizedDescriptionKey: "未获得系统日历写入权限"])
            }
            return try stageCalendarEvent(
                action,
                preferredCalendarID: preferredCalendarID,
                preferredCalendarTitle: preferredCalendarTitle,
                commit: true
            )
        } else if action.action == "create_reminder" {
            let granted = try await store.requestFullAccessToReminders()
            guard granted else {
                throw NSError(domain: "NomiEventKit", code: 2, userInfo: [NSLocalizedDescriptionKey: "未获得提醒事项写入权限"])
            }
            return try stageReminder(action, commit: true)
        }
        return nil
        #else
        return nil
        #endif
    }

    #if canImport(EventKit)
    private func stageCalendarEvent(
        _ action: NomiClientAction,
        preferredCalendarID: String?,
        preferredCalendarTitle: String?,
        commit: Bool
    ) throws -> String? {
        let event = EKEvent(eventStore: store)
        event.title = action.title
        event.notes = action.notes
        let start = action.startAt.flatMap { NomiJSON.parseISO8601($0) } ?? Date().addingTimeInterval(3600)
        let isAllDay = action.isAllDay ?? Self.looksLikeAllDay(startAt: action.startAt, endAt: action.endAt)
        if isAllDay {
            event.isAllDay = true
            event.startDate = start
            let parsedEnd = action.endAt.flatMap { NomiJSON.parseISO8601($0) }
            event.endDate = Self.normalizedAllDayEndDate(start: start, parsedEnd: parsedEnd)
        } else {
            let parsedEnd = action.endAt.flatMap { NomiJSON.parseISO8601($0) }
            let end = (parsedEnd != nil && parsedEnd! > start) ? parsedEnd! : start.addingTimeInterval(3600)
            event.startDate = start
            event.endDate = end
        }
        let targetCalendar = resolveTargetCalendar(
            requestedName: action.calendarName,
            preferredID: preferredCalendarID,
            preferredTitle: preferredCalendarTitle
        )
        event.calendar = targetCalendar
        try store.save(event, span: .thisEvent, commit: commit)
        return targetCalendar?.title
    }

    private func stageReminder(_ action: NomiClientAction, commit: Bool) throws -> String? {
        let reminder = EKReminder(eventStore: store)
        reminder.title = action.title
        reminder.notes = action.notes
        if let startStr = action.startAt, let dueDate = NomiJSON.parseISO8601(startStr) {
            reminder.dueDateComponents = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute],
                from: dueDate
            )
        }
        let targetList = store.defaultCalendarForNewReminders()
        reminder.calendar = targetList
        try store.save(reminder, commit: commit)
        return targetList?.title
    }
    #endif

    internal static func normalizedAllDayEndDate(
        start: Date,
        parsedEnd: Date?,
        calendar: Calendar = .current
    ) -> Date {
        guard let end = parsedEnd, end > start else {
            return start
        }
        let comps = calendar.dateComponents([.hour, .minute, .second], from: end)
        if comps.hour == 0 && comps.minute == 0 && comps.second == 0 {
            let adjusted = end.addingTimeInterval(-1)
            return adjusted >= start ? adjusted : start
        }
        return end
    }

    #if canImport(EventKit)
    private func resolveTargetCalendar(
        requestedName: String?,
        preferredID: String?,
        preferredTitle: String?
    ) -> EKCalendar? {
        let writable = store.calendars(for: .event).filter { $0.allowsContentModifications }

        if let rawRequested = requestedName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawRequested.isEmpty {
            let normalized = rawRequested.lowercased()
            if let exact = writable.first(where: {
                $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalized
            }) {
                return exact
            }
            if let fuzzy = writable.first(where: {
                let candidate = $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return candidate.contains(normalized) || normalized.contains(candidate)
            }) {
                return fuzzy
            }
        }

        if let preferredID = preferredID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !preferredID.isEmpty,
           let byID = writable.first(where: { $0.calendarIdentifier == preferredID }) {
            return byID
        }

        if let preferredTitle = preferredTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !preferredTitle.isEmpty {
            let normalized = preferredTitle.lowercased()
            if let byTitle = writable.first(where: {
                $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalized
            }) {
                return byTitle
            }
        }

        return store.defaultCalendarForNewEvents
    }
    #endif

    private static func looksLikeAllDay(startAt: String?, endAt: String?) -> Bool {
        guard let startStr = startAt?.trimmingCharacters(in: .whitespacesAndNewlines),
              !startStr.isEmpty else { return false }
        let startIsMidnight = startStr.contains("T00:00:00") || !startStr.contains("T")
        guard startIsMidnight else { return false }
        guard let endStr = endAt?.trimmingCharacters(in: .whitespacesAndNewlines),
              !endStr.isEmpty else { return true }
        return endStr.contains("T00:00:00") || endStr.contains("T23:59") || !endStr.contains("T")
    }
}
