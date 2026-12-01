import SwiftUI
import Charts

struct DayPoint: Identifiable {
    let id: String
    let label: String
    let mb: Double
    let over: Bool
}

// 紀錄頁：最近 7 / 30 天的每日用量長條圖，超額的日子用紅色
struct TrendCard: View {
    @ObservedObject var model: AppModel
    @State private var range = 7

    private func points(_ s: TrafficStore) -> [DayPoint] {
        let today = Calc.todayUTC()
        var out: [DayPoint] = []
        for i in stride(from: range - 1, through: 0, by: -1) {
            let d = Calc.addDays(today, -i)
            let key = Calc.iso(d)
            let mb = s.days[key] ?? 0
            let q = s.quotas[key] ?? 0
            out.append(DayPoint(id: key, label: Calc.fd(d), mb: mb, over: q > 0 && mb > q))
        }
        return out
    }

    var body: some View {
        let s = model.store
        let pts = points(s)
        let limit = s.settings.dailyLimitMB
        let avg = pts.reduce(0) { $0 + $1.mb } / Double(max(pts.count, 1))

        return VStack(alignment: .leading, spacing: 8) {
            Text("每日趨勢").font(.subheadline.bold()).foregroundColor(.secondary)
            Picker("範圍", selection: $range) {
                Text("7 天").tag(7)
                Text("30 天").tag(30)
            }
            .pickerStyle(.segmented)

            Chart {
                ForEach(pts) { p in
                    BarMark(x: .value("日期", p.label), y: .value("MB", p.mb))
                        .foregroundStyle(p.over ? Color.red : Color.blue)
                }
                if limit > 0 {
                    RuleMark(y: .value("每日上限", limit))
                        .foregroundStyle(Color.orange)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4]))
                }
            }
            .frame(height: 180)
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) }

            Text("平均每天 \(fmt(avg)) MB" + (limit > 0 ? "・橘色虛線為每日上限 \(fmt(limit)) MB" : "・紅色為超過當天額度"))
                .font(.caption).foregroundColor(.secondary)
        }
        .card()
    }
}
