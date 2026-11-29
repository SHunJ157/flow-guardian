import SwiftUI
import UserNotifications

@main
struct FlowGuardianApp: App {
    init() {
        UNUserNotificationCenter.current().delegate = NotificationManager.shared
        BackgroundRefresh.register()   // 必須在 App 啟動完成前註冊
    }

    var body: some Scene {
        WindowGroup { ContentView() }
    }
}
