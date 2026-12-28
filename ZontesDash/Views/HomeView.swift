import SwiftUI
import UIKit

struct HomeView: View {
    @EnvironmentObject private var store: AppStore
    @ObservedObject private var pxc = PXCSession.shared
    @State private var showScanner = false
    @State private var showEventLog = false
    @State private var scanBanner: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    connectionCard
                    bleControlCard
                    dvrCard
                }
                .padding()
            }
            .navigationTitle(store.config.bikeName)
            .onAppear { store.wifi.refreshLocalIP() }
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    store.wifi.refreshLocalIP()
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showEventLog = true
                    } label: {
                        Image(systemName: "doc.text.magnifyingglass")
                    }
                    Button {
                        showScanner = true
                    } label: {
                        Image(systemName: "qrcode.viewfinder")
                    }
                }
            }
            .sheet(isPresented: $showEventLog) {
                EventLogView()
            }
            .sheet(isPresented: $showScanner) {
                QRScannerSheet { code in
                    if store.applyScannedQR(code) {
                        scanBanner = store.lastRawQRFields.isEmpty
                            ? "บันทึก Wi-Fi รถแล้ว"
                            : "เก็บโครงสร้าง QR แล้ว ดูในการ์ด TFT"
                    } else {
                        scanBanner = "อ่าน QR ได้ แต่รูปแบบยังไม่ตรง (ความยาว \(code.count) ตัว)"
                    }
                }
            }
        }
    }

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("เชื่อมต่อหน้าปัด TFT", systemImage: "wifi")
                    .font(.headline)
                Spacer()
                Circle()
                    .fill(pxc.framesSent > 0 ? Color.green : Color.secondary)
                    .frame(width: 10, height: 10)
            }
            HStack(spacing: 8) {
                Circle().fill(pxc.framesSent > 0 ? Color.green : (pxc.isRunning ? Color.orange : Color.gray)).frame(width: 12, height: 12)
                Text(pxc.framesSent > 0 ? "เชื่อมต่อสำเร็จ · ส่งภาพแล้ว \(pxc.framesSent) เฟรม" : (pxc.isRunning ? "กำลังเชื่อมต่อ… \(pxc.stage)" : "ยังไม่เชื่อมต่อจอ"))
                    .font(.headline)
            }
            Button(pxc.isRunning ? "หยุดเซสชันจอ" : "เชื่อมต่อจอเลย") {
                if pxc.isRunning { pxc.stop() } else { pxc.start(host: store.config.tftHost) }
            }
            .buttonStyle(.borderedProminent)

            if let scanBanner {
                Text(scanBanner)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Wi-Fi: \(store.config.wifiSSID.isEmpty ? "ยังไม่ได้ตั้งค่า" : "ตั้งค่าแล้ว (ปิดบังชื่อ)")")
                Text("สถานะ Wi-Fi: \(store.wifi.wifiStatus)")
                Text("ปลายทาง: \(store.config.tftHost):\(store.config.tftPort) (\(store.config.useUDP ? "UDP" : "TCP"))")
                Text("สตรีม: \(store.wifi.streamStatus)")
                Text("IP Wi-Fi เครื่องนี้: \(store.wifi.localWiFiIP)")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)

            if !store.lastRawQRFields.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(store.lastRawQRFields.enumerated()), id: \.offset) { index, field in
                        Text("QR [\(index)] \(field.isEmpty ? "(ว่าง)" : "• \(field.count) ตัว")")
                            .font(.system(.caption, design: .monospaced))
                    }
                }
            }

            HStack(spacing: 10) {
                Button {
                    store.wifi.copyPasswordAndOpenWiFiSettings(ssid: store.config.wifiSSID, password: store.config.wifiPassword)
                } label: {
                    Label("ก๊อปรหัส & เปิด Wi-Fi", systemImage: "wifi.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button {
                    store.toggleStreamConnection()
                } label: {
                    Label(store.wifi.isConnected ? "หยุดสตรีม" : "เปิดสตรีม", systemImage: store.wifi.isConnected ? "stop.fill" : "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(store.wifi.isConnected ? .red : .orange)
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var bleControlCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("ควบคุมรถ BLE (PKE)", systemImage: "key.radiowaves.forward.fill")
                    .font(.headline)
                Spacer()
                Text(store.ble.connectedDeviceName ?? "ยังไม่เชื่อม")
                    .font(.caption)
                    .foregroundStyle(store.ble.connectedDeviceName == nil ? Color.secondary : Color.green)
            }

            Text(store.ble.stateText)
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle("สแกน BLE ทั้งหมด (Debug)", isOn: $store.ble.scanAll)
                .font(.caption)

            ForEach(store.ble.discoveredDevices.prefix(8)) { device in
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(device.name)  RSSI \(device.rssi)")
                        .font(.caption)
                    if !device.manufacturerHex.isEmpty {
                        Text("mfr \(device.manufacturerHex)")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(Color.secondary)
                    }
                }
            }

            HStack(spacing: 10) {
                Button {
                    store.ble.startScan(
                        prefix: store.config.bleDeviceNamePrefix,
                        serviceUUID: store.config.bleServiceUUID,
                        writeUUID: store.config.bleWriteCharUUID,
                        notifyUUID: store.config.bleNotifyCharUUID
                    )
                } label: {
                    Label("ค้นหา BLE", systemImage: "magnifyingglass")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button {
                    // Placeholder byte frame: เปลี่ยนเป็นคำสั่งจริงของ PKE หลังแกะโปรโตคอล
                    store.ble.sendRawCommand(Data([0xAA, 0x55, 0x01, 0x00]), aesKey16: store.config.pkeAESKey16)
                } label: {
                    Label("ทดสอบคำสั่ง", systemImage: "bolt.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(store.ble.connectedDeviceName == nil)
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var dvrCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("กล้องติดรถ DVR", systemImage: "video.fill")
                    .font(.headline)
                Spacer()
                if store.dvr.isLoading {
                    ProgressView()
                }
            }

            Text(store.dvr.statusText)
                .font(.caption)
                .foregroundStyle(.secondary)

            Button {
                Task {
                    await store.dvr.fetchClipList(baseURLString: store.config.dvrBaseURL)
                }
            } label: {
                Label("โหลดรายการคลิปจาก DVR", systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            ForEach(store.dvr.clips.prefix(5)) { clip in
                HStack {
                    Image(systemName: "film")
                        .foregroundStyle(.orange)
                    Text(clip.name)
                        .font(.subheadline)
                        .lineLimit(1)
                    Spacer()
                    Text(clip.sizeText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}
