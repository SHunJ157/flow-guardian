import SwiftUI
import UIKit

/// 收起鍵盤（同時會讓輸入框失去焦點，觸發儲存）
func hideKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                    to: nil, from: nil, for: nil)
}

// MARK: - 計算結果打包（對應 app.js 的 getContext）

struct AppContext {
    let cyc: Cycle
    let startStr: String
    let nextStr: String
    let todayStr: String
    let usedToday: Double
    let remaining: Double
    let q: Quota
}

func makeContext(_ s: TrafficStore) -> AppContext {
    let cyc = Calc.cycle(today: Calc.todayUTC(), resetDay: s.settings.resetDay)
    let startStr = Calc.iso(cyc.start)
    let nextStr = Calc.iso(cyc.next)
    let todayStr = Calc.iso(cyc.today)
    let used = s.days[todayStr] ?? 0
    let remaining = s.remaining(start: startStr, next: nextStr)
    var q = Calc.quota(remainingMB: remaining, usedToday: used, daysLeft: cyc.daysLeft)
    let limit = s.settings.dailyLimitMB
    if limit > 0 {   // 設定了每日固定上限：額度固定，不再隨每天用量浮動
        q = Quota(quota: limit, leftToday: limit - used, startOfDay: q.startOfDay)
    }
    return AppContext(cyc: cyc, startStr: startStr, nextStr: nextStr, todayStr: todayStr,
                      usedToday: used, remaining: remaining, q: q)
}

// MARK: - 警告（對應 app.js renderHome 的警告段）

enum WarnLevel { case red, orange }

struct AppWarning: Identifiable {
    let id = UUID()
    let key: String        // 通知用的種類代碼
    let level: WarnLevel
    let title: String
    let detail: String
}

let warnRatio = 0.8

private let numFmt: NumberFormatter = {
    let f = NumberFormatter()
    f.numberStyle = .decimal
    f.maximumFractionDigits = 0
    f.locale = Locale(identifier: "en_US")
    return f
}()

func fmt(_ n: Double) -> String {
    return numFmt.string(from: NSNumber(value: n.rounded())) ?? "0"
}

func buildWarnings(_ c: AppContext, _ s: TrafficStore) -> [AppWarning] {
    var list: [AppWarning] = []
    let monthly = s.settings.monthlyMB
    let usedMonth = max(0, monthly - c.remaining)
    let monthUsedRatio = usedMonth / monthly
    let planRatio = Double(c.cyc.elapsedDays + 1) / Double(c.cyc.cycleDays)
    let todayRatio: Double = c.q.quota > 0 ? c.usedToday / c.q.quota : (c.usedToday > 0 ? 2 : 0)
    let dl = c.cyc.daysLeft

    let fixedLimit = s.settings.dailyLimitMB
    var tomorrow: Double? = nil
    if dl > 1 && fixedLimit <= 0 { tomorrow = max(0, c.remaining) / Double(dl - 1) }

    if s.opening[c.startStr] == nil {
        list.append(AppWarning(key: "calib", level: .orange, title: "尚未校正剩餘流量",
            detail: "目前的剩餘流量只是「每月流量 − App 開始統計後的用量」，請到設定頁對照電信業者校正一次。"))
    }

    if fixedLimit > 0 && c.remaining > 0 && fixedLimit * Double(dl) > c.remaining {
        let canDays = Int((c.remaining / fixedLimit).rounded(.down))
        list.append(AppWarning(key: "limitHigh", level: .orange, title: "📐 每日上限設得比剩餘流量高",
            detail: "每天都用滿 \(fmt(fixedLimit)) MB，約 \(canDays) 天後就用完，距離重置還有 \(dl) 天。" +
                    "建議上限不要超過 \(fmt(c.remaining / Double(dl))) MB。"))
    }

    if c.remaining <= 0 {
        list.append(AppWarning(key: "empty", level: .red, title: "🚫 本期流量已用完",
            detail: "請留意電信業者的降速或加購規則。"))
    }

    if todayRatio > 1 {
        var d = "已用 \(fmt(c.usedToday)) MB，今日額度 \(fmt(c.q.quota)) MB。"
        if let t = tomorrow { d += "明天額度會降到約 \(fmt(t)) MB。" }
        list.append(AppWarning(key: "over", level: .red, title: "⚠️ 今日超額 \(fmt(c.usedToday - c.q.quota)) MB", detail: d))
    } else if todayRatio >= warnRatio {
        list.append(AppWarning(key: "today80", level: .orange,
            title: "🟠 今日額度已用 \(Int((todayRatio * 100).rounded()))%",
            detail: "只剩 \(fmt(c.q.leftToday)) MB，請放慢使用速度。"))
    }

    // 用目前平均速度預測會不會提早用完
    let avg = usedMonth / Double(c.cyc.elapsedDays + 1)
    var projected = false
    if c.remaining > 0 && avg > 0 && c.cyc.elapsedDays >= 2 {
        let daysToEmpty = Int((c.remaining / avg).rounded(.down))
        if daysToEmpty < dl {
            projected = true
            let emptyDay = Calc.fd(Calc.addDays(c.cyc.today, daysToEmpty))
            list.append(AppWarning(key: "projected", level: .red, title: "📉 照目前速度，流量會提早用完",
                detail: "平均每天 \(fmt(avg)) MB，預計約 \(emptyDay) 用完，距離重置日 \(Calc.fd(c.cyc.next)) 還差 \(dl - daysToEmpty) 天。" +
                        "建議每天控制在 \(fmt(max(0, c.remaining) / Double(dl))) MB 以內。"))
        }
    }
    if !projected && c.remaining > 0 && monthUsedRatio > planRatio {
        list.append(AppWarning(key: "ahead", level: .orange, title: "📈 整體用量進度超前",
            detail: "已用 \(Int((monthUsedRatio * 100).rounded()))%，週期進度 \(Int((planRatio * 100).rounded()))%。目前還撐得到重置日，但餘裕在縮小。"))
    }
    return list
}

