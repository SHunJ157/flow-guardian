import SwiftUI

// MARK: - App 清單（名稱與 PWA 相同，之後匯入備份才對得上）

struct AppInfo {
    let name: String
    let icon: String
}

let APPS: [AppInfo] = [
    AppInfo(name: "YouTube", icon: "▶️"),
    AppInfo(name: "Instagram", icon: "📷"),
    AppInfo(name: "TikTok", icon: "🎵"),
    AppInfo(name: "Threads", icon: "🧵"),
    AppInfo(name: "Discord", icon: "🎮"),
    AppInfo(name: "Safari", icon: "🧭"),
    AppInfo(name: "LINE", icon: "💬")
]

// MARK: - 算式輸入（對應 app.js 的 evalExpr），例如 "1250-1100" → 150；不合法回傳 nil

func evalExpr(_ str: String) -> Double? {
    let s = str.replacingOccurrences(of: ",", with: "")
        .replacingOccurrences(of: "，", with: "")
        .filter { !$0.isWhitespace }
    if s.isEmpty { return 0 }
    let whole = #"^[+-]?[0-9]+(\.[0-9]+)?([+-][0-9]+(\.[0-9]+)?)*$"#
    guard s.range(of: whole, options: .regularExpression) != nil else { return nil }
    guard let re = try? NSRegularExpression(pattern: #"[+-]?[0-9]+(\.[0-9]+)?"#) else { return nil }
    let ns = s as NSString
    var sum = 0.0
    for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
        let term = ns.substring(with: m.range).replacingOccurrences(of: "+", with: "")
        sum += Double(term) ?? 0
    }
    if sum < 0 { return nil }
    return (sum * 100).rounded() / 100
}

/// 150 → "150"；150.5 → "150.5"
func plainNum(_ v: Double) -> String {
    var s = String(format: "%.2f", v)
    while s.contains(".") && (s.hasSuffix("0") || s.hasSuffix(".")) { s.removeLast() }
    return s
}

// MARK: - 明細資料操作

extension TrafficStore {
    mutating func setAppUsage(date: String, name: String, mb: Double) {
        guard name != "__proto__" else { return }
        var apps = appUsage[date] ?? [:]
        if mb > 0 { apps[name] = mb } else { apps.removeValue(forKey: name) }
        if apps.isEmpty { appUsage.removeValue(forKey: date) } else { appUsage[date] = apps }
    }
}

extension TrafficStore {
    /// 輸入「設定 → 行動服務」裡看到的累計值：與上次相減，差額加進今天。
    /// 第一次只記下起點；新值比舊值小代表使用者重置過統計，從 0 重算。
    mutating func applyCumulative(date: String, name: String, cum: Double) {
        guard name != "__proto__" else { return }
        var delta = 0.0
        if let last = lastCum[name] {
            delta = cum >= last ? cum - last : cum
        }
        lastCum[name] = cum
        if delta > 0 {
            var apps = appUsage[date] ?? [:]
            apps[name, default: 0] += delta
            appUsage[date] = apps
        }
    }
}

extension AppModel {
    func applyCumulative(date: String, name: String, cum: Double) {
        var s = store
        s.applyCumulative(date: date, name: name, cum: cum)
        store = s
        Persist.save(store)
    }

    func setAppUsage(date: String, name: String, mb: Double) {
        var s = store
        s.setAppUsage(date: date, name: name, mb: mb)
        store = s
        Persist.save(store)
    }
}

// MARK: - 單一 App 輸入列

struct AppRow: View {
    let icon: String
    let name: String
    let value: Double
    var subtitle: String? = nil
    let onCommit: (Double) -> Void

    @State private var text = ""
    @State private var bad = false
    @FocusState private var focused: Bool

    private func sync() {
        text = value > 0 ? plainNum(value) : ""
        bad = false
    }

    private func commit() {
        guard let v = evalExpr(text) else { bad = true; return }
        bad = false
        text = v > 0 ? plainNum(v) : ""
        if v != value { onCommit(v) }
    }

