import Foundation
import SwiftUI

/// ตัวจัดการสถานะกลางของแอป + บันทึกข้อมูลลง App Group UserDefaults (แชร์ค่ากับ Broadcast Extension ได้)
@MainActor
final class AppStore: ObservableObject {
    private let suiteName = "group.local.zontesdash"
    private let configKey = "bike_config_v1"
    private let fuelKey = "fuel_logs_v1"
    private let maintenanceKey = "maintenance_v1"
    private let odoKey = "current_odo_v1"

    @Published var config: BikeConfig {
        didSet { save(config, key: configKey) }
    }
    @Published var fuelLogs: [FuelLogEntry] {
        didSet { save(fuelLogs, key: fuelKey) }
    }
    @Published var maintenanceItems: [MaintenanceItem] {
        didSet { save(maintenanceItems, key: maintenanceKey) }
    }
    @Published var lastRawQR: String = ""
    @Published var lastRawQRFields: [String] = []
    @Published var currentOdometerKm: Double {
        didSet { defaults.set(currentOdometerKm, forKey: odoKey) }
    }

    let wifi = DashWiFiManager()
    var ble = ZontesBLEManager()
    let dvr = DVRClient()
    var location = LocationHUDManager()
    let encoder = H264StreamEncoder()
    private let keepAlive = BackgroundKeepAlive()

    private var defaults: UserDefaults {
        UserDefaults(suiteName: suiteName) ?? .standard
    }

    init() {
        let storeDefaults = UserDefaults(suiteName: "group.local.zontesdash") ?? .standard
        var loadedConfig = Self.load(BikeConfig.self, from: storeDefaults, key: "bike_config_v1") ?? BikeConfig()
        // ย้ายค่าตัวอย่างเก่า 192.168.43.1 (ผิดวงรถจริง) ไปวงที่พิสูจน์แล้ว 192.168.3.x
        if loadedConfig.tftHost == "192.168.43.1" { loadedConfig.tftHost = "192.168.3.1" }
        if loadedConfig.dvrBaseURL.contains("192.168.1.254") { loadedConfig.dvrBaseURL = "http://192.168.3.1" }
        self.config = loadedConfig
        self.fuelLogs = Self.load([FuelLogEntry].self, from: storeDefaults, key: "fuel_logs_v1") ?? []
        self.maintenanceItems = Self.load([MaintenanceItem].self, from: storeDefaults, key: "maintenance_v1") ?? [
            MaintenanceItem(title: "น้ำมันเครื่อง", lastServiceKm: 0, intervalKm: 3000),
            MaintenanceItem(title: "น้ำมันเฟืองท้าย", lastServiceKm: 0, intervalKm: 6000),
            MaintenanceItem(title: "ไส้กรองอากาศ", lastServiceKm: 0, intervalKm: 10000),
            MaintenanceItem(title: "สายพานขับเคลื่อน", lastServiceKm: 0, intervalKm: 20000)
        ]
        self.currentOdometerKm = storeDefaults.double(forKey: "current_odo_v1")

        encoder.onEncodedAU = { [weak self] au in
            let nalData = au.annexBData
            guard let self else { return }
            Task { @MainActor in
                // จุดต่อสำหรับแปะ TFT Frame Header ก่อนส่งจริง (แก้ตามผลจาก tools/zt_probe.py)
                self.wifi.sendPacket(nalData)
            }
        }
    }

