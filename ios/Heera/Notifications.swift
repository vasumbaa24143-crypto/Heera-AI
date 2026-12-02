import Foundation
import UserNotifications

/// Reminders on time, even with no signal: every open item with a future due time gets a
/// local notification at that time (iOS keeps at most 64, so the soonest 60). Other messages
/// from Heera (follow-up nudges, the morning digest) are found by a sync and shown as they arrive.
enum Notifications {
    static let itemCategory = "ITEM"
    static let ideaCategory = "IDEA"
    static let reminderPrefix = "reminder-"
    static let maxScheduled = 60

    static func registerCategories() {
        let done = UNNotificationAction(identifier: "DONE", title: "✅ Done")
        let snooze = UNNotificationAction(identifier: "SNOOZE", title: "😴 +1 day")
        let drop = UNNotificationAction(identifier: "DROP", title: "🗄 Drop", options: [.destructive])
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: itemCategory, actions: [done, snooze], intentIdentifiers: []),
            UNNotificationCategory(identifier: ideaCategory, actions: [done, snooze, drop], intentIdentifiers: []),
        ])
    }

    @discardableResult
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    /// Replace the scheduled reminders with the current open items' due times.
    static func scheduleReminders(for items: [ItemDTO], now: Date = Date()) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        center.removePendingNotificationRequests(
            withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(reminderPrefix) })
        let upcoming = items
            .filter { $0.status == "open" }
            .compactMap { item -> (ItemDTO, Date)? in
                guard let due = item.due, due > now else { return nil }
                return (item, due)
            }
            .sorted { $0.1 < $1.1 }
            .prefix(maxScheduled)
        for (item, due) in upcoming {
            let content = UNMutableNotificationContent()
            content.title = "⏰ Reminder"
            content.body = "\(item.title) (#\(item.id))"
            content.sound = .default
            content.categoryIdentifier = itemCategory
            content.userInfo = ["itemId": item.id]
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: due)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            let request = UNNotificationRequest(identifier: "\(reminderPrefix)\(item.id)-\(Int(due.timeIntervalSince1970))",
                                                content: content, trigger: trigger)
            try? await center.add(request)
        }
    }

    /// Show messages Heera sent while the app wasn't looking. A reminder's first alert is
    /// skipped: the local notification above already went off at its time.
    static func announce(_ messages: [MessageDTO]) async {
        guard AppSettings.notifyNewMessages else { return }
        let center = UNUserNotificationCenter.current()
        for m in messages where !m.isUser && !m.text.hasPrefix("⏰ Reminder:") {
            let content = UNMutableNotificationContent()
            content.title = "Heera"
            content.body = m.text
            content.sound = .default
            if let id = DerivedButtons.firstItemId(in: m.text), !DerivedButtons.forMessage(m.text).isEmpty {
                content.categoryIdentifier = m.text.hasPrefix("💡") ? ideaCategory : itemCategory
                content.userInfo = ["itemId": id]
            }
            try? await center.add(UNNotificationRequest(identifier: "message-\(m.id)", content: content,
                                                        trigger: nil))
        }
    }

    /// Button data for a notification action, as the server's /api/button expects.
    static func buttonData(action: String, itemId: Int) -> String? {
        switch action {
        case "DONE": return "done:\(itemId)"
        case "SNOOZE": return "snz:\(itemId)"
        case "DROP": return "arc:\(itemId)"
        default: return nil
        }
    }
}

/// Fetches what's new from the server; used by background refresh.
enum BackgroundSync {
    static let taskId = "com.heeralal.heera.refresh"

    static func run() async {
        guard let client = AppSettings.client() else { return }
        let last = AppSettings.lastSeenMessageId
        if let new = try? await client.messages(after: last), let newest = new.last?.id {
            if last > 0 { await Notifications.announce(new) }
            AppSettings.lastSeenMessageId = newest
        }
        if let items = try? await client.items() {
            await Notifications.scheduleReminders(for: items.open)
        }
    }
}
