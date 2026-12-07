import Foundation
import Darwin

// MARK: - 讀取系統計數器

/// 行動網路累計位元組（自開機起；ifi_ibytes / ifi_obytes 是 32 位元，約 4GB 會繞回 0）
func cellularBytes() -> UInt64 {
    var total: UInt64 = 0
    var ifaddr: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return 0 }
    defer { freeifaddrs(ifaddr) }
    var ptr: UnsafeMutablePointer<ifaddrs>? = first
    while let p = ptr {
        let name = String(cString: p.pointee.ifa_name)
        if name == "pdp_ip0", let data = p.pointee.ifa_data {
            let d = data.assumingMemoryBound(to: if_data.self).pointee
            total += UInt64(d.ifi_ibytes) + UInt64(d.ifi_obytes)
        }
        ptr = p.pointee.ifa_next
    }
    return total
}

/// 系統開機時間（秒），用來分辨「重開機」與「計數器繞回」
func bootTime() -> Double {
    var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
    var tv = timeval()
    var size = MemoryLayout<timeval>.stride
    guard sysctl(&mib, 2, &tv, &size, nil, 0) == 0 else { return 0 }
    return Double(tv.tv_sec)
}

// MARK: - 資料結構

struct PlanSettings: Codable {
    var monthlyMB: Double = 12000
    var resetDay: Int = 25
    var notifyAlerts: Bool = true      // 用量警告通知
    var dailyReminder: Bool = false    // 每日提醒
    var reminderHour: Int = 21         // 每日提醒時間（小時）
    var dailyLimitMB: Double = 0       // 每日固定上限（MB）；0 代表使用動態額度
    var weeklySummary: Bool = true     // 每週日 21:00 的週總結通知

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        monthlyMB = try c.decodeIfPresent(Double.self, forKey: .monthlyMB) ?? 12000
        resetDay = try c.decodeIfPresent(Int.self, forKey: .resetDay) ?? 25
        notifyAlerts = try c.decodeIfPresent(Bool.self, forKey: .notifyAlerts) ?? true
        dailyReminder = try c.decodeIfPresent(Bool.self, forKey: .dailyReminder) ?? false
        reminderHour = try c.decodeIfPresent(Int.self, forKey: .reminderHour) ?? 21
        dailyLimitMB = try c.decodeIfPresent(Double.self, forKey: .dailyLimitMB) ?? 0
        weeklySummary = try c.decodeIfPresent(Bool.self, forKey: .weeklySummary) ?? true
    }
}

/// 「打開 App 時」記下的流量讀數，關閉時相減得到這次使用量（捷徑自動記錄用）
struct SessionMark: Codable {
    var reading: UInt64
    var boot: Double
    var at: Double      // 開始時間（Unix 秒）
}

struct TrafficStore: Codable {
    var lastReading: UInt64? = nil
    var lastBoot: Double? = nil
    var lastSyncKey: String? = nil         // 上次更新用量是哪一天（"yyyy-MM-dd"）
    var days: [String: Double] = [:]      // "2026-11-29" -> 當天自動統計的 MB
    var settings = PlanSettings()
    var opening: [String: Double] = [:]   // 週期起始日 -> 開始統計前已用／校正量
    var quotas: [String: Double] = [:]    // 日期 -> 當天額度快照
    var appUsage: [String: [String: Double]] = [:]   // 日期 -> { App 名稱: 手動輸入的 MB }（明細）
    var sessions: [String: SessionMark] = [:]   // App 名稱 -> 進行中的記錄
    var lastCum: [String: Double] = [:]    // App 名稱 -> 上次輸入的「設定頁累計」MB
    var sentAlerts: [String] = []          // 已發過的警告通知（"日期#種類"），避免重複通知

    init() {}

