import Foundation
#if canImport(UserNotifications)
import UserNotifications
#endif

public actor LocalNotificationManager {
    public init() {}

    public func scheduleDailyBriefingReminder(hour: Int, minute: Int) async {
        #if canImport(UserNotifications)
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        guard granted else { return }

        center.removePendingNotificationRequests(withIdentifiers: ["nomi.daily.briefing"])

        let content = UNMutableNotificationContent()
        content.title = "Nomi 晨间简报已准备好"
        content.body = "点击查看今天的日程节奏与重点提醒。"
        content.sound = .default

        var dateComponents = DateComponents()
        dateComponents.hour = hour
        dateComponents.minute = minute

        let trigger = UNCalendarNotificationTrigger(dateMatching: dateComponents, repeats: true)
        let request = UNNotificationRequest(
            identifier: "nomi.daily.briefing",
            content: content,
            trigger: trigger
        )
        try? await center.add(request)
        #endif
    }
}
