import BackgroundTasks
import SwiftUI
import UIKit
import UserNotifications

@main
struct HeeraApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                Task { await model.refreshAll() }
            case .background:
                scheduleRefresh()
            default:
                break
            }
        }
        .backgroundTask(.appRefresh(BackgroundSync.taskId)) {
            scheduleRefresh()
            await BackgroundSync.run()
        }
    }
}

/// Ask iOS to wake the app now and then to look for nudges and the morning digest.
/// iOS decides when (often every 15 minutes to a few hours); reminders don't depend on it.
func scheduleRefresh() {
    let request = BGAppRefreshTaskRequest(identifier: BackgroundSync.taskId)
    request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
    try? BGTaskScheduler.shared.submit(request)
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        Notifications.registerCategories()
        return true
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    /// Done / +1 day / Drop pressed on a notification: same as the buttons on Telegram.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let itemId = info["itemId"] as? Int,
              let data = Notifications.buttonData(action: response.actionIdentifier, itemId: itemId),
              let client = AppSettings.client() else { return }
        _ = try? await client.press(data)
        if let items = try? await client.items() {
            await Notifications.scheduleReminders(for: items.open)
        }
    }
}