    // 舊版（階段 1）資料沒有新欄位，用 decodeIfPresent 讓它仍能讀進來
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lastReading = try c.decodeIfPresent(UInt64.self, forKey: .lastReading)
        lastBoot = try c.decodeIfPresent(Double.self, forKey: .lastBoot)
        lastSyncKey = try c.decodeIfPresent(String.self, forKey: .lastSyncKey)
        days = try c.decodeIfPresent([String: Double].self, forKey: .days) ?? [:]
        settings = try c.decodeIfPresent(PlanSettings.self, forKey: .settings) ?? PlanSettings()
        opening = try c.decodeIfPresent([String: Double].self, forKey: .opening) ?? [:]
        quotas = try c.decodeIfPresent([String: Double].self, forKey: .quotas) ?? [:]
        appUsage = try c.decodeIfPresent([String: [String: Double]].self, forKey: .appUsage) ?? [:]
        sessions = try c.decodeIfPresent([String: SessionMark].self, forKey: .sessions) ?? [:]
        lastCum = try c.decodeIfPresent([String: Double].self, forKey: .lastCum) ?? [:]
        sentAlerts = try c.decodeIfPresent([String].self, forKey: .sentAlerts) ?? []
    }

    // 週期內已用 = 校正量 + 各日用量（日期字串可直接比大小）
    func cycleUsed(start: String, next: String) -> Double {
        var sum = opening[start] ?? 0
        for (k, v) in days where k >= start && k < next { sum += v }
        return sum
    }

    func remaining(start: String, next: String) -> Double {
        return settings.monthlyMB - cycleUsed(start: start, next: next)
    }

    /// 把目前剩餘流量對齊成電信顯示的數字
    mutating func calibrate(start: String, next: String, real: Double) {
        let diff = remaining(start: start, next: next) - real
        opening[start] = (opening[start] ?? 0) + diff
    }
}

enum Persist {
    static let key = "fg_native_store_v1"
    static func load() -> TrafficStore {
        guard let data = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(TrafficStore.self, from: data) else {
            return TrafficStore()
        }
        return s
    }
    static func save(_ s: TrafficStore) {
        if let data = try? JSONEncoder().encode(s) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

// MARK: - 增量統計

struct SyncResult {
    var deltaMB: Double
    var note: String
}

func syncUsage(_ store: inout TrafficStore, todayKey: String) -> SyncResult {
    let now = cellularBytes()
    let boot = bootTime()
    var delta: UInt64 = 0
    var note = ""

    if let last = store.lastReading, let lastBoot = store.lastBoot {
        if abs(boot - lastBoot) > 120 {
            delta = now
            note = "偵測到重開機：重開機前、上次打開 App 之後的流量無法統計，必要時請用設定頁校正。"
        } else if now >= last {
            delta = now - last
        } else {
            delta = now + (UInt64(UInt32.max) + 1 - last)
            note = "計數器繞回，已自動補算。"
        }
    } else {
        note = "首次執行：以目前讀數為起點，從現在開始統計。"
    }

    store.lastReading = now
    store.lastBoot = boot
    let mb = Double(delta) / 1_000_000

    // 距離上次更新幾天？
    var gap = 0
    if let lk = store.lastSyncKey {
        let a = lk.split(separator: "-").compactMap { Int($0) }
        let b = todayKey.split(separator: "-").compactMap { Int($0) }
        if a.count == 3 && b.count == 3 {
            gap = Calc.days(Calc.date(a[0], a[1] - 1, a[2]), Calc.date(b[0], b[1] - 1, b[2]))
        }
    }

    if mb > 0 {
        if gap >= 2 {
            // 超過一天沒更新：不知道是哪一天用的，不能全算在今天，改記成校正量
            let cyc = Calc.cycle(today: Calc.todayUTC(), resetDay: store.settings.resetDay)
            store.opening[Calc.iso(cyc.start), default: 0] += mb
            note += (note.isEmpty ? "" : " ") +
                "已經 \(gap) 天沒更新，這段期間的 \(Int(mb.rounded())) MB 無法分到哪一天，已計入「開始記錄前已用／校正」，不算進今天。"
        } else {
            store.days[todayKey, default: 0] += mb
        }
    }
    store.lastSyncKey = todayKey
    return SyncResult(deltaMB: mb, note: note)
}
