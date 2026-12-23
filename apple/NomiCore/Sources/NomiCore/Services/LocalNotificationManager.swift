import Foundation
#if canImport(UserNotifications)
import UserNotifications
#endif

public actor LocalNotificationManager {
    public init() {}

    public func scheduleDailyBriefingReminder(hour: Int, minute: Int) async {
        await scheduleDailyBriefingReminders(
            morningEnabled: true,
            morningHour: hour,
            morningMinute: minute,
            eveningEnabled: false,
            eveningHour: 21,
            eveningMinute: 0
        )
    }

    public func scheduleDailyBriefingReminders(
        morningEnabled: Bool,
        morningHour: Int,
        morningMinute: Int,
        eveningEnabled: Bool,
        eveningHour: Int,
        eveningMinute: Int
    ) async {
        #if canImport(UserNotifications)
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [
            "nomi.daily.briefing",
            "nomi.daily.briefing.morning",
            "nomi.daily.briefing.evening",
        ])

        guard morningEnabled || eveningEnabled else { return }
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        guard granted else { return }

        if morningEnabled {
            let content = UNMutableNotificationContent()
            content.title = "Nomi 早间简报已准备好"
            content.body = "点击查看今天的日程节奏、天气与重点提醒。"
            content.sound = .default

            var comps = DateComponents()
            comps.hour = morningHour
            comps.minute = morningMinute

            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
            let req = UNNotificationRequest(
                identifier: "nomi.daily.briefing.morning",
                content: content,
                trigger: trigger
            )
            try? await center.add(req)
        }

        if eveningEnabled {
            let content = UNMutableNotificationContent()
            content.title = "Nomi 晚间简报已准备好"
            content.body = "点击复盘今日进展，提前预览明天的关键安排。"
            content.sound = .default

            var comps = DateComponents()
            comps.hour = eveningHour
            comps.minute = eveningMinute

            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
            let req = UNNotificationRequest(
                identifier: "nomi.daily.briefing.evening",
                content: content,
                trigger: trigger
            )
            try? await center.add(req)
        }
        #endif
    }
}
