import SwiftUI
import UIKit

// MARK: - 資料整理（匯入的備份一律先過濾）

extension TrafficStore {
    private static func isDate(_ k: String) -> Bool {
        return k.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil
    }

    func sanitized() -> TrafficStore {
        var d = TrafficStore()
        d.lastReading = lastReading
        d.lastSyncKey = lastSyncKey
        d.lastBoot = (lastBoot ?? 0).isFinite ? lastBoot : nil
        if settings.monthlyMB.isFinite && settings.monthlyMB > 0 { d.settings.monthlyMB = settings.monthlyMB }
        if (1...31).contains(settings.resetDay) { d.settings.resetDay = settings.resetDay }
        d.settings.notifyAlerts = settings.notifyAlerts
        d.settings.dailyReminder = settings.dailyReminder
        d.settings.weeklySummary = settings.weeklySummary
        d.settings.reminderHour = min(max(settings.reminderHour, 0), 23)
        if settings.dailyLimitMB.isFinite && settings.dailyLimitMB >= 0 { d.settings.dailyLimitMB = settings.dailyLimitMB }
        for (k, v) in opening where TrafficStore.isDate(k) && v.isFinite { d.opening[k] = v }
        for (k, v) in days where TrafficStore.isDate(k) && v.isFinite && v > 0 { d.days[k] = v }
        for (k, v) in quotas where TrafficStore.isDate(k) && v.isFinite && v > 0 { d.quotas[k] = v }
        for (k, apps) in appUsage where TrafficStore.isDate(k) {
            var clean: [String: Double] = [:]
            for (n, v) in apps where n != "__proto__" && v.isFinite && v > 0 { clean[n] = v }
            if !clean.isEmpty { d.appUsage[k] = clean }
        }
        for (n, v) in lastCum where n != "__proto__" && v.isFinite && v >= 0 { d.lastCum[n] = v }
        d.sentAlerts = sentAlerts
        return d
    }
}

// MARK: - 匯出 / 匯入

enum Backup {
    enum Kind { case native, pwa }

    static func export(_ s: TrafficStore) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        guard let data = try? enc.encode(s) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private static func num(_ v: Any?) -> Double? {
        guard let n = v as? NSNumber else { return nil }
        let d = n.doubleValue
        return d.isFinite ? d : nil
    }

    /// 解析備份文字。支援本 App 的備份，以及 PWA（網頁版）的備份。
    static func parse(_ text: String, current: TrafficStore) -> (TrafficStore, Kind)? {
        guard let data = text.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              obj["settings"] != nil,
              let days = obj["days"] as? [String: Any] else { return nil }

        let isPWA = days.values.contains { $0 is [String: Any] } || obj["version"] != nil
        if !isPWA {
            guard let s = try? JSONDecoder().decode(TrafficStore.self, from: data) else { return nil }
            return (s.sanitized(), .native)
        }

        // ---- PWA 格式：days[日期] = { apps:{App:MB}, other:MB, quota:MB } ----
        var s = TrafficStore()
        let set = obj["settings"] as? [String: Any] ?? [:]
        if let m = num(set["monthlyMB"]), m > 0 { s.settings.monthlyMB = m }
        if let r = num(set["resetDay"]) { s.settings.resetDay = Int(r.rounded()) }
        for (k, v) in (obj["opening"] as? [String: Any] ?? [:]) {
            if let n = num(v) { s.opening[k] = n }
        }
        for (k, v) in days {
            guard let r = v as? [String: Any] else { continue }
            var apps: [String: Double] = [:]
            var sum = 0.0
            for (n, x) in (r["apps"] as? [String: Any] ?? [:]) {
                if let val = num(x), val > 0 { apps[n] = val; sum += val }
            }
            sum += max(0, num(r["other"]) ?? 0)     // 網頁版的「其他」併入當天總量
            if sum > 0 {
                s.days[k] = sum
                if !apps.isEmpty { s.appUsage[k] = apps }
                if let q = num(r["quota"]), q > 0 { s.quotas[k] = q }
            }
        }
        // 保留這支手機目前的流量計數基準與通知設定
        s.lastReading = current.lastReading
        s.lastSyncKey = current.lastSyncKey
        s.lastBoot = current.lastBoot
        s.settings.notifyAlerts = current.settings.notifyAlerts
        s.settings.dailyReminder = current.settings.dailyReminder
        s.settings.weeklySummary = current.settings.weeklySummary
        s.settings.reminderHour = current.settings.reminderHour
        s.settings.dailyLimitMB = current.settings.dailyLimitMB
        s.lastCum = current.lastCum
        s.sentAlerts = current.sentAlerts
        return (s.sanitized(), .pwa)
    }
}