// MARK: - Model

final class AppModel: ObservableObject {
    @Published var store: TrafficStore
    @Published var lastDeltaMB: Double = 0
    @Published var note: String = ""

    init() { store = Persist.load() }

    var ctx: AppContext { makeContext(store) }

    func refresh() {
        var s = Persist.load()          // 背景更新可能已經改過資料，所以每次都從儲存空間重讀
        let r = performSync(&s)
        store = s
        lastDeltaMB = r.deltaMB
        note = r.note
        Persist.save(s)
    }

    /// 今天已有紀錄時，更新當天額度快照（額度會隨校正而變動）
    func snapshotQuota() {
        let c = makeContext(store)
        if store.days[c.todayStr] != nil {
            store.quotas[c.todayStr] = (c.q.quota * 100).rounded() / 100
        }
    }

    func apply(_ s: TrafficStore) {
        store = s
        snapshotQuota()
        Persist.save(store)
    }
}

// MARK: - 共用元件

extension View {
    func card() -> some View {
        self.padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground))
            .cornerRadius(20)
    }
}

struct BarView: View {
    let ratio: Double
    let color: Color
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(.systemFill))
                Capsule().fill(color)
                    .frame(width: g.size.width * CGFloat(min(max(ratio, 0), 1)))
            }
        }
        .frame(height: 12)
    }
}

struct BannerView: View {
    let w: AppWarning
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(w.title).font(.subheadline.bold())
            Text(w.detail).font(.footnote)
        }
        .foregroundColor(.white)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(w.level == .red ? Color.red : Color.orange)
        .cornerRadius(16)
    }
}

// MARK: - 首頁

struct HomeView: View {
    @ObservedObject var model: AppModel

    private let wk = ["日", "一", "二", "三", "四", "五", "六"]

    private var dateText: String {
        let c = Calendar.current.dateComponents([.month, .day, .weekday], from: Date())
        return "\(c.month!) 月 \(c.day!) 日 星期\(wk[c.weekday! - 1])"
    }

    private func barColor(_ ratio: Double) -> Color {
        if ratio > 1 { return .red }
        if ratio >= warnRatio { return .orange }
        return .blue
    }

    var body: some View {
        content(model.ctx)
    }

