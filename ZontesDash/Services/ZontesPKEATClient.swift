//
//  ZontesPKEATClient.swift
//  ZontesDash — BLE PKE ASCII Frame Client (*BT,...# / *AT,...#)
//  รองรับเฉพาะคำสั่งที่ยืนยันจากบันทึกจริง:
//    1) *BT,<PKE>,10,001,7#  -> *AT,<PKE>,10,001,7,1#
//    2) *BT,<PKE>,10,008#    -> *AT,<PKE>,10,008,<hex8>,<val1>,<val2>#
//  ปุ่มควบคุม (ล็อก/ปลดล็อก/เบาะ/ฝาถัง) ปิดใช้งานไว้ทั้งหมดจนกว่าจะจับรหัสคำสั่งจริงได้ (ห้ามเดา)
//

import Foundation
import SwiftUI
import CoreBluetooth
import Security

// MARK: - 1. Verified AT Frame Models

public struct ZontesATFrame: Equatable, Identifiable {
    public let id = UUID()
    public let prefix: String        // "*AT" หรือ "*BT"
    public let pkeID: String         // ค่า <PKE> ที่มากับเฟรม
    public let group: String         // เช่น "10"
    public let command: String       // เช่น "001", "008"
    public let arguments: [String]   // ช่องถัดจาก command

    /// แสดงผลใน log แบบปิดบัง <PKE> เพื่อไม่ให้ข้อมูลระบุรถหลุด
    public var redactedSummary: String {
        let argPart = arguments.isEmpty ? "" : "," + arguments.joined(separator: ",")
        return "\(prefix),<PKE>,\(group),\(command)\(argPart)#"
    }
}

public struct ZontesPKEQuery10008Result: Equatable {
    public let hex8: String          // ค่า <hex8> 8 ตัวอักษร (4 ไบต์) ที่รถตอบกลับมา
    public let rawField1: String     // เช่น "124" (รอเทียบค่าจริงที่รถก่อนฟันธงว่าเป็นแรงดัน 12.4V)
    public let rawField2: String     // เช่น "1" (รอเทียบสถานะจริงที่รถ)
    public let receivedAt: Date
}

// MARK: - 2. ASCII Framer & MTU Stream Reassembler

public final class ZontesPKEATStreamParser {
    private var buffer = ""
    private let maxBufferLength = 4096

    public init() {}

    public func reset() {
        buffer.removeAll(keepingCapacity: false)
    }

    /// ประกอบเฟรมคำสั่งขาออก *BT,<PKE>,<group>,<cmd>[,<args...>]#
    public static func buildBTCommand(pkeID: String, group: String, command: String, args: [String] = []) -> Data {
        var parts = ["*BT", pkeID, group, command]
        parts.append(contentsOf: args)
        let frame = parts.joined(separator: ",") + "#"
        return Data(frame.utf8)
    }

    /// ป้อนข้อมูลจาก BLE Notify (รองรับการตัดแบ่งหลายแพ็กเก็ตตาม MTU) แล้วคืนรายการเฟรมที่จบด้วย '#'
    public func append(notificationData: Data) -> [ZontesATFrame] {
        guard let chunk = String(data: notificationData, encoding: .utf8), !chunk.isEmpty else {
            return []
        }
        buffer.append(chunk)
        if buffer.count > maxBufferLength {
            buffer = String(buffer.suffix(maxBufferLength))
        }

        var parsedFrames: [ZontesATFrame] = []
        while let hashIndex = buffer.firstIndex(of: "#") {
            let rawFrame = String(buffer[..<hashIndex])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            buffer.removeSubrange(...hashIndex)

            if let frame = parseSingleFrame(rawFrame) {
                parsedFrames.append(frame)
            }
        }
        return parsedFrames
    }

    private func parseSingleFrame(_ rawWithoutHash: String) -> ZontesATFrame? {
        guard let starIdx = rawWithoutHash.firstIndex(of: "*") else { return nil }
        let body = String(rawWithoutHash[starIdx...])
        let parts = body.components(separatedBy: ",")
        guard parts.count >= 4 else { return nil }
        let prefix = parts[0]
        guard prefix == "*AT" || prefix == "*BT" else { return nil }
        return ZontesATFrame(
            prefix: prefix,
            pkeID: parts[1],
            group: parts[2],
            command: parts[3],
            arguments: Array(parts.dropFirst(4))
        )
    }
}

