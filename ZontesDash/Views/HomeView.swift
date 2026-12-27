import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var store: AppStore
    @State private var showScanner = false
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
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showScanner = true
                    } label: {
                        Image(systemName: "qrcode.viewfinder")
                    }
                }
            }
            .sheet(isPresented: $showScanner) {
                QRScannerSheet { code in
                    if store.applyScannedQR(code) {
                        scanBanner = "บันทึก Wi-Fi: \(store.config.wifiSSID)"
                    } else {
                        scanBanner = "อ่าน QR ได้ แต่รูปแบบยังไม่ตรง: \(code.prefix(40))"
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
                    .fill(store.wifi.isConnected ? Color.green : Color.secondary)
                    .frame(width: 10, height: 10)
            }

            if let scanBanner {
                Text(scanBanner)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Wi-Fi: \(store.config.wifiSSID.isEmpty ? "ยังไม่ได้ตั้งค่า" : store.config.wifiSSID)")
                Text("สถานะ Wi-Fi: \(store.wifi.wifiStatus)")
                Text("ปลายทาง: \(store.config.tftHost):\(store.config.tftPort) (\(store.config.useUDP ? "UDP" : "TCP"))")
                Text("สตรีม: \(store.wifi.streamStatus)")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)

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