    var body: some View {
        HStack {
            Text(icon)
                .font(.system(size: 18))
                .frame(width: 34, height: 34)
                .background(Color(.systemFill))
                .cornerRadius(9)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                if let sub = subtitle {
                    Text(sub).font(.caption2).foregroundColor(.secondary)
                }
            }
            Spacer()
            TextField("0", text: $text)
                .keyboardType(.numbersAndPunctuation)   // 有數字、+、-，也有 Return 鍵
                .submitLabel(.done)
                .multilineTextAlignment(.trailing)
                .focused($focused)
                .onSubmit { commit() }
                .frame(width: 84)
                .padding(8)
                .background(Color(.systemBackground))
                .cornerRadius(10)
                .overlay(RoundedRectangle(cornerRadius: 10)
                    .stroke(bad ? Color.red : Color(.separator), lineWidth: 1))
            Text("MB").font(.caption).foregroundColor(.secondary).frame(width: 24, alignment: .leading)
        }
        .onAppear { sync() }
        .onChange(of: value) { _ in if !focused { sync() } }
        .onChange(of: focused) { f in if !f { commit() } }
    }
}

// MARK: - 首頁：各 App 今日明細

struct AppInputCard: View {
    @ObservedObject var model: AppModel
    @AppStorage("fg_input_mode") private var cumulative = true

    var body: some View {
        let c = model.ctx
        let apps = model.store.appUsage[c.todayStr] ?? [:]
        let sum = apps.values.reduce(0, +)
        let other = max(0, c.usedToday - sum)
        let today = c.todayStr
        let lastCum = model.store.lastCum

        return VStack(alignment: .leading, spacing: 6) {
            Text("記錄各 App 流量（MB）").font(.subheadline.bold()).foregroundColor(.secondary)
            Picker("輸入方式", selection: $cumulative) {
                Text("設定頁累計").tag(true)
                Text("直接輸入今日").tag(false)
            }
            .pickerStyle(.segmented)
            .padding(.bottom, 4)

            ForEach(APPS, id: \.name) { a in
                if cumulative {
                    AppRow(icon: a.icon, name: a.name, value: lastCum[a.name] ?? 0,
                           subtitle: "今日 \(fmt(apps[a.name] ?? 0)) MB") { v in
                        model.applyCumulative(date: today, name: a.name, cum: v)
                    }
                } else {
                    AppRow(icon: a.icon, name: a.name, value: apps[a.name] ?? 0) { v in
                        model.setAppUsage(date: today, name: a.name, mb: v)
                    }
                }
                Divider()
            }
            HStack {
                Text("📦")
                    .font(.system(size: 18))
                    .frame(width: 34, height: 34)
                    .background(Color(.systemFill))
                    .cornerRadius(9)
                Text("其他（總量 − 明細）")
                Spacer()
                Text("\(fmt(other)) MB").monospacedDigit()
            }
            if sum > c.usedToday + 1 {
                Text("⚠️ 明細合計（\(fmt(sum)) MB）超過自動統計的今日總量（\(fmt(c.usedToday)) MB）。請確認是否輸入了 Wi-Fi 流量，或到設定頁校正。")
                    .font(.caption).foregroundColor(.orange)
            }
            Text(cumulative
                 ? "到 iPhone「設定 → 行動服務」，把各 App 目前顯示的累計數字填進來（1 GB 請填 1000 MB）。第一次只是記下起點，之後每次填新的累計，差額會自動加進今天。"
                 : "直接填入今天這個 App 用了多少 MB。欄位可輸入算式，例如「今天累計 1250 − 昨天累計 1100」輸入 1250-1100。")
                .font(.caption).foregroundColor(.secondary)
                .padding(.top, 4)
        }
        .card()
    }
}

// MARK: - 紀錄頁

struct HistRow: Identifiable {
    let id: String
    let label: String
    let top: String
    let total: Double
    let quota: Double
    let over: Bool
}

struct HistoryView: View {
    @ObservedObject var model: AppModel

    private let wk = ["日", "一", "二", "三", "四", "五", "六"]

