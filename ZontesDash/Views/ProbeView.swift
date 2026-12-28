import SwiftUI

struct ProbeView: View {
    @StateObject private var probe = BikeProbe()
    @State private var host = "192.168.3.1"
    @State private var copied = false

    var body: some View {
        NavigationStack {
            List {
                Section("สำรวจพอร์ตจอรถ (อ่านอย่างเดียว)") {
                    TextField("IP จอรถตัวคาดการณ์", text: $host)
                        .keyboardType(.decimalPad)
                        .autocorrectionDisabled()
                    if let wifi = probe.wifi {
                        Text("Wi-Fi เครื่องนี้ \(wifi.addressString)/\(wifi.prefixLength)")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text("ยังไม่พบ Wi-Fi — เกาะ Wi-Fi รถก่อน")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                    HStack {
                        Button(probe.isRunning ? "กำลังสำรวจ…" : "เริ่มสำรวจ") {
                            probe.start(host: host)
                        }
                        .disabled(probe.isRunning)
                        Spacer()
                        if probe.isRunning {
                            Button("หยุด", role: .destructive) { probe.cancel() }
                        }
                    }
                }
                if !probe.results.isEmpty {
                    Section("ผลรายพอร์ต") {
                        ForEach(probe.results) { r in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(r.port.port) · \(r.port.name) — \(r.outcome.label) (\(r.elapsedMs) ms)")
                                    .font(.subheadline)
                                if !r.httpLines.isEmpty {
                                    Text(r.httpLines.joined(separator: "\n"))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                Section("บันทึก") {
                    Button(copied ? "คัดลอกแล้ว" : "คัดลอกบันทึกทั้งหมด") {
                        UIPasteboard.general.string = probe.exportLogText()
                        copied = true
                    }
                    ForEach(probe.log.reversed()) { entry in
                        Text("\(entry.stamp)  \(entry.text)")
                            .font(.caption.monospaced())
                    }
                }
            }
            .navigationTitle("สำรวจจอรถ")
            .onAppear {
                probe.refreshWiFi()
                host = probe.suggestedHost
            }
        }
    }
}
