import Foundation

// 流量計算（對應 calc.js，純函式，不碰畫面）

struct Cycle {
    let start: Date
    let next: Date
    let today: Date
    let daysLeft: Int      // 含今天
    let cycleDays: Int
    let elapsedDays: Int
}

struct Quota {
    let quota: Double
    let leftToday: Double
    let startOfDay: Double
}

enum Calc {
    static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private static let isoFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// m 為 0～11，可溢位（例如 12 代表明年一月、-1 代表去年十二月）
    static func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
        let total = y * 12 + m
        var yy = total / 12
        var mm = total % 12
        if mm < 0 { mm += 12; yy -= 1 }
        var comps = DateComponents()
        comps.year = yy
        comps.month = mm + 1
        comps.day = d
        return utc.date(from: comps) ?? Date()
    }

    static func daysInMonth(_ y: Int, _ m: Int) -> Int {
        return utc.range(of: .day, in: .month, for: date(y, m, 1))?.count ?? 30
    }

    /// 某月的重置日；該月沒有 31 日等情況，改用該月最後一天
    static func resetDate(_ y: Int, _ m: Int, _ resetDay: Int) -> Date {
        let first = date(y, m, 1)
        let c = utc.dateComponents([.year, .month], from: first)
        let yy = c.year!
        let mm = c.month! - 1
        return date(yy, mm, min(resetDay, daysInMonth(yy, mm)))
    }

    static func days(_ a: Date, _ b: Date) -> Int {
        return Int((b.timeIntervalSince(a) / 86400).rounded())
    }

    static func addDays(_ d: Date, _ n: Int) -> Date {
        return d.addingTimeInterval(Double(n) * 86400)
    }

    static func cycle(today: Date, resetDay: Int) -> Cycle {
        let c = utc.dateComponents([.year, .month, .day], from: today)
        let y = c.year!
        let m = c.month! - 1
        var start = resetDate(y, m, resetDay)
        let next: Date
        if today >= start {
            next = resetDate(y, m + 1, resetDay)
        } else {
            next = start
            start = resetDate(y, m - 1, resetDay)
        }
        return Cycle(start: start, next: next, today: today,
                     daysLeft: days(today, next),
                     cycleDays: days(start, next),
                     elapsedDays: days(start, today))
    }

    /// remainingMB：目前實際剩餘（已扣掉今天用掉的）
    /// 今日額度 = 今天開始時的剩餘 ÷ 剩餘天數（含今天）
    static func quota(remainingMB: Double, usedToday: Double, daysLeft: Int) -> Quota {
        let startOfDay = max(0, remainingMB + usedToday)
        let q = startOfDay / Double(max(daysLeft, 1))
        return Quota(quota: q, leftToday: q - usedToday, startOfDay: startOfDay)
    }

    /// 以手機本地日期當作「今天」，轉成 UTC 午夜（和 PWA 做法相同）
    static func todayUTC() -> Date {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return date(c.year!, c.month! - 1, c.day!)
    }

    static func iso(_ d: Date) -> String { isoFormatter.string(from: d) }

    /// 例如 "11/29"
    static func fd(_ d: Date) -> String {
        let c = utc.dateComponents([.month, .day], from: d)
        return "\(c.month!)/\(c.day!)"
    }
}