// MARK: - 設定頁：備份與還原

struct BackupSection: View {
    @ObservedObject var model: AppModel
    let onRestored: () -> Void

    @State private var text = ""
    @State private var msg = ""
    @State private var pending: TrafficStore? = nil
    @State private var pendingKind: Backup.Kind = .native
    @State private var confirm = false

    private func prepareImport() {
        guard let (s, kind) = Backup.parse(text, current: model.store) else {
            msg = "❌ 備份文字格式不正確"
            return
        }
        pending = s
        pendingKind = kind
        confirm = true
    }

    private func doImport() {
        guard let s = pending else { return }
        model.apply(s)
        model.refresh()
        onRestored()
        pending = nil
        msg = pendingKind == .pwa
            ? "✅ 已匯入網頁版（PWA）備份。若今天已在網頁版記過流量，今天的數字可能重複，請到上方校正剩餘流量。"
            : "✅ 已還原"
    }

    var body: some View {
        Section(header: Text("備份與還原"),
                footer: Text("資料只存在這支手機上。換手機、刪除 App 或清除資料前，請先備份。可貼上網頁版（PWA）的備份文字，把舊的歷史紀錄搬過來。")) {
            TextEditor(text: $text)
                .font(.system(size: 12, design: .monospaced))
                .frame(minHeight: 110)
            Button("產生備份並複製") {
                text = Backup.export(model.store)
                UIPasteboard.general.string = text
                msg = "✅ 已複製，請貼到備忘錄保存"
            }
            if !text.isEmpty {
                ShareLink(item: text) {
                    Label("分享／存到備忘錄", systemImage: "square.and.arrow.up")
                }
            }
            Button("從剪貼簿貼上") {
                text = UIPasteboard.general.string ?? ""
                msg = text.isEmpty ? "剪貼簿是空的" : ""
            }
            Button("還原備份") { prepareImport() }
                .alert("還原會覆蓋目前所有資料，確定嗎？", isPresented: $confirm) {
                    Button("還原", role: .destructive) { doImport() }
                    Button("取消", role: .cancel) { pending = nil }
                }
            if !msg.isEmpty { Text(msg).font(.footnote) }
        }
    }
}

// MARK: - 設定頁：通知

struct NotificationSection: View {
    @ObservedObject var model: AppModel
    @State private var status = ""

    private func update(_ change: (inout PlanSettings) -> Void) {
        var s = model.store
        change(&s.settings)
        model.apply(s)
        let st = model.store.settings
        NotificationManager.shared.scheduleDailyReminder(enabled: st.dailyReminder, hour: st.reminderHour)
        NotificationManager.shared.scheduleWeeklySummary(model.store)
        if st.notifyAlerts || st.dailyReminder || st.weeklySummary {
            NotificationManager.shared.requestAuthorization { granted in
                status = granted ? "" : "⚠️ 通知權限被拒絕，請到 iPhone「設定 → 通知 → 流量管家」開啟。"
            }
        }
    }

    var body: some View {
        let st = model.store.settings
        return Section(header: Text("通知"),
                       footer: Text("警告通知：今日額度用到 80%、超額、流量用完、預測提早用完，每種每天最多通知一次。App 只在被打開或 iOS 允許背景更新時才統計，所以建議同時開啟每日提醒。")) {
            Toggle("用量警告通知", isOn: Binding(
                get: { model.store.settings.notifyAlerts },
                set: { v in update { $0.notifyAlerts = v } }))
            Toggle("每週總結（週日 21:00）", isOn: Binding(
                get: { model.store.settings.weeklySummary },
                set: { v in update { $0.weeklySummary = v } }))
            Toggle("每日提醒", isOn: Binding(
                get: { model.store.settings.dailyReminder },
                set: { v in update { $0.dailyReminder = v } }))
            if st.dailyReminder {
                Picker("提醒時間", selection: Binding(
                    get: { model.store.settings.reminderHour },
                    set: { v in update { $0.reminderHour = v } })) {
                    ForEach(0..<24, id: \.self) { h in
                        Text(String(format: "%02d:00", h)).tag(h)
                    }
                }
            }
            Button("傳送測試通知") {
                NotificationManager.shared.requestAuthorization { granted in
                    if granted {
                        NotificationManager.shared.send(id: "test", title: "📊 流量管家", body: "這是測試通知，看到代表通知運作正常。")
                        status = "已送出，約 1 秒後出現。"
                    } else {
                        status = "⚠️ 通知權限被拒絕，請到 iPhone「設定 → 通知 → 流量管家」開啟。"
                    }
                }
            }
            if !status.isEmpty { Text(status).font(.footnote) }
        }
    }
}
