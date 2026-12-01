import AppIntents
import Foundation

// MARK: - App 選項（名稱必須和 APPS 一致）

enum AppChoice: String, AppEnum {
    case youtube = "YouTube"
    case instagram = "Instagram"
    case tiktok = "TikTok"
    case threads = "Threads"
    case discord = "Discord"
    case safari = "Safari"
    case line = "LINE"

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "App"
    static let caseDisplayRepresentations: [AppChoice: DisplayRepresentation] = [
        .youtube: "YouTube",
        .instagram: "Instagram",
        .tiktok: "TikTok",
        .threads: "Threads",
        .discord: "Discord",
        .safari: "Safari",
        .line: "LINE"
    ]
}

// MARK: - 記錄一段使用的起訖

extension TrafficStore {
    /// 結束一段記錄：現在讀數 − 開始讀數 = 這段期間用的行動流量，歸給該 App
    mutating func endSession(name: String, date: String) {
        guard let m = sessions.removeValue(forKey: name) else { return }
        let nowR = cellularBytes()
        if abs(bootTime() - m.boot) > 120 { return }                       // 中間重開機，作廢
        if Date().timeIntervalSince1970 - m.at > 6 * 3600 { return }       // 超過 6 小時，視為漏掉結束
        let delta: UInt64 = nowR >= m.reading
            ? nowR - m.reading
            : nowR + (UInt64(UInt32.max) + 1 - m.reading)
        let mb = Double(delta) / 1_000_000
        if mb > 0 { appUsage[date, default: [:]][name, default: 0] += mb }
    }

    mutating func startSession(name: String) {
        sessions[name] = SessionMark(reading: cellularBytes(), boot: bootTime(),
                                     at: Date().timeIntervalSince1970)
    }
}

// MARK: - 捷徑動作 1：開／關切換（一個自動化同時勾「已開啟」「已關閉」就夠）

struct ToggleAppSessionIntent: AppIntent {
    static let title: LocalizedStringResource = "切換 App 用量記錄（開始／結束）"
    static let description = IntentDescription("第一次執行開始記錄，下一次執行結束並把期間用量記給這個 App。")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "App") var app: AppChoice

    func perform() async throws -> some IntentResult {
        var s = Persist.load()
        _ = performSync(&s)
        let key = app.rawValue
        let today = Calc.iso(Calc.todayUTC())
        if let m = s.sessions[key], Date().timeIntervalSince1970 - m.at <= 6 * 3600 {
            s.endSession(name: key, date: today)
        } else {
            s.startSession(name: key)     // 沒有進行中的記錄，或已過期 → 重新開始
        }
        Persist.save(s)
        return .result()
    }
}

// MARK: - 捷徑動作 2、3：分開的開始／結束（想要更穩時用）

struct StartAppSessionIntent: AppIntent {
    static let title: LocalizedStringResource = "開始記錄 App 用量"
    static let openAppWhenRun: Bool = false

    @Parameter(title: "App") var app: AppChoice

    func perform() async throws -> some IntentResult {
        var s = Persist.load()
        _ = performSync(&s)
        s.startSession(name: app.rawValue)
        Persist.save(s)
        return .result()
    }
}

struct EndAppSessionIntent: AppIntent {
    static let title: LocalizedStringResource = "結束記錄 App 用量"
    static let openAppWhenRun: Bool = false

    @Parameter(title: "App") var app: AppChoice

    func perform() async throws -> some IntentResult {
        var s = Persist.load()
        _ = performSync(&s)
        s.endSession(name: app.rawValue, date: Calc.iso(Calc.todayUTC()))
        Persist.save(s)
        return .result()
    }
}

// MARK: - 捷徑動作 4：查詢今日是否超額（回傳是／否）

struct CheckQuotaIntent: AppIntent {
    static let title: LocalizedStringResource = "查詢今日流量是否超額"
    static let description = IntentDescription("先更新今天的行動數據用量，再回傳今天是否已超過額度。")
    static let openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        var s = Persist.load()
        _ = performSync(&s)
        Persist.save(s)
        let c = makeContext(s)
        let over = c.usedToday > c.q.quota
        let text = over
            ? "今日已超額 \(fmt(c.usedToday - c.q.quota)) MB（已用 \(fmt(c.usedToday))，額度 \(fmt(c.q.quota))）"
            : "今日還剩 \(fmt(c.q.leftToday)) MB（已用 \(fmt(c.usedToday))，額度 \(fmt(c.q.quota))）"
        return .result(value: over, dialog: IntentDialog(stringLiteral: text))
    }
}