    private func content(_ c: AppContext) -> some View {
        let s = model.store
        let monthly = s.settings.monthlyMB
        let usedMonth = max(0, monthly - c.remaining)
        let monthUsedRatio = usedMonth / monthly
        let planRatio = Double(c.cyc.elapsedDays + 1) / Double(c.cyc.cycleDays)
        let todayRatio: Double = c.q.quota > 0 ? c.usedToday / c.q.quota : (c.usedToday > 0 ? 2 : 0)
        let monthColor: Color = monthUsedRatio > planRatio ? .red : (monthUsedRatio > planRatio - 0.05 ? .orange : .blue)
        let dl = c.cyc.daysLeft
        let warnings = buildWarnings(c, s)

        var tomorrowText = "今天是本期最後一天，明天流量重置。"
        if dl > 1 && s.settings.dailyLimitMB > 0 {
            tomorrowText = "每日上限固定為 \(fmt(s.settings.dailyLimitMB)) MB，不會隨每天用量變動。"
        } else if dl > 1 {
            let t = max(0, c.remaining) / Double(dl - 1)
            let diff = t - c.q.quota
            tomorrowText = "若今天用到這裡為止，明天額度約 \(fmt(t)) MB（比今天\(diff >= 0 ? "多" : "少") \(fmt(abs(diff))) MB）"
        }
        let leftText = (c.q.leftToday < 0 ? "-" : "") + fmt(abs(c.q.leftToday))

        return ScrollView {
            VStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(dateText).font(.subheadline).foregroundColor(.secondary)
                    Text("流量管家").font(.system(size: 34, weight: .bold))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)

                if !model.note.isEmpty {
                    Text(model.note).font(.footnote)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.2))
                        .cornerRadius(12)
                }

                ForEach(warnings) { BannerView(w: $0) }

                // 本月剩餘
                VStack(alignment: .leading, spacing: 8) {
                    Text("本月剩餘流量").font(.subheadline.bold()).foregroundColor(.secondary)
                    Text("\(fmt(max(0, c.remaining))) MB")
                        .font(.system(size: 44, weight: .bold))
                        .foregroundColor(c.remaining <= 0 ? .red : .blue)
                    BarView(ratio: monthUsedRatio, color: monthColor)
                    HStack {
                        Text("已用 \(fmt(usedMonth)) MB")
                        Spacer()
                        Text("共 \(fmt(monthly)) MB")
                    }
                    .font(.footnote).foregroundColor(.secondary)
                    Text("本期：\(Calc.fd(c.cyc.start)) – \(Calc.fd(Calc.addDays(c.cyc.next, -1)))")
                        .font(.footnote).foregroundColor(.secondary)
                }
                .card()

                // 今日額度
                VStack(alignment: .leading, spacing: 8) {
                    Text(s.settings.dailyLimitMB > 0 ? "今日固定上限" : "今日動態額度").font(.subheadline.bold()).foregroundColor(.secondary)
                    Text("\(fmt(c.q.quota)) MB")
                        .font(.system(size: 44, weight: .bold))
                        .foregroundColor(.blue)
                    BarView(ratio: todayRatio, color: barColor(todayRatio))
                    HStack {
                        VStack(alignment: .leading) {
                            Text(fmt(c.usedToday)).font(.title2.bold())
                                .foregroundColor(todayRatio > 1 ? .red : .primary)
                            Text("今日已用 MB").font(.footnote).foregroundColor(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .leading) {
                            Text(leftText).font(.title2.bold())
                                .foregroundColor(c.q.leftToday < 0 ? .red : .primary)
                            Text("今日剩餘 MB").font(.footnote).foregroundColor(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.top, 6)
                    Text(tomorrowText).font(.caption).foregroundColor(.secondary)
                }
                .card()

                // 重置倒數
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("距離下次重置").font(.subheadline.bold()).foregroundColor(.secondary)
                        Text("\(Calc.fd(c.cyc.next)) 重置").font(.footnote).foregroundColor(.secondary)
                    }
                    Spacer()
                    Text("\(dl) 天").font(.system(size: 36, weight: .bold)).foregroundColor(.blue)
                }
                .card()

                // 各 App 今日明細
                AppInputCard(model: model)
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { hideKeyboard() }
            }
        }
    }
}