// MARK: - 3. Secure MCU 32-Hex (16-Byte) Keychain Store (Zero-Logging)

public final class ZontesMCUKeyStore {
    private let service = "com.zontesdash.pke.mcukey"
    private let account = "zontes_368g_mcu_hex32"

    public init() {}

    public func hasKey() -> Bool {
        (try? loadKeyData()) != nil
    }

    /// บันทึกคีย์ MCU hex 32 ตัว (16 ไบต์) ลง Keychain โดยไม่ลงบันทึกค่าคีย์
    public func saveHex32Key(_ hex32: String) throws {
        let trimmed = hex32.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 32, let data = Self.decodeHex(trimmed), data.count == 16 else {
            throw NSError(domain: "ZontesMCUKeyStore", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "คีย์ MCU ต้องเป็น Hex 32 ตัวอักษร (16 ไบต์)"
            ])
        }
        let delQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(delQuery as CFDictionary)

        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: data
        ]
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: "ZontesMCUKeyStore", code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "บันทึกคีย์ MCU ลง Keychain ไม่สำเร็จ (\(status))"
            ])
        }
    }

    public func loadKeyData() throws -> Data {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data, data.count == 16 else {
            throw NSError(domain: "ZontesMCUKeyStore", code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "ยังไม่มีคีย์ MCU 16 ไบต์ใน Keychain"
            ])
        }
        return data
    }

    public func deleteKey() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    private static func decodeHex(_ hex: String) -> Data? {
        var data = Data(capacity: hex.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            guard let byte = UInt8(hex[idx..<next], radix: 16) else { return nil }
            data.append(byte)
            idx = next
        }
        return data
    }
}

// MARK: - 4. Bridge Protocol สำหรับต่อเข้า ZontesBLEManager เดิม

public protocol ZontesPKEBLEWriter: AnyObject {
    var isPKEConnected: Bool { get }
    func writePKEATFrame(_ data: Data) throws
}

// MARK: - 5. Main PKE AT Client (เฉพาะเฟรมที่ยืนยันแล้ว)

public struct ZontesPKELogLine: Identifiable {
    public let id = UUID()
    public let timeText: String
    public let direction: String // "TX", "RX", "SYS"
    public let text: String
}

@MainActor
public final class ZontesPKEATClient: ObservableObject {
    /// รหัส <PKE> ของรถ (กรอกหรือดึงจากอุปกรณ์ BLE ของผู้ใช้เอง ห้ามฝังค่าเฉพาะคัน)
    @Published public var pkeIdentifier: String = ""
    @Published public private(set) var isHandshakeVerified: Bool = false
    @Published public private(set) var lastQuery10008: ZontesPKEQuery10008Result? = nil
    @Published public private(set) var hasMCUKey: Bool = false
    @Published public private(set) var logs: [ZontesPKELogLine] = []
    @Published public var lastError: String? = nil

    /// ปุ่มควบคุมยังปิดทั้งหมดจนกว่าจะจับรหัสคำสั่งจริงจากรถ/แอปเก่าได้
    public let isControlCommandsUnlocked: Bool = false

