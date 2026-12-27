import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        NavigationStack {
            Form {
                Section("ข้อมูลรถ & Wi-Fi หน้าปัด") {
                    TextField("ชื่อรถ", text: $store.config.bikeName)
                    TextField("Wi-Fi SSID", text: $store.config.wifiSSID)
                    SecureField("Wi-Fi Password", text: $store.config.wifiPassword)
                    TextField("TFT Host IP", text: $store.config.tftHost)
                        .keyboardType(.numbersAndPunctuation)
                    TextField("TFT Port", value: $store.config.tftPort, format: .number)
                        .keyboardType(.numberPad)
                    Toggle("ส่งสตรีมแบบ UDP", isOn: $store.config.useUDP)
                }

                Section("ตั้งค่า H.264 Stream") {
                    Stepper("FPS: \(store.config.streamFPS)", value: $store.config.streamFPS, in: 10...30, step: 5)
                    HStack {
                        Text("Bitrate: \(String(format: "%.1f", store.config.streamBitrateMbps)) Mbps")
                        Slider(value: $store.config.streamBitrateMbps, in: 1.0...8.0, step: 0.5)
                    }
                    Toggle("รันต่อเมื่อล็อกหน้าจอ (Silent Audio)", isOn: $store.config.keepAliveWhenLocked)
                }

                Section("Bluetooth PKE & DVR") {
                    TextField("คำนำหน้าชื่อ BLE", text: $store.config.bleDeviceNamePrefix)
                    TextField("BLE Service UUID", text: $store.config.bleServiceUUID)
                    TextField("BLE Write Char UUID", text: $store.config.bleWriteCharUUID)
                    TextField("BLE Notify Char UUID", text: $store.config.bleNotifyCharUUID)
                    SecureField("PKE AES-128 Key (16 ตัวอักษร)", text: $store.config.pkeAESKey16)
                    TextField("DVR Base URL", text: $store.config.dvrBaseURL)
                        .keyboardType(.URL)
                }
            }
            .navigationTitle("ตั้งค่าระบบ")
        }
    }
}
