import CommonCrypto
import CoreBluetooth
import Foundation

struct DiscoveredBLEDevice: Identifiable {
    let id: UUID
    let name: String
    let rssi: Int
    let serviceUUIDs: [String]
    let manufacturerHex: String
}

/// จัดการ Bluetooth Low Energy สำหรับระบบ PKE (ล็อก/ปลดล็อก/เบาะ/ฝาถัง) และสแกนเซ็นเซอร์ TPMS
@MainActor
final class ZontesBLEManager: NSObject, ObservableObject {
    @Published var stateText: String = "รอเปิด Bluetooth"
    @Published var discoveredNames: [String] = []
    @Published var discoveredDevices: [DiscoveredBLEDevice] = []
    @Published var scanAll: Bool = true
    @Published var connectedDeviceName: String?
    @Published var frontTireBar: Double?
    @Published var rearTireBar: Double?

    private var central: CBCentralManager!
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var activePeripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var targetPrefix: String = "ZONTES"
    private var targetServiceUUID: CBUUID?
    private var targetWriteUUID: CBUUID?
    private var targetNotifyUUID: CBUUID?

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
    }

    func startScan(prefix: String, serviceUUID: String, writeUUID: String, notifyUUID: String) {
        targetPrefix = prefix.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        targetServiceUUID = CBUUID(safeString: serviceUUID)
        targetWriteUUID = CBUUID(safeString: writeUUID)
        targetNotifyUUID = CBUUID(safeString: notifyUUID)

        guard central.state == .poweredOn else {
            stateText = "กรุณาเปิด Bluetooth ก่อน"
            return
        }

        discoveredNames.removeAll()
        discoveredDevices.removeAll()
        peripherals.removeAll()
        stateText = scanAll ? "กำลังสแกน BLE ทั้งหมด..." : "กำลังค้นหาอุปกรณ์..."
        EventLogger.shared.log("เริ่มสแกน BLE (scanAll=\(scanAll))")
        let filter = scanAll ? nil : targetServiceUUID.map { [$0] }
        central.scanForPeripherals(withServices: filter, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    func stopScan() {
        central.stopScan()
        if connectedDeviceName == nil {
            stateText = "หยุดค้นหาแล้ว"
        }
    }

    /// ส่งคำสั่งดิบไปยัง Characteristic ของรถ (ใส่ frame หลังแกะโปรโตคอล PKE ของรถคุณ)
    func sendRawCommand(_ payload: Data, aesKey16: String) {
        guard let peripheral = activePeripheral, let char = writeCharacteristic else {
            stateText = "ยังไม่ได้เชื่อม BLE Characteristic"
            return
        }

        let finalData: Data
        if aesKey16.count == 16, let keyData = aesKey16.data(using: .utf8),
           let encrypted = aes128ECBEncrypt(data: payload, key: keyData) {
            finalData = encrypted
        } else {
            finalData = payload
        }

        let type: CBCharacteristicWriteType = char.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        peripheral.writeValue(finalData, for: char, type: type)
    }

    /// AES-128 Helper (ปรับโหมดเป็น CBC/ECB ตามผลการแกะแพ็กเก็ต PKE จริงของรุ่นรถ)
    private func aes128ECBEncrypt(data: Data, key: Data) -> Data? {
        guard key.count == kCCKeySizeAES128 else { return nil }
        let outLength = data.count + kCCBlockSizeAES128
        var outBytes = [UInt8](repeating: 0, count: outLength)
        var bytesEncrypted = 0

        let status = data.withUnsafeBytes { dataPtr in
            key.withUnsafeBytes { keyPtr in
                CCCrypt(
                    CCOperation(kCCEncrypt),
                    CCAlgorithm(kCCAlgorithmAES),
                    CCOptions(kCCOptionPKCS7Padding | kCCOptionECBMode),
                    keyPtr.baseAddress, kCCKeySizeAES128,
                    nil,
                    dataPtr.baseAddress, data.count,
                    &outBytes, outLength,
                    &bytesEncrypted
                )
            }
        }
        guard status == kCCSuccess else { return nil }
        return Data(bytes: outBytes, count: bytesEncrypted)
    }
}

extension ZontesBLEManager: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            switch central.state {
            case .poweredOn: stateText = "Bluetooth พร้อมใช้งาน"
            case .poweredOff: stateText = "Bluetooth ปิดอยู่"
            case .unauthorized: stateText = "ไม่ได้รับสิทธิ์ Bluetooth"
            default: stateText = "Bluetooth สถานะ \(central.state.rawValue)"
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let name = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
        let serviceUUIDs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?.map(\.uuidString) ?? []
        let manufacturerHex = (advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data)?
            .map { String(format: "%02X", $0) }.joined() ?? ""

        Task { @MainActor in
            if !scanAll && name.isEmpty { return }
            let device = DiscoveredBLEDevice(
                id: peripheral.identifier,
                name: name.isEmpty ? "(ไม่มีชื่อ)" : name,
                rssi: RSSI.intValue,
                serviceUUIDs: serviceUUIDs,
                manufacturerHex: manufacturerHex
            )
            if let index = discoveredDevices.firstIndex(where: { $0.id == device.id }) {
                discoveredDevices[index] = device
            } else {
                discoveredDevices.append(device)
                EventLogger.shared.log("เจอ BLE: \(device.name) RSSI=\(device.rssi) services=\(serviceUUIDs.joined(separator: ",")) mfr=\(manufacturerHex)")
            }
            discoveredDevices.sort { $0.rssi > $1.rssi }
            if !name.isEmpty && !discoveredNames.contains(name) {
                discoveredNames.append(name)
            }
            peripherals[peripheral.identifier] = peripheral
            if !scanAll && !targetPrefix.isEmpty && name.uppercased().contains(targetPrefix) {
                activePeripheral = peripheral
                peripheral.delegate = self
                central.stopScan()
                stateText = "กำลังเชื่อมต่อ \(name)..."
                central.connect(peripheral, options: nil)
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            connectedDeviceName = peripheral.name ?? "Zontes BLE"
            stateText = "เชื่อมต่อ \(connectedDeviceName ?? "") แล้ว"
            EventLogger.shared.log("เชื่อม BLE สำเร็จ: \(connectedDeviceName ?? "")")
            peripheral.discoverServices(targetServiceUUID.map { [$0] })
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            connectedDeviceName = nil
            writeCharacteristic = nil
            stateText = "ตัดการเชื่อมต่อ BLE แล้ว"
        }
    }
}

extension ZontesBLEManager: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let services = peripheral.services else { return }
        for service in services {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let chars = service.characteristics else { return }
        Task { @MainActor in
            for char in chars {
                if let targetWriteUUID, char.uuid == targetWriteUUID {
                    writeCharacteristic = char
                } else if writeCharacteristic == nil && (char.properties.contains(.write) || char.properties.contains(.writeWithoutResponse)) {
                    writeCharacteristic = char
                }
                if let targetNotifyUUID, char.uuid == targetNotifyUUID {
                    peripheral.setNotifyValue(true, for: char)
                } else if char.properties.contains(.notify) {
                    peripheral.setNotifyValue(true, for: char)
                }
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value, !data.isEmpty else { return }
        // จุดต่อสำหรับถอดรหัส Notification จาก PKE / TPMS ของรุ่นรถจริง
        Task { @MainActor in
            let hex = data.map { String(format: "%02X", $0) }.joined(separator: " ")
            stateText = "รับข้อมูล BLE: \(hex.prefix(24))"
        }
    }
}

private extension CBUUID {
    convenience init?(safeString: String) {
        let trimmed = safeString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, UUID(uuidString: trimmed) != nil || trimmed.count == 4 || trimmed.count == 8 else {
            return nil
        }
        self.init(string: trimmed)
    }
}
