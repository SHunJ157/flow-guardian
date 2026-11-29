import Foundation
import UserNotifications
import BackgroundTasks

// MARK: - 通知管理

final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationManager()

    // App 在前景時也顯示通知橫幅
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    func requestAuthorization(completion: @escaping (Bool) -> Void) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            DispatchQueue.main.async { completion(granted) }
        }
    }

    func send(id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        let req = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(req)
    }

    /// 每天固定時間提醒打開 App（補算流量）；關閉時移除排程
    func scheduleDailyReminder(enabled: Bool, hour: Int) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["daily-reminder"])
        guard enabled else { return }
        let content = UNMutableNotificationContent()
        content.title = "📊 流量管家"
        content.body = "打開 App 更新今天的流量，並檢查今日額度。"
        content.sound = .default
        var comps = DateComponents()
        comps.hour = min(max(hour, 0), 23)
        comps.minute = 0
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
        center.add(UNNotificationRequest(identifier: "daily-reminder", content: content, trigger: trigger))
    }
}

// MARK: - 警告通知（每種警告每天最多通知一次）

enum Notifier {
    static let alertKeys: Set<String> = ["empty", "over", "today80", "projected"]

    static func evaluate(_ s: inout TrafficStore) {
        let c = makeContext(s)
        let day = c.todayStr
        s.sentAlerts = s.sentAlerts.filter { $0.hasPrefix(day) }   // 只保留今天的紀錄
        guard s.settings.notifyAlerts else { return }
        for w in buildWarnings(c, s) where alertKeys.contains(w.key) {
            let tag = "\(day)#\(w.key)"
            if s.sentAlerts.contains(tag) { continue }
            s.sentAlerts.append(tag)
            NotificationManager.shared.send(id: tag, title: w.title, body: w.detail)
        }
    }
}

// MARK: - 統一的「同步一次」流程（前景、背景共用）

func performSync(_ s: inout TrafficStore) -> SyncResult {
    let r = syncUsage(&s, todayKey: Calc.iso(Calc.todayUTC()))
    let c = makeContext(s)
    if s.days[c.todayStr] != nil {
        s.quotas[c.todayStr] = (c.q.quota * 100).rounded() / 100
    }
    Notifier.evaluate(&s)
    return r
}

// MARK: - 背景更新（iOS 決定何時執行，無法保證時間）

enum BackgroundRefresh {
    // 這個字串必須和 project.yml 裡 BGTaskSchedulerPermittedIdentifiers 一致
    static let id = "flowguardian.refresh"

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil) { task in
            guard let t = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handle(t)
        }
    }

    static func schedule() {
        let req = BGAppRefreshTaskRequest(identifier: id)
        req.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(req)
    }

    private static func handle(_ task: BGAppRefreshTask) {
        schedule()   // 先排下一次
        task.expirationHandler = { }
        var s = Persist.load()
        _ = performSync(&s)
        Persist.save(s)
        task.setTaskCompleted(success: true)
    }
}