    private weak var bleWriter: ZontesPKEBLEWriter?
    private let parser = ZontesPKEATStreamParser()
    private let keyStore = ZontesMCUKeyStore()

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        return df
    }()

    public init(bleWriter: ZontesPKEBLEWriter? = nil) {
        self.bleWriter = bleWriter
        self.hasMCUKey = keyStore.hasKey()
    }

    public func attachBLEWriter(_ writer: ZontesPKEBLEWriter) {
        self.bleWriter = writer
    }

    public func saveMCUKeyFromHex32(_ hex32: String) {
        do {
            try keyStore.saveHex32Key(hex32)
            hasMCUKey = true
            lastError = nil
            appendLog(dir: "SYS", text: "บันทึกคีย์ MCU (16 ไบต์) ลง Keychain แล้ว [REDACTED]")
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func clearMCUKey() {
        keyStore.deleteKey()
        hasMCUKey = false
        appendLog(dir: "SYS", text: "ลบคีย์ MCU ออกจาก Keychain แล้ว")
    }

    // MARK: Verified Command 1 — *BT,<PKE>,10,001,7#

    public func sendHandshake10001_7() {
        sendVerifiedCommand(group: "10", command: "001", args: ["7"])
    }

    // MARK: Verified Command 2 — *BT,<PKE>,10,008#

    public func sendStatusQuery10008() {
        sendVerifiedCommand(group: "10", command: "008", args: [])
    }

    private func sendVerifiedCommand(group: String, command: String, args: [String]) {
        lastError = nil
        let trimmedID = pkeIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else {
            lastError = "กรุณาระบุรหัส <PKE> ก่อนส่งคำสั่ง"
            return
        }
        guard let writer = bleWriter, writer.isPKEConnected else {
            lastError = "ยังไม่ได้เชื่อมต่อ BLE กับกล่อง PKE"
            return
        }

        let payload = ZontesPKEATStreamParser.buildBTCommand(
            pkeID: trimmedID,
            group: group,
            command: command,
            args: args
        )
        do {
            try writer.writePKEATFrame(payload)
            let argSuffix = args.isEmpty ? "" : "," + args.joined(separator: ",")
            appendLog(dir: "TX", text: "*BT,<PKE>,\(group),\(command)\(argSuffix)#")
        } catch {
            lastError = error.localizedDescription
            appendLog(dir: "SYS", text: "ส่งคำสั่งล้มเหลว: \(error.localizedDescription)")
        }
    }

    // MARK: BLE Notification Entry Point (เรียกจาก ZontesBLEManager didUpdateValueFor)

    public func handleBLENotification(_ data: Data) {
        let frames = parser.append(notificationData: data)
        for frame in frames {
            appendLog(dir: "RX", text: frame.redactedSummary)
            processIncomingFrame(frame)
        }
    }

    public func handleBLEDisconnected() {
        parser.reset()
        isHandshakeVerified = false
        appendLog(dir: "SYS", text: "BLE ตัดการเชื่อมต่อ — รีเซ็ตสถานะ handshake")
    }

    private func processIncomingFrame(_ frame: ZontesATFrame) {
        guard frame.prefix == "*AT", frame.group == "10" else { return }

        // 1) ตอบกลับ *AT,<PKE>,10,001,7,1#
        if frame.command == "001", frame.arguments.count >= 2,
           frame.arguments[0] == "7", frame.arguments[1] == "1" {
            isHandshakeVerified = true
            appendLog(dir: "SYS", text: "Handshake 10,001,7 สำเร็จ (ตอบ 1)")
            return
        }

        // 2) ตอบกลับ *AT,<PKE>,10,008,<hex8>,<val1>,<val2>#
        if frame.command == "008", frame.arguments.count >= 3 {
            lastQuery10008 = ZontesPKEQuery10008Result(
                hex8: frame.arguments[0],
                rawField1: frame.arguments[1],
                rawField2: frame.arguments[2],
                receivedAt: Date()
            )
            appendLog(dir: "SYS", text: "รับข้อมูล 10,008 สำเร็จ (field1=\(frame.arguments[1]), field2=\(frame.arguments[2]))")
        }
    }

    private func appendLog(dir: String, text: String) {
        let line = ZontesPKELogLine(
            timeText: Self.timeFormatter.string(from: Date()),
            direction: dir,
            text: text
        )
        logs.insert(line, at: 0)
        if logs.count > 120 {
            logs.removeLast(logs.count - 120)
        }
    }
}

// MARK: - 6. SwiftUI View (ปุ่มล็อกปิดไว้จนกว่าจะมีรหัสจริง + แสดงเวอร์ชันจาก Bundle)

public struct ZontesPKEATView: View {
    @ObservedObject var client: ZontesPKEATClient

    public init(client: ZontesPKEATClient) {
        self.client = client
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                headerCard
                verifiedATCommandsCard
                disabledControlButtonsCard
                atDiagnosticLogCard
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Zontes PKE (AT)")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                AppVersionBadge()
            }
        }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("สถานะ PKE AT Client")
                    .font(.headline)
                Spacer()
                Text(client.isHandshakeVerified ? "Handshake ผ่าน" : "รอ Handshake")
                    .font(.caption.bold())
                    .foregroundColor(client.isHandshakeVerified ? .green : .orange)
            }

            TextField("รหัส <PKE> ของรถ (ไม่ลง log ค่าจริง)", text: $client.pkeIdentifier)
                .textFieldStyle(.roundedBorder)
                .font(.system(.subheadline, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)

            HStack {
                Label(
                    client.hasMCUKey ? "คีย์ MCU (32-hex) อยู่ใน Keychain แล้ว" : "ยังไม่มีคีย์ MCU ใน Keychain",
                    systemImage: "key.fill"
                )
                .font(.caption)
                .foregroundColor(client.hasMCUKey ? .green : .secondary)
                Spacer()
            }

            if let q = client.lastQuery10008 {
                VStack(alignment: .leading, spacing: 4) {
                    Text("ผลล่าสุด 10,008 (แสดงค่าดิบยังไม่เดาหน่วย):")
                        .font(.caption.bold())
                    Text("hex8: [REDACTED len=\(q.hex8.count)] • field1: \(q.rawField1) • field2: \(q.rawField2)")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(.secondary)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.tertiarySystemGroupedBackground))
                .cornerRadius(8)
            }

            if let err = client.lastError {
                Text(err)
                    .font(.caption)
                    .foregroundColor(.red)
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(14)
    }

    private var verifiedATCommandsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("คำสั่ง AT ที่ยืนยันแล้ว")
                .font(.headline)

            HStack(spacing: 10) {
                Button {
                    client.sendHandshake10001_7()
                } label: {
                    VStack(spacing: 4) {
                        Text("Handshake")
                            .font(.subheadline.bold())
                        Text("10,001,7")
                            .font(.system(.caption2, design: .monospaced))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)

                Button {
                    client.sendStatusQuery10008()
                } label: {
                    VStack(spacing: 4) {
                        Text("อ่านสถานะ")
                            .font(.subheadline.bold())
                        Text("10,008")
                            .font(.system(.caption2, design: .monospaced))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(14)
    }

    private var disabledControlButtonsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("ปุ่มควบคุมรถ (ปิดชั่วคราว)")
                    .font(.headline)
                Spacer()
                Text("รอจับรหัสคำสั่งจริง")
                    .font(.caption2.bold())
                    .foregroundColor(.orange)
            }

            Text("ปิดปุ่มล็อก / ปลดล็อก / เปิดเบาะ / เปิดฝาถังไว้จนกว่าจะจับเฟรม *BT,...# จริงจากรถหรือแอปเดิมได้ เพื่อไม่ให้ส่งรหัสเดาเข้ากล่อง PKE")
                .font(.caption)
                .foregroundColor(.secondary)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                disabledButton(title: "ล็อกรถ", icon: "lock.fill")
                disabledButton(title: "ปลดล็อก", icon: "lock.open.fill")
                disabledButton(title: "เปิดเบาะ", icon: "chair.lounge.fill")
                disabledButton(title: "เปิดฝาถัง", icon: "fuelpump.fill")
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(14)
    }

    private func disabledButton(title: String, icon: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.title3)
            Text(title)
                .font(.caption.bold())
        }
        .frame(maxWidth: .infinity, minHeight: 62)
        .foregroundColor(.secondary)
        .background(Color(.tertiarySystemGroupedBackground))
        .cornerRadius(10)
        .opacity(0.55)
    }

    private var atDiagnosticLogCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("บันทึกเฟรม AT (ปิดบัง <PKE>)")
                .font(.headline)

            if client.logs.isEmpty {
                Text("ยังไม่มีข้อมูล — ลองกด Handshake (10,001,7) หรือ อ่านสถานะ (10,008)")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(client.logs.prefix(40)) { line in
                        Text("[\(line.timeText)] [\(line.direction)] \(line.text)")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundColor(line.direction == "RX" ? .green : .primary)
                    }
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(14)
    }
}
