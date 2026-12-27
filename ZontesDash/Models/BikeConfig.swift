import Foundation

/// การตั้งค่าการเชื่อมต่อรถ (ค่า IP/Port และ UUIDs ปรับได้จากหน้า Settings หลังใช้ zt_probe.py สแกนรถจริง)
struct BikeConfig: Codable, Equatable {
    var bikeName: String = "Zontes 368G"
    var wifiSSID: String = ""
    var wifiPassword: String = ""

    /// ปลายทางสตรีมภาพบนจอ TFT (ใส่ค่าจริงหลังแกะโปรโตคอลด้วย tools/zt_probe.py)
    var tftHost: String = "192.168.43.1"
    var tftPort: UInt16 = 8080
    var useUDP: Bool = false

    /// ตั้งค่า H.264 Stream
    var streamWidth: Int32 = 1280
    var streamHeight: Int32 = 720
    var streamFPS: Int = 25
    var streamBitrateMbps: Double = 3.0

    /// ปลายทางกล้อง DVR บน Wi-Fi รถ
    var dvrBaseURL: String = "http://192.168.1.254"

    /// Bluetooth PKE (ต้องใส่คีย์ AES 16 ตัวอักษรจากรถของคุณเอง)
    var bleDeviceNamePrefix: String = "ZONTES"
    var bleServiceUUID: String = ""
    var bleWriteCharUUID: String = ""
    var bleNotifyCharUUID: String = ""
    var pkeAESKey16: String = ""

    /// Tank & ODO
    var tankSizeLiters: Double = 17.0
    var keepAliveWhenLocked: Bool = false
}

struct FuelLogEntry: Codable, Identifiable {
    var id: UUID = UUID()
    var date: Date = Date()
    var odometerKm: Double
    var liters: Double
    var pricePerLiter: Double
    var fullTank: Bool = true
    var note: String = ""

    var totalCost: Double { liters * pricePerLiter }
}

struct MaintenanceItem: Codable, Identifiable {
    var id: UUID = UUID()
    var title: String
    var lastServiceKm: Double
    var intervalKm: Double
    var note: String = ""

    func remainingKm(currentOdo: Double) -> Double {
        (lastServiceKm + intervalKm) - currentOdo
    }
}

struct DVRClip: Identifiable, Hashable {
    var id: String { path }
    let name: String
    let path: String
    let url: URL
    let sizeText: String
}
