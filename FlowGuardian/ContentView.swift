import SwiftUI
import Darwin

// MARK: - 讀取系統計數器

/// 行動網路累計位元組（自開機起；注意 ifi_ibytes / ifi_obytes 是 32 位元，約 4GB 會繞回 0）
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

/// 系統開機時間（秒）。用來分辨「重開機」與「計數器繞回」
func bootTime() -> Double {
    var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
    var tv = timeval()
    var size = MemoryLayout<timeval>.stride
    guard sysctl(&mib, 2, &tv, &size, nil, 0) == 0 else { return 0 }
    return Double(tv.tv_sec)
}

// MARK: - 資料

struct TrafficStore: Codable {
    var lastReading: UInt64? = nil     // 上次讀到的累計位元組
    var lastBoot: Double? = nil        // 上次記錄時的開機時間
    var days: [String: Double] = [:]   // "2026-11-29" -> 當天自動統計的 MB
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

func dayKey(_ date: Date = Date()) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.calendar = Calendar(identifier: .gregorian)
    f.dateFormat = "yyyy-MM-dd"
    return f.string(from: date)
}

// MARK: - 增量計算

struct SyncResult {
    var deltaMB: Double
    var note: String
}

/// 讀取目前計數器，與上次比較，把新增流量記到今天
func syncUsage(_ store: inout TrafficStore) -> SyncResult {
    let now = cellularBytes()
    let boot = bootTime()
    var delta: UInt64 = 0
    var note = ""

    if let last = store.lastReading, let lastBoot = store.lastBoot {
        if abs(boot - lastBoot) > 120 {
            // 開機時間變了 → 重開機過，計數器從 0 重新開始
            delta = now
            note = "偵測到重開機：重開機前、上次打開 App 之後的流量無法統計，必要時請用設定頁校正。"
        } else if now >= last {
            delta = now - last
        } else {
            // 沒重開機但數字變小 → 32 位元計數器繞回
            delta = now + (UInt64(UInt32.max) + 1 - last)
            note = "計數器繞回，已自動補算。"
        }
    } else {
        note = "首次執行：以目前讀數為起點，從現在開始統計。"
    }

    store.lastReading = now
    store.lastBoot = boot
    let mb = Double(delta) / 1_000_000
    if mb > 0 {
        store.days[dayKey(), default: 0] += mb
    }
    return SyncResult(deltaMB: mb, note: note)
}

// MARK: - 畫面

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var store = Persist.load()
    @State private var rawMB: Double = 0
    @State private var lastDeltaMB: Double = 0
    @State private var note: String = ""

    private var todayMB: Double { store.days[dayKey()] ?? 0 }

    private var recentDays: [(String, Double)] {
        store.days.sorted { $0.key > $1.key }.prefix(7).map { ($0.key, $0.value) }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 6) {
                    Text("今日已用（行動數據）").font(.headline).foregroundColor(.secondary)
                    Text(String(format: "%.1f MB", todayMB))
                        .font(.system(size: 48, weight: .bold))
                    Text(String(format: "這次更新新增 %.1f MB", lastDeltaMB))
                        .font(.footnote).foregroundColor(.secondary)
                }
                .padding(.top, 24)

                if !note.isEmpty {
                    Text(note)
                        .font(.footnote)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.2))
                        .cornerRadius(12)
                }

                Button("重新讀取") { refresh() }
                    .buttonStyle(.borderedProminent)

                VStack(alignment: .leading, spacing: 8) {
                    Text("最近 7 天").font(.headline)
                    if recentDays.isEmpty {
                        Text("還沒有紀錄").foregroundColor(.secondary)
                    }
                    ForEach(recentDays, id: \.0) { item in
                        HStack {
                            Text(item.0)
                            Spacer()
                            Text(String(format: "%.1f MB", item.1)).monospacedDigit()
                        }
                        Divider()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(String(format: "系統累計讀數（自開機）：%.1f MB", rawMB))
                    .font(.footnote).foregroundColor(.secondary)
            }
            .padding()
        }
        .onAppear { refresh() }
        .onChange(of: scenePhase) { phase in
            if phase == .active { refresh() }
        }
    }

    private func refresh() {
        var s = store
        let r = syncUsage(&s)
        store = s
        Persist.save(s)
        rawMB = Double(cellularBytes()) / 1_000_000
        lastDeltaMB = r.deltaMB
        note = r.note
    }
}
