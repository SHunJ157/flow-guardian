import SwiftUI
import Darwin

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

struct ContentView: View {
    @State private var mb: Double = 0
    var body: some View {
        VStack(spacing: 16) {
            Text("行動網路累計流量").font(.headline)
            Text(String(format: "%.1f MB", mb)).font(.largeTitle).bold()
            Button("重新讀取") { mb = Double(cellularBytes()) / 1_000_000 }
        }
        .padding()
        .onAppear { mb = Double(cellularBytes()) / 1_000_000 }
    }
}