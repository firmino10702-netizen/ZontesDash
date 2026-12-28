import SwiftUI

struct ProbeView: View {
    @StateObject private var probe = BikeProbe()
    @StateObject private var pxc = PXCProbe()
    @ObservedObject private var session = PXCSession.shared
    @StateObject private var wide = WidePortScan()
    @StateObject private var listen = Listen8081()
    @State private var host = "192.168.3.1"
    @State private var copied = false

    var body: some View {
        NavigationStack {
            List {
                Section { LegacyAppVersionBadge(style: .footer) }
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

                Section("เซสชัน PXC เต็มรูปแบบ (ทักทายกับจอ)") {
                    Text("เปิดหน้าเชื่อมต่อ/QR บนจอรถค้างไว้ เกาะ Wi-Fi รถ แล้วกดเริ่มเซสชัน แอปจะตอบทักทายจอครบขั้น (ช่องควบคุม, แนะนำตัว, heartbeat) และรอจอเปิดพอร์ตสื่อ ยังไม่ส่งภาพในเวอร์ชันนี้ สถานะ: \(session.stage)")
                        .font(.footnote).foregroundStyle(.secondary)
                    HStack {
                        Button(session.isRunning ? "เซสชันกำลังวิ่ง…" : "เริ่มเซสชัน PXC") {
                            session.start(host: host)
                        }
                        .disabled(session.isRunning)
                        Spacer()
                        if session.isRunning {
                            Button("หยุด", role: .destructive) { session.stop() }
                        }
                    }
                    if session.isRunning {
                        HStack(spacing: 8) {
                            Circle().fill(session.framesSent > 0 ? Color.green : Color.orange).frame(width: 12, height: 12)
                            Text(session.framesSent > 0 ? "เชื่อมต่อสำเร็จ · เฟรม \(session.framesSent) · คีย์ \(session.keyframesSent) · NAL \(session.lastNALs)" : "กำลังเชื่อมต่อ… \(session.stage)")
                                .font(.headline)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background((session.framesSent > 0 ? Color.green : Color.orange).opacity(0.15))
                        .cornerRadius(10)
                    }
                    if !session.lines.isEmpty {
                        Button("คัดลอกบันทึกเซสชัน PXC") {
                            UIPasteboard.general.string = session.exportText
                        }
                        ForEach(Array(session.lines.reversed().enumerated()), id: \.offset) { _, line in
                            Text(line).font(.caption.monospaced())
                        }
                    }
                }

                Section("สแกนพอร์ตกว้าง (connect อย่างเดียว)") {
                    Text("สแกน \(WidePortScan.ports.count) พอร์ต รวมช่วง EasyConn 10915-10935 และ Yunmo :8200 ไม่ส่งข้อมูลใด ๆ ข้าม :23 เสมอ")
                        .font(.footnote).foregroundStyle(.secondary)
                    HStack {
                        Button(wide.isRunning ? "กำลังสแกน…" : "เริ่มสแกนกว้าง") { wide.start(host: host) }
                            .disabled(wide.isRunning)
                        Spacer()
                        if wide.isRunning { Button("หยุด", role: .destructive) { wide.stop() } }
                    }
                    if !wide.lines.isEmpty {
                        Button("คัดลอกบันทึกสแกนกว้าง") { UIPasteboard.general.string = wide.exportText }
                        ForEach(Array(wide.lines.reversed().enumerated()), id: \.offset) { _, line in
                            Text(line).font(.caption.monospaced())
                        }
                    }
                }
                Section("ฟัง :8081 อย่างเดียว (ไม่ส่งอะไรเลย)") {
                    Text("ต่อเข้าพอร์ต 8081 แล้วเงียบรอข้อมูลจากจอ 20 วินาที ลงบันทึกจำนวนไบต์และ hex 64 ไบต์แรกแบบปิดบัง")
                        .font(.footnote).foregroundStyle(.secondary)
                    HStack {
                        Button(listen.isRunning ? "กำลังฟัง…" : "เริ่มฟัง 8081") { listen.start(host: host) }
                            .disabled(listen.isRunning)
                        Spacer()
                        if listen.isRunning { Button("หยุด", role: .destructive) { listen.stop() } }
                    }
                    if !listen.lines.isEmpty {
                        Button("คัดลอกบันทึกฟัง 8081") { UIPasteboard.general.string = listen.exportText }
                        ForEach(Array(listen.lines.reversed().enumerated()), id: \.offset) { _, line in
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