    /// Parse QR format ทั้งแบบมาตรฐาน WIFI:T:WPA;S:SSID;P:PASS;; และแบบ JSON ทั่วไป
    func applyScannedQR(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        lastRawQR = ""
        // บันทึกเฉพาะโครงสร้าง ไม่ลงค่า QR ดิบ (v1.5)
        EventLogger.shared.log("สแกน QR: \(Self.describeQR(trimmed))")
        // QR ลิงก์ Carbit: มี ssid/pwd/DVR/machinetype อยู่ในพารามิเตอร์
        if let comps = URLComponents(string: trimmed),
           let items = comps.queryItems,
           let ssid = items.first(where: { $0.name == "ssid" })?.value, !ssid.isEmpty {
            config.wifiSSID = ssid
            config.wifiPassword = items.first(where: { $0.name == "pwd" })?.value ?? ""
            let dvr = items.first(where: { $0.name == "DVR" })?.value ?? "?"
            let machine = items.first(where: { $0.name == "machinetype" })?.value ?? "?"
            EventLogger.shared.log("QR Carbit: ตั้งค่า Wi-Fi แล้ว DVR=\(dvr) machinetype=\(machine)")
            lastRawQRFields = []
            return true
        }
        // รูปแบบเฉพาะจอ Zontes: ช่องคั่นด้วยเซมิโคลอน (รถจริงเจอ 10 ช่อง มีช่องว่างปน) เก็บดิบแยกช่อง
        var parts = trimmed.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        if parts.count > 1, parts.last?.isEmpty == true { parts.removeLast() }
        if parts.count == 10, !trimmed.hasPrefix("WIFI:") {
            lastRawQRFields = parts
            EventLogger.shared.log("QR เซมิโคลอน 10 ช่อง ความยาว: \(parts.map { String($0.count) }.joined(separator: ","))")
            return true
        }
        lastRawQRFields = []
        // QR คีย์ PKE: ข้อความ 16 ตัวล้วน เก็บเข้าช่องคีย์โดยไม่ลงบันทึกค่า
        if trimmed.count == 16, trimmed.allSatisfy({ $0.isLetter || $0.isNumber }) {
            config.pkeAESKey16 = trimmed
            EventLogger.shared.log("QR คีย์ PKE: รับแล้ว 16 ตัว (ไม่ลงค่า)")
            return true
        }
        if trimmed.hasPrefix("WIFI:") {
            let ssid = Self.extractField(prefix: "S:", in: trimmed)
            let pass = Self.extractField(prefix: "P:", in: trimmed)
            if let ssid, !ssid.isEmpty {
                config.wifiSSID = ssid
                config.wifiPassword = pass ?? ""
                EventLogger.shared.log("QR Wi-Fi มาตรฐาน: ตั้งค่าแล้ว")
                return true
            }
        }
        if let data = trimmed.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let ssid = (json["ssid"] ?? json["SSID"] ?? json["wifiName"]) as? String {
                config.wifiSSID = ssid
                config.wifiPassword = (json["password"] ?? json["pwd"] ?? json["wifiPwd"]) as? String ?? ""
                if let ip = json["ip"] as? String { config.tftHost = ip }
                if let port = json["port"] as? Int { config.tftPort = UInt16(clamping: port) }
                return true
            }
        }
        return false
    }

    func toggleStreamConnection() {
        if wifi.isConnected {
            encoder.stop()
            wifi.disconnectStreamSocket()
            keepAlive.stop()
        } else {
            if config.keepAliveWhenLocked {
                keepAlive.start()
            }
            try? encoder.reconfigureAndStart(H264StreamConfig(width: config.streamWidth, height: config.streamHeight, fps: Int32(config.streamFPS), bitrateBps: Int(config.streamBitrateMbps * 1_000_000)))
            wifi.refreshLocalIP()
            if let ip = EventLogger.wifiIPv4Address() {
                let octets = ip.split(separator: ".")
                if octets.count == 4 {
                    let gateway = "\(octets[0]).\(octets[1]).\(octets[2]).1"
                    if config.tftHost != gateway {
                        EventLogger.shared.log("IP จอรถตัวคาดการณ์จากวง Wi-Fi: \(gateway) (เดิม \(config.tftHost))")
                        config.tftHost = gateway
                    }
                }
            }
            wifi.connectStreamSocket(host: config.tftHost, port: config.tftPort, useUDP: config.useUDP)
        }
    }

    var averageKmPerLiter: Double? {
        let sorted = fuelLogs.filter(\.fullTank).sorted { $0.odometerKm < $1.odometerKm }
        guard sorted.count >= 2 else { return nil }
        let distance = sorted.last!.odometerKm - sorted.first!.odometerKm
        let totalLiters = sorted.dropFirst().reduce(0) { $0 + $1.liters }
        guard distance > 0, totalLiters > 0 else { return nil }
        return distance / totalLiters
    }

    private func save<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }

    private static func load<T: Decodable>(_ type: T.Type, from defaults: UserDefaults, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func describeQR(_ raw: String) -> String {
        if let comps = URLComponents(string: raw), let items = comps.queryItems, !items.isEmpty {
            let keys = items.map { "\($0.name)(\($0.value?.count ?? 0))" }.joined(separator: ",")
            return "ชนิด URL/Carbit พารามิเตอร์: \(keys)"
        }
        if let data = raw.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let keys = json.keys.sorted().map { key -> String in
                if key == "type", let v = json[key] as? String { return "type=\(v)" }
                return "\(key)(\(String(describing: json[key] ?? "").count))"
            }.joined(separator: ",")
            return "ชนิด JSON คีย์: \(keys)"
        }
        let parts = raw.split(separator: ";", omittingEmptySubsequences: false)
        if parts.count > 1 {
            return "ชนิดเซมิโคลอน \(parts.count) ช่อง ความยาว: \(parts.map { String($0.count) }.joined(separator: ","))"
        }
        return "ชนิดไม่รู้จัก ความยาว \(raw.count) ตัว"
    }

    private static func extractField(prefix: String, in source: String) -> String? {
        guard let start = source.range(of: prefix)?.upperBound else { return nil }
        let remainder = source[start...]
        if let end = remainder.firstIndex(of: ";") {
            return String(remainder[..<end])
        }
        return String(remainder)
    }
}
