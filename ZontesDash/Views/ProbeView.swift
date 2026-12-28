import SwiftUI

struct ProbeView: View {
    @StateObject private var probe = BikeProbe()
    @StateObject private var pxc = PXCProbe()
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
                Section("เคาะจอ PXC :10930 (ฟังอย่างเดียว)") {
                    Text("เปิดหน้าเชื่อมต่อ/QR บนจอรถค้างไว้ เกาะ Wi-Fi รถ แล้วกดเคาะจอ แอปจะเปิดพอร์ตฟัง 10920-10922 ส่ง probe ไปจอ และรอจอต่อกลับ ไม่ส่งคำสั่งควบคุมใด ๆ")
                        .font(.footnote).foregroundStyle(.secondary)
                    HStack {
                        Button(pxc.isRunning ? "กำลังเคาะ/ฟัง…" : "เคาะจอ PXC") {
                            pxc.start(host: host)
                        }
                        .disabled(pxc.isRunning)
                        Spacer()
                        if pxc.isRunning {
                            Button("หยุด", role: .destructive) { pxc.stop() }
                        }
                    }
                    if !pxc.lines.isEmpty {
                        Button("คัดลอกบันทึก PXC") {
                            UIPasteboard.general.string = pxc.exportText
                        }
                        ForEach(Array(pxc.lines.reversed().enumerated()), id: \.offset) { _, line in
                            Text(line).font(.caption.monospaced())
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