// MARK: - 設定頁

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var monthlyText = ""
    @State private var resetText = ""
    @State private var remainingText = ""
    @State private var limitText = ""
    @State private var msg = ""

    private func fill() {
        let c = model.ctx
        monthlyText = String(model.store.settings.monthlyMB)
        resetText = String(model.store.settings.resetDay)
        let lim = model.store.settings.dailyLimitMB
        limitText = lim > 0 ? plainNum(lim) : ""
        remainingText = String((c.remaining * 100).rounded() / 100)
    }

    private func save() {
        guard let monthly = Double(monthlyText), monthly > 0 else { msg = "❌ 每月流量必須大於 0"; return }
        guard let reset = Int(resetText), (1...31).contains(reset) else { msg = "❌ 重置日必須是 1～31"; return }
        let limT = limitText.trimmingCharacters(in: .whitespaces)
        var limit = 0.0
        if !limT.isEmpty {
            guard let l = Double(limT), l >= 0 else { msg = "❌ 每日上限必須是 0 或正數"; return }
            if l > monthly { msg = "❌ 每日上限不可超過每月流量"; return }
            limit = l
        }
        let remT = remainingText.trimmingCharacters(in: .whitespaces)
        var remaining: Double? = nil
        if !remT.isEmpty {
            guard let r = Double(remT), r >= 0 else { msg = "❌ 剩餘流量不可為負數"; return }
            if r > monthly { msg = "❌ 剩餘流量不可超過每月流量"; return }
            remaining = r
        }
        var s = model.store
        s.settings.monthlyMB = monthly
        s.settings.resetDay = reset
        s.settings.dailyLimitMB = limit
        if let r = remaining {
            let c = makeContext(s)          // 用新的重置日重新計算週期
            s.calibrate(start: c.startStr, next: c.nextStr, real: r)
        }
        model.apply(s)
        fill()
        msg = "✅ 已儲存"
    }

    var body: some View {
        let c = model.ctx
        return Form {
            Section(header: Text("流量方案")) {
                VStack(alignment: .leading) {
                    Text("每月流量（MB，1 GB = 1000 MB）").font(.footnote).foregroundColor(.secondary)
                    TextField("12000", text: $monthlyText).keyboardType(.decimalPad)
                }
                VStack(alignment: .leading) {
                    Text("每月重置日（1～31）").font(.footnote).foregroundColor(.secondary)
                    TextField("25", text: $resetText).keyboardType(.numberPad)
                }
            }
            Section(header: Text("每日流量上限"),
                    footer: Text("留空或填 0：使用動態額度（剩餘流量 ÷ 剩餘天數，每天自動調整）。填入數字：每天上限固定，首頁、警告和通知都改以這個數字為準。")) {
                VStack(alignment: .leading) {
                    Text("每日固定上限（MB）").font(.footnote).foregroundColor(.secondary)
                    TextField("留空 = 動態額度", text: $limitText).keyboardType(.decimalPad)
                }
            }
            Section(header: Text("校正剩餘流量"),
                    footer: Text("App 只能統計它看得到的流量。建議每隔幾天對照電信 App 校正一次；校正不會更動每日紀錄。留空代表不校正。")) {
                VStack(alignment: .leading) {
                    Text("目前剩餘流量（MB，以電信業者顯示為準）").font(.footnote).foregroundColor(.secondary)
                    TextField("", text: $remainingText).keyboardType(.decimalPad)
                }
            }
            Section(header: Text("計算預覽")) {
                if model.store.settings.dailyLimitMB > 0 {
                    Text("目前使用固定上限：每天 \(fmt(c.q.quota)) MB。照這個速度，剩餘流量可撐約 \(fmt(max(0, c.remaining) / c.q.quota)) 天（距離重置還有 \(c.cyc.daysLeft) 天）。")
                        .font(.footnote)
                } else {
                    Text("以今天為準：剩餘 \(c.cyc.daysLeft) 天，今日額度約 \(fmt(c.q.quota)) MB（\(fmt(c.q.startOfDay)) ÷ \(c.cyc.daysLeft)）")
                        .font(.footnote)
                }
            }
            Section {
                Button("儲存") { save() }
                if !msg.isEmpty { Text(msg).font(.footnote) }
            }
            Section(footer: Text("如果今天的用量其實是好幾天累積的（例如很久沒打開 App），可以把今天的數字移到「校正量」。剩餘流量不變，只是不再算成今天用的。")) {
                Button("把今日已用移到校正量（不算今天）") {
                    var s = model.store
                    let c = makeContext(s)
                    if let v = s.days[c.todayStr], v > 0 {
                        s.opening[c.startStr, default: 0] += v
                        s.days.removeValue(forKey: c.todayStr)
                        s.quotas.removeValue(forKey: c.todayStr)
                        model.apply(s)
                        fill()
                        msg = "✅ 已把 \(fmt(v)) MB 移到校正量"
                    } else {
                        msg = "今天還沒有用量可以移動"
                    }
                }
            }
            NotificationSection(model: model)
            BackupSection(model: model, onRestored: { fill() })
        }
        .onAppear { fill() }
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { hideKeyboard() }
            }
        }
    }
}

// MARK: - 入口

struct ContentView: View {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView {
            HomeView(model: model)
                .tabItem { Label("首頁", systemImage: "chart.bar.fill") }
            HistoryView(model: model)
                .tabItem { Label("紀錄", systemImage: "calendar") }
            SettingsView(model: model)
                .tabItem { Label("設定", systemImage: "gearshape.fill") }
        }
        .onAppear {
            let st = model.store.settings
            if st.notifyAlerts || st.dailyReminder {
                NotificationManager.shared.requestAuthorization { _ in }
            }
            NotificationManager.shared.scheduleDailyReminder(enabled: st.dailyReminder, hour: st.reminderHour)
            model.refresh()
            BackgroundRefresh.schedule()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { model.refresh() }
            if phase == .background { BackgroundRefresh.schedule() }
        }
    }
}