    private func dayLabel(_ d: String) -> String {
        let p = d.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return d }
        let date = Calc.date(p[0], p[1] - 1, p[2])
        let w = Calc.utc.component(.weekday, from: date)
        return "\(p[1])/\(p[2]) 週\(wk[w - 1])"
    }

    var body: some View {
        content(model.ctx)
    }

    private func content(_ c: AppContext) -> some View {
        let s = model.store
        let keys = Set(s.days.keys).union(s.appUsage.keys)
            .filter { $0 >= c.startStr && $0 < c.nextStr }
            .sorted()
        let used = s.cycleUsed(start: c.startStr, next: c.nextStr)
        let avg = used / Double(c.cyc.elapsedDays + 1)
        let opening = s.opening[c.startStr] ?? 0

        var sums: [String: Double] = [:]
        var other = 0.0
        for d in keys {
            let apps = s.appUsage[d] ?? [:]
            for (n, v) in apps { sums[n, default: 0] += v }
            other += max(0, (s.days[d] ?? 0) - apps.values.reduce(0, +))
        }

        var rows: [HistRow] = []
        for d in keys.reversed() {
            let apps = s.appUsage[d] ?? [:]
            let total = s.days[d] ?? 0
            let quota = s.quotas[d] ?? 0
            let top = apps.sorted { $0.value > $1.value }.prefix(2)
                .map { "\($0.key) \(fmt($0.value))" }.joined(separator: "、")
            rows.append(HistRow(id: d, label: dayLabel(d), top: top.isEmpty ? "—" : top,
                                total: total, quota: quota, over: quota > 0 && total > quota))
        }

        return ScrollView {
            VStack(spacing: 14) {
                Text("紀錄").font(.system(size: 34, weight: .bold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)

                // 本期摘要
                VStack(alignment: .leading, spacing: 8) {
                    Text("本期摘要").font(.subheadline.bold()).foregroundColor(.secondary)
                    HStack {
                        VStack(alignment: .leading) {
                            Text(fmt(used)).font(.title.bold())
                            Text("本期已用 MB").font(.footnote).foregroundColor(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .leading) {
                            Text(fmt(avg)).font(.title.bold())
                            Text("平均每天 MB").font(.footnote).foregroundColor(.secondary)
                        }
                        Spacer()
                    }
                    if opening != 0 {
                        Text("其中 \(fmt(opening)) MB 為「開始記錄前已用／校正」，不屬於任何一天。")
                            .font(.caption).foregroundColor(.secondary)
                    }
                }
                .card()

                // 每日趨勢圖
                TrendCard(model: model)

                // 各 App 合計
                VStack(alignment: .leading, spacing: 6) {
                    Text("本期各 App 合計（手動明細）").font(.subheadline.bold()).foregroundColor(.secondary)
                    ForEach(APPS, id: \.name) { a in
                        HStack {
                            Text(a.icon)
                            Text(a.name)
                            Spacer()
                            Text("\(fmt(sums[a.name] ?? 0)) MB").monospacedDigit()
                        }
                        Divider()
                    }
                    HStack {
                        Text("📦")
                        Text("其他")
                        Spacer()
                        Text("\(fmt(other)) MB").monospacedDigit()
                    }
                }
                .card()

                // 每日紀錄
                VStack(alignment: .leading, spacing: 8) {
                    Text("每日紀錄").font(.subheadline.bold()).foregroundColor(.secondary)
                    if rows.isEmpty {
                        Text("本期還沒有記錄。打開 App 後，行動數據用量會自動出現在這裡。")
                            .font(.footnote).foregroundColor(.secondary)
                    }
                    ForEach(rows) { r in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.label).font(.headline)
                                Text(r.top).font(.caption).foregroundColor(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("\(fmt(r.total)) MB").font(.headline).monospacedDigit()
                                    .foregroundColor(r.over ? .red : .primary)
                                Text("額度 \(r.quota > 0 ? fmt(r.quota) : "—")" +
                                     (r.over ? "・超額 \(fmt(r.total - r.quota))" : ""))
                                    .font(.caption).foregroundColor(.secondary)
                            }
                        }
                        Divider()
                    }
                    Text("紅色代表當天總量超過當時的動態額度。")
                        .font(.caption).foregroundColor(.secondary)
                }
                .card()
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
    }
}
