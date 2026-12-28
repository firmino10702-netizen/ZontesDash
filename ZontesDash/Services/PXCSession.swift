//
//  PXCSession.swift
//  ZontesDash v1.8 — PXC control + media plane ส่งภาพ H.264 ขึ้นจอรถ
//
//  โปรโตคอล/ค่าคงที่/ลำดับทักทายอ้างอิงเอกสารสเปก control-plane ของโครงการ
//  open source OpenCfMoto / opencfmoto-ios (AGPL-3.0):
//    https://github.com/zanderp/open-cfmoto
//    https://github.com/Kevinparra535/opencfmoto-ios
//  repo ZontesDash เปิดสาธารณะตามเงื่อนไข AGPL-3.0
//
//  ขอบเขต: มือถือเป็น TCP server ฟัง 10922/10921/10920 ส่ง probe ไปจอ :10930
//  จอต่อกลับมาแล้วตอบตามสเปก: channel select, CLIENT_INFO (+RSA identity),
//  QUERY_SPEED, CHECK_SN, heartbeat ทุก 2 วิ, นาฬิกาจอ (echo), เฟรมแจ้งเตือนอื่น
//  ตอบ cmd+1 ว่างตามสเปก §11 พอร์ตสื่อ 10921/10920 รับแล้วลงบันทึกอย่างเดียว
//  ยังไม่ส่งภาพในเวอร์ชันนี้ ไม่แตะพอร์ต 23 ไม่ส่งคำสั่งเขียน/เฟิร์มแวร์ใด ๆ
//  ตัวกันพลาด: เฉพาะ IP ส่วนตัวในวง Wi-Fi ปัจจุบัน บังคับออก Wi-Fi เท่านั้น
//  บันทึกทุกเฟรมแบบปิดบัง: cmd, ความยาว payload, ชื่อคีย์ JSON ไม่ลงค่าอ่อนไหว
//

import Combine
import CoreMedia
import CoreText
import CoreVideo
import Foundation
import Network
import Security
import UIKit

@MainActor
final class PXCSession: ObservableObject {
    static let shared = PXCSession()
    @Published private(set) var isRunning = false
    @Published var clientPackageName = "com.cfmoto.cfmotointernational"
    @Published private(set) var appStatusSent = 0
    @Published private(set) var isCarDataOpen = false
    var appStatusSentCount: Int { appStatusSent }
    @Published private(set) var appStatusAckCount = 0
    struct BluetoothGate { var summaryTH = "ยังไม่เชื่อม"; var isAnyBluetoothConnected = false }
    @Published private(set) var bluetoothGate = BluetoothGate()
    private var appStatusTask: Task<Void, Never>?
    private var carDataConn: NWConnection?
    @Published private(set) var lines: [String] = []
    @Published private(set) var stage = "ยังไม่เริ่ม"

    private var listeners: [NWListener] = []
    private var controlConns: [ObjectIdentifier: NWConnection] = [:]
    private var mediaConns: [NWConnection] = []
    private var heartbeatTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var probeConnection: NWConnection?
    private var stopTask: Task<Void, Never>?
    private let queue = DispatchQueue(label: "pxc.session")
    private let phoneUUID = UUID().uuidString.lowercased()
    private var rsa: RSAIdentity?
    private var frameCount = 0
    // media plane v1.8
    var canvasW = 1280
    var canvasH = 528
    var encoder: H264StreamEncoder?
    var auQueue: [(Data, Bool)] = []
    var renderTask: Task<Void, Never>?
    @Published private(set) var framesSent = 0
    @Published private(set) var keyframesSent = 0
    @Published private(set) var lastNALs = "-"
    var awaitingKeyframe = true
    var mediaStarted = false
    let location = LocationHUDManager()

    private static let listenPorts: [UInt16] = [10922, 10921, 10920]
    private static let maxPayload = 1_048_576

    var exportText: String { lines.joined(separator: "\n") }

    func start(host rawHost: String) {
        guard !isRunning else { return }
        let host = rawHost.trimmingCharacters(in: .whitespaces)
        guard let wifi = WiFiIPv4.current() else {
            log("ไม่รับ: ยังไม่ได้เกาะ Wi-Fi รถ"); return
        }
        guard let ip = IPv4Util.parse(host), IPv4Util.isPrivate(ip),
              wifi.contains(ip), ip != wifi.address else {
            log("ไม่รับ: IP จอต้องเป็นส่วนตัวในวง Wi-Fi ปัจจุบัน และไม่ใช่ IP เครื่องนี้"); return
        }
        isRunning = true
        frameCount = 0
        stage = "เปิดพอร์ตฟัง"
        log("เริ่มเซสชัน PXC เต็มรูปแบบ → จอ \(host):10930 · Wi-Fi เครื่องนี้ \(wifi.addressString)/\(wifi.prefixLength)")
        log("เปิดหน้าเชื่อมต่อ/QR บนจอรถค้างไว้ตลอดเซสชัน")
        startListeners()
        Task { @MainActor in
            // สร้างกุญแจ RSA นอก main thread ตามสเปก §18.8
            self.rsa = await Task.detached(priority: .userInitiated) { RSAIdentity() }.value
            guard self.isRunning else { return }
            self.log(self.rsa == nil ? "สร้างกุญแจ RSA ไม่สำเร็จ จะส่ง pubkey ว่าง" : "กุญแจ RSA-1024 พร้อม")
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard self.isRunning else { return }
            self.sendProbe(host: host)
        }
        // v1.8 แอปเต็ม: ไม่หยุดเอง ผู้ใช้กดหยุดเอง
    }

    func stop() {
        stopTask?.cancel(); stopTask = nil
        heartbeatTasks.values.forEach { $0.cancel() }; heartbeatTasks = [:]
        appStatusTask?.cancel(); appStatusTask = nil
        probeConnection?.cancel(); probeConnection = nil
        controlConns.values.forEach { $0.cancel() }; controlConns = [:]
        mediaConns.forEach { $0.cancel() }; mediaConns = []
        renderTask?.cancel(); renderTask = nil
        encoder?.stop(); encoder = nil
        auQueue = []; mediaStarted = false
        listeners.forEach { $0.cancel() }; listeners = []
        if isRunning { log("หยุดเซสชันแล้ว · เฟรมควบคุมที่รับทั้งหมด \(frameCount) เฟรม") }
        isRunning = false
        stage = "หยุดแล้ว"
    }

    private func log(_ message: String) {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"
        lines.append("\(f.string(from: Date()))  PXCเซสชัน: \(EventLogger.scrub(message))")
        if lines.count > 500 { lines.removeFirst(lines.count - 500) }
        EventLogger.shared.log("PXCเซสชัน: \(message)")
    }

    // MARK: - Listeners / accept

    private func startListeners() {
        for port in Self.listenPorts {
            guard let nwPort = NWEndpoint.Port(rawValue: port) else { continue }
            let params = NWParameters.tcp
            params.requiredInterfaceType = .wifi
            params.allowLocalEndpointReuse = true
            if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
                tcp.noDelay = true
            }
            do {
                let listener = try NWListener(using: params, on: nwPort)
                listener.stateUpdateHandler = { [weak self] state in
                    Task { @MainActor in
                        guard let self else { return }
                        switch state {
                        case .ready: self.log("listener :\(port) พร้อม")
                        case .failed(let err):
                            self.log("listener :\(port) พัง: \(err.localizedDescription) (ถ้าพอร์ตชน ปิดแอปทางการก่อน)")
                        default: break
                        }
                    }
                }
                listener.newConnectionHandler = { [weak self] conn in
                    Task { @MainActor in self?.accept(conn, localPort: port) }
                }
                listener.start(queue: queue)
                listeners.append(listener)
            } catch {
                log("เปิด listener :\(port) ไม่ได้: \(error.localizedDescription)")
            }
        }
    }

    private func accept(_ conn: NWConnection, localPort: UInt16) {
        log("จอต่อกลับมาที่ :\(localPort) แล้ว")
        if localPort == 10922 {
            controlConns[ObjectIdentifier(conn)] = conn
        } else {
            mediaConns.append(conn)
            stage = "จอเปิดพอร์ตสื่อ :\(localPort) แล้ว"
        }
        conn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                switch state {
                case .ready: self.log("สาย :\(localPort) พร้อม")
                case .failed(let err): self.log("สาย :\(localPort) พัง: \(err.localizedDescription)")
                case .cancelled:
                    self.heartbeatTasks[ObjectIdentifier(conn)]?.cancel()
                    self.heartbeatTasks[ObjectIdentifier(conn)] = nil
                    self.controlConns[ObjectIdentifier(conn)] = nil
                    self.log("สาย :\(localPort) ปิด")
                default: break
                }
            }
        }
        conn.start(queue: queue)
        receiveLoop(conn, localPort: localPort, buffer: Data())
    }

    private func receiveLoop(_ conn: NWConnection, localPort: UInt16, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                var buf = buffer
                if let data, !data.isEmpty {
                    if localPort == 10922 {
                        buf.append(data)
                        self.parseControl(conn, buffer: &buf)
                    } else {
                        buf.append(data)
                        self.parseMedia(conn, localPort: localPort, buffer: &buf)
                    }
                }
                if let error {
                    self.log("สาย :\(localPort) อ่านพลาด: \(error.localizedDescription)")
                    return
                }
                if isComplete {
                    self.log("จอปิดสาย :\(localPort)")
                    self.heartbeatTasks[ObjectIdentifier(conn)]?.cancel()
                    self.heartbeatTasks[ObjectIdentifier(conn)] = nil
                    return
                }
                self.receiveLoop(conn, localPort: localPort, buffer: buf)
            }
        }
    }

    // MARK: - CmdBaseHead codec (สเปก §2)

    static func frame(cmd: UInt32, payload: Data = Data()) -> Data {
        let totalLen = UInt32(16 + payload.count)
        var out = Data()
        for value in [cmd, totalLen, cmd ^ totalLen, UInt32(0)] {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        out.append(payload)
        return out
    }

    private func parseControl(_ conn: NWConnection, buffer: inout Data) {
        while buffer.count >= 16 {
            let cmd = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self) }
            let totalLenRaw = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) }
            let magic = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self) }
            guard (cmd ^ totalLenRaw) == magic else {
                log("เฟรม magic ไม่ตรง cmd=\(hex(cmd)) ปิดสายนี้ตามสเปก")
                buffer.removeAll(); conn.cancel(); return
            }
            let totalLenSigned = Int(Int32(bitPattern: totalLenRaw))
            let payloadLen = max(totalLenSigned - 16, 0)
            guard payloadLen <= Self.maxPayload else {
                log("เฟรม payload ใหญ่ผิดปกติ \(payloadLen) ไบต์ ปิดสายนี้")
                buffer.removeAll(); conn.cancel(); return
            }
            let frameLen = 16 + payloadLen
            guard buffer.count >= frameLen else { return }
            let payload = payloadLen > 0 ? buffer.subdata(in: 16..<frameLen) : Data()
            buffer.removeSubrange(0..<frameLen)
            frameCount += 1
            handle(conn, cmd: cmd, payload: payload)
        }
    }

    private func hex(_ cmd: UInt32) -> String { String(format: "0x%x", cmd) }

    private func describe(_ cmd: UInt32, _ payload: Data) -> String {
        var detail = "รับ \(hex(cmd)) payload \(payload.count) ไบต์"
        if let obj = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] {
            detail += " คีย์ JSON: \(obj.keys.sorted().joined(separator: ","))"
        }
        return detail
    }

    private func send(_ conn: NWConnection, cmd: UInt32, payload: Data = Data(), note: String = "") {
        let data = Self.frame(cmd: cmd, payload: payload)
        conn.send(content: data, completion: .contentProcessed { [weak self] err in
            Task { @MainActor in
                guard let self else { return }
                if let err {
                    self.log("ส่ง \(self.hex(cmd)) พลาด: \(err.localizedDescription)")
                } else if cmd != 0x70000000 && cmd != 0x70000001 {
                    self.log("ส่ง \(self.hex(cmd)) payload \(payload.count) ไบต์\(note.isEmpty ? "" : " (\(note))")")
                }
            }
        })
    }

    // MARK: - Dispatcher (สเปก §3.1, §6, §10, §11, §13)

    private func handle(_ conn: NWConnection, cmd: UInt32, payload: Data) {
        switch cmd {
        case 0x10000, 0x20000: // channel select CAR_CTRL / CAR_DATA
            log("\(describe(cmd, payload)) — เลือกช่อง \(cmd == 0x10000 ? "CAR_CTRL" : "CAR_DATA")")
            stage = cmd == 0x10000 ? "จอเลือกช่องควบคุมแล้ว" : "จอเลือกช่องข้อมูลแล้ว"
            send(conn, cmd: cmd + 1, note: "ตอบรับช่อง")
            startHeartbeat(conn)
            if cmd == 0x20000 { isCarDataOpen = true; carDataConn = conn; startAppStatus(conn) }
        case 0x10010: // CLIENT_INFO จากจอ
            log(describe(cmd, payload))
            replyClientInfo(conn, payload: payload)
        case 0x10690: // QUERY_SPEED
            log(describe(cmd, payload))
            send(conn, cmd: 0x10691, note: "ตอบ QUERY_SPEED ว่างตามสเปก")
        case 0x103e0: // CHECK_SN
            let sn = Self.jsonString(payload, key: "sn") ?? ""
            log("\(describe(cmd, payload)) sn ยาว \(sn.count) ตัว (ไม่ลงค่า)")
            send(conn, cmd: 0x103e1, note: "ตอบรับ CHECK_SN")
            let result = "{\"isOk\":true,\"errCode\":0,\"errMsg\":\"\",\"id\":\(Self.jsonQuoted(sn)),\"client_set\":\"easy_conn\"}"
            send(carDataConn ?? conn, cmd: 0x201c0, payload: Data(result.utf8), note: "ผล CHECK_SN isOk บน CAR_DATA")
            stage = "ผ่านขั้น CHECK_SN แล้ว รอจอเปิดพอร์ตสื่อ"
        case 0x70000000: // heartbeat จากจอ
            send(conn, cmd: 0x70000001)
        case 0x20021:
            appStatusAckCount += 1
            if appStatusAckCount <= 3 { log("จอตอบ APPSTATUS ack ครั้งที่ \(appStatusAckCount)") }
        case 0x70000001, 0x201c1: // ack ที่ไม่ต้องตอบ
            break
        case 0x10600: // HU_TIME_SYNC — echo ตามสเปก §13.2
            log(describe(cmd, payload))
            send(conn, cmd: 0x10601, payload: Self.timeSyncReply(payload), note: "นาฬิกาจอ echo")
        case 0x10450: // HU_QUERY_TIME — ตอบเวลา JSON แบบ Zontes OEM
            log(describe(cmd, payload))
            send(conn, cmd: 0x10451, payload: Self.zontesTimeJSON(), note: "ตอบเวลา JSON Zontes")
        default: // เฟรมแจ้งเตือนอื่นทุกตัว ตอบ cmd+1 ว่าง (สเปก §11) ไม่งั้นจอไม่เปิดพอร์ตสื่อ
            log("\(describe(cmd, payload)) — ตอบรับทั่วไป")
            send(conn, cmd: cmd &+ 1, note: "ตอบรับทั่วไป cmd+1")
        }
    }

    private func startHeartbeat(_ conn: NWConnection) {
        let id = ObjectIdentifier(conn)
        heartbeatTasks[id]?.cancel()
        heartbeatTasks[id] = Task { @MainActor [weak self] in
            var beat = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, self.isRunning, !Task.isCancelled else { return }
                beat += 1
                self.send(conn, cmd: 0x70000000)
                if beat <= 3 || beat % 15 == 0 {
                    self.log("heartbeat ครั้งที่ \(beat) ไปสายควบคุม")
                }
            }
        }
    }

    static func zontesTimeJSON() -> Data {
        let now = Date()
        let ms = Int64(now.timeIntervalSince1970 * 1000)
        let zone = TimeZone.current
        let current = ms + Int64(zone.secondsFromGMT(for: now)) * 1000
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone
        f.dateFormat = "dd.MM.yyyy HH:mm:ss"
        let dt = f.string(from: now) + String(format: ":%03d", ms % 1000)
        return Data("{\"time\":\(ms),\"currentTime\":\(current),\"currentTimeZone\":\"\(zone.identifier)\",\"dateTime\":\"\(dt)\"}".utf8)
    }

    private func startAppStatus(_ conn: NWConnection) {
        appStatusTask?.cancel()
        appStatusTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 130_000_000)
            let payload = Data("{\"displayRotation\":0,\"width\":390,\"height\":844,\"enableAccessibility\":false,\"enableAOAHid\":true,\"mode\":2}".utf8)
            while !Task.isCancelled {
                guard let self, self.isRunning else { return }
                self.send(conn, cmd: 0x20020, payload: payload)
                self.appStatusSent += 1
                if self.appStatusSent <= 3 { self.log("APPSTATUS ครั้งที่ \(self.appStatusSent) ไป CAR_DATA") }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    // MARK: - CLIENT_INFO reply (สเปก §8, §9, §18.7)

    private func replyClientInfo(_ conn: NWConnection, payload: Data) {
        guard let obj = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] else {
            log("CLIENT_INFO จากจอแกะ JSON ไม่ได้ ไม่ตอบตามสเปก (จออาจค้าง)")
            return
        }
        // ลงบันทึกเฉพาะฟิลด์ที่ไม่ใช่ตัวระบุรถ
        let safeKeys = ["channel", "sdkVersion", "version_name", "package_name",
                        "supportFunction", "supportScreenTouch", "enableSockServerAuth",
                        "socketTimeoutPeriodWifi", "supportSyncCorrectTime"]
        let safe = safeKeys.compactMap { k in obj[k].map { "\(k)=\($0)" } }.joined(separator: " ")
        if !safe.isEmpty { log("CLIENT_INFO จอ: \(safe)") }
        let huid = (obj["HUID"] as? String) ?? (obj["huid"] as? String) ?? ""
        log("HUID ยาว \(huid.count) ตัว (ไม่ลงค่า)")
        stage = "จอแนะนำตัวแล้ว ส่งข้อมูลมือถือกลับ"

        let pubkey = rsa?.publicKeyBase64 ?? ""
        let encrypted = huid.isEmpty ? "" : (rsa?.signHuid(huid) ?? "")
        // ค่าคงที่ตามสเปก §18.7 (ค่าที่พิสูจน์แล้วจากแอปทางการ) เรียงคีย์ตาม §8.3
        let json = "{"
            + "\"pxcVersion\":\"1.0.2\","
            + "\"phoneUUID\":\(Self.jsonQuoted(phoneUUID)),"
            + "\"phoneBrand\":\"Apple\","
            + "\"phoneModel\":\(Self.jsonQuoted(Self.machineID())),"
            + "\"phoneOsVersion\":\"35\","
            + "\"phoneOs\":\"Android\","
            + "\"package\":\"com.cfmoto.cfmotointernational\","
            + "\"versionCode\":126,"
            + "\"token\":0,"
            + "\"pubkey\":\(Self.jsonQuoted(pubkey)),"
            + "\"encryptedHUID\":\(Self.jsonQuoted(encrypted)),"
            + "\"bluetoothName\":\"OpenCfMoto\","
            + "\"supportH264IFrame\":true,"
            + "\"supportFunction\":128,"
            + "\"supportSyncCorrectTime\":false,"
            + "\"appVersionFingerPrint\":\"opencfmoto-poc\""
            + "}"
        send(conn, cmd: 0x10011, payload: Data(json.utf8), note: "CLIENT_INFO มือถือ + RSA")
    }

    private static func machineID() -> String {
        var sysinfo = utsname()
        uname(&sysinfo)
        return withUnsafeBytes(of: &sysinfo.machine) { raw in
            String(cString: raw.baseAddress!.assumingMemoryBound(to: CChar.self))
        }
    }

    private static func jsonString(_ payload: Data, key: String) -> String? {
        guard let obj = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] else { return nil }
        if let s = obj[key] as? String { return s }
        if let n = obj[key] as? NSNumber { return n.stringValue }
        return nil
    }

    /// ใส่เครื่องหมายคำพูด JSON พร้อม escape / เป็น \/ แบบ Android org.json (สเปก §8.2)
    private static func jsonQuoted(_ s: String) -> String {
        var out = "\""
        for ch in s {
            switch ch {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "/": out += "\\/"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default: out.append(ch)
            }
        }
        return out + "\""
    }

    // MARK: - นาฬิกาจอ (สเปก §13.2 echo algorithm)

    static func timeSyncReply(_ request: Data) -> Data {
        let len = max(45, request.count)
        var out = Data(count: len)
        out.replaceSubrange(0..<min(request.count, len), with: request.prefix(len))
        if request.count < 16 {
            let header: [Int32] = [-2, 0, 1, 0]
            for (i, v) in header.enumerated() {
                var le = v.littleEndian
                withUnsafeBytes(of: &le) { out.replaceSubrange(i * 4..<(i * 4 + 4), with: $0) }
            }
        }
        let stamp = extractStamp(request)
        if shouldEcho(stamp, requestCount: request.count) {
            return out
        }
        let phone = Array(phoneStamp().utf8)
        out.replaceSubrange(16..<(16 + phone.count), with: phone)
        return out
    }

    private static func extractStamp(_ buf: Data) -> String {
        guard buf.count >= 16 else { return "" }
        let slice = buf.subdata(in: 16..<(16 + min(29, buf.count - 16)))
        var text = String(decoding: slice, as: UTF8.self)
        while let last = text.last, last == "\0" || last == " " { text.removeLast() }
        return text
    }

    private static func shouldEcho(_ stamp: String, requestCount: Int) -> Bool {
        if requestCount < 16 { return false }
        if stamp.trimmingCharacters(in: CharacterSet(charactersIn: "\0 ")).isEmpty { return false }
        // ปี 1969-1971 = นาฬิกาจอยังเป็น epoch ให้เขียนเวลาเครื่องแทน
        if stamp.count >= 4, let year = Int(stamp.prefix(4)), (1969...1971).contains(year) {
            return false
        }
        return true
    }

    private static func phoneStamp() -> String {
        let ms = Int64(Date().timeIntervalSince1970 * 1000)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let base = f.string(from: Date(timeIntervalSince1970: Double(ms / 1000)))
        return base + String(format: ".%03d000000", ms % 1000)
    }

    // MARK: - Probe :10930 (สเปก §4)

    private func sendProbe(host: String) {
        guard let port = NWEndpoint.Port(rawValue: 10930) else { return }
        let params = NWParameters.tcp
        params.requiredInterfaceType = .wifi
        let conn = NWConnection(host: NWEndpoint.Host(host), port: port, using: params)
        probeConnection = conn
        var sent = false
        conn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                switch state {
                case .ready:
                    guard !sent else { return }
                    sent = true
                    let payload = Data(#"{"phoneType":"Android","packageName":"com.cfmoto.cfmotointernational"}"#.utf8)
                    let frame = Self.frame(cmd: 0x70000010, payload: payload)
                    conn.send(content: frame, completion: .contentProcessed { err in
                        Task { @MainActor in
                            if let err {
                                self.log("ส่ง probe พลาด: \(err.localizedDescription)")
                            } else {
                                self.log("ส่ง probe ไป \(host):10930 แล้ว รอคำตอบ")
                                self.stage = "ส่ง probe แล้ว รอจอตอบ/ต่อกลับ"
                                self.readProbeReply(conn)
                            }
                        }
                    })
                case .failed(let err):
                    self.log("ต่อ probe \(host):10930 พัง: \(err.localizedDescription) (จอต้องอยู่หน้า QR เชื่อมต่อ)")
                case .waiting(let err):
                    self.log("probe รอเส้นทาง: \(err.localizedDescription)")
                default: break
                }
            }
        }
        conn.start(queue: queue)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if self.probeConnection === conn {
                self.log("probe ไม่มีคำตอบใน 6 วินาที ปิดสาย probe (listener ยังฟังต่อ)")
                conn.cancel()
                self.probeConnection = nil
            }
        }
    }

    private func readProbeReply(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, error in
            Task { @MainActor in
                guard let self else { return }
                if let data, !data.isEmpty {
                    let text = String(decoding: data, as: UTF8.self)
                    if text.contains("\"status\":true") || text.contains("\"status\": true") {
                        self.log("จอรับ probe แล้ว (status true) รอจอต่อกลับมาที่ 10920-10922")
                        self.stage = "จอรับ probe แล้ว รอต่อกลับ"
                    } else if text.contains("false") {
                        self.log("จอปฏิเสธ probe (status false) เปิดหน้า QR เชื่อมต่อบนจอค้างไว้แล้วลองใหม่")
                    } else {
                        self.log("probe ตอบกลับ \(data.count) ไบต์ ไม่ใช่ status ที่รู้จัก")
                    }
                } else if let error {
                    self.log("อ่านคำตอบ probe พลาด: \(error.localizedDescription)")
                } else {
                    self.log("จอปิดสาย probe โดยไม่ตอบ")
                }
                conn.cancel()
                if self.probeConnection === conn { self.probeConnection = nil }
            }
        }
    }
}

// MARK: - RSA identity (สเปก §9: RSA-1024, SPKI base64, เซ็น HUID แบบ PKCS#1 v1.5 raw)

final class RSAIdentity: @unchecked Sendable {
    private let privateKey: SecKey
    let publicKeyBase64: String

    init?() {
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 1024
        ]
        var error: Unmanaged<CFError>?
        guard let priv = SecKeyCreateRandomKey(attrs as CFDictionary, &error),
              let pub = SecKeyCopyPublicKey(priv) else { return nil }
        privateKey = priv
        var pubError: Unmanaged<CFError>?
        guard let pkcs1 = SecKeyCopyExternalRepresentation(pub, &pubError) as Data?,
              pkcs1.count == 140 else { return nil }
        // เติมหัว SubjectPublicKeyInfo 22 ไบต์หน้า PKCS#1 ตามสเปก §9.4
        let spkiPrefix: [UInt8] = [0x30, 0x81, 0x9f, 0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48,
                                   0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00, 0x03, 0x81,
                                   0x8d, 0x00]
        publicKeyBase64 = (Data(spkiPrefix) + pkcs1).base64EncodedString()
    }

    func signHuid(_ huid: String) -> String {
        var error: Unmanaged<CFError>?
        guard let sig = SecKeyCreateSignature(
            privateKey, .rsaSignatureDigestPKCS1v15Raw,
            Data(huid.utf8) as CFData, &error) as Data? else { return "" }
        return sig.base64EncodedString()
    }
}

// MARK: - Media plane v1.8 (สเปก media-video: ReqBase 8 ไบต์ LE, ตอบ token=0)
extension PXCSession {
    func parseMedia(_ conn: NWConnection, localPort: UInt16, buffer: inout Data) {
        while buffer.count >= 8 {
            let cmd = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: Int16.self) }
            let len = Int(buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 2, as: UInt16.self) })
            guard buffer.count >= 8 + len else { return }
            let body = buffer.subdata(in: 8..<(8 + len))
            buffer.removeFirst(8 + len)
            handleMedia(conn, localPort: localPort, cmd: Int(cmd), body: body)
        }
    }

    func sendMedia(_ conn: NWConnection, cmd: Int, body: Data = Data()) {
        var out = Data()
        var c = Int16(cmd).littleEndian
        var l = UInt16(body.count).littleEndian
        var t = Int32(0).littleEndian
        withUnsafeBytes(of: &c) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &l) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &t) { out.append(contentsOf: $0) }
        out.append(body)
        conn.send(content: out, completion: .contentProcessed { _ in })
    }

    func handleMedia(_ conn: NWConnection, localPort: UInt16, cmd: Int, body: Data) {
        switch cmd {
        case 16: // config-capture
            func u16(_ o: Int) -> Int { body.count >= o + 2 ? Int(body.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt16.self) }) : 0 }
            func i32(_ o: Int) -> Int { body.count >= o + 4 ? Int(body.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: Int32.self) }) : 0 }
            let w = u16(0), h = u16(2), fps = i32(4), enc = i32(8)
            let ext: UInt8 = body.count > 29 ? body[29] : 0
            canvasW = 1280; canvasH = 528
            log("สื่อ: config-capture จอขอ \(w)x\(h) fps=\(fps) encoder=\(enc) ext=\(ext) len=\(body.count) → ตอบ canvas \(canvasW)x\(canvasH)")
            var reply = Data()
            var e = Int32(enc == 0 ? 2 : enc).littleEndian
            var rw = Int16(canvasW).littleEndian
            var rh = Int16(canvasH).littleEndian
            withUnsafeBytes(of: &e) { reply.append(contentsOf: $0) }
            withUnsafeBytes(of: &rw) { reply.append(contentsOf: $0) }
            withUnsafeBytes(of: &rh) { reply.append(contentsOf: $0) }
            reply.append(ext)
            sendMedia(conn, cmd: 17, body: reply)
            stage = "จอขอภาพ \(canvasW)x\(canvasH)"
        case 48:
            var reply = Data()
            for v in [Int32(3), Int32(1)] { var le = v.littleEndian; withUnsafeBytes(of: &le) { reply.append(contentsOf: $0) } }
            sendMedia(conn, cmd: 49, body: reply)
            log("สื่อ: version → ตอบ 3.1")
        case 64:
            sendMedia(conn, cmd: 65)
        case 96:
            sendMedia(conn, cmd: 97, body: Data("{\"state\":0}".utf8))
            log("สื่อ: config-extend len=\(body.count) → ตอบ state 0")
        case 112:
            log("สื่อ: data-start → เริ่มตัวเข้ารหัสภาพ \(canvasW)x\(canvasH)")
            startVideo()
            sendMedia(conn, cmd: 113)
            stage = "เชื่อมต่อสำเร็จ กำลังส่งภาพขึ้นจอ"
        case 114:
            sendNextFrame(conn)
        case 128:
            sendMedia(conn, cmd: 129)
            log("สื่อ: start-h264 → ตอบ 129")
        case 32:
            log("สื่อ: สัมผัสจากจอ len=\(body.count)")
        default:
            log("สื่อ: cmd ไม่รู้จัก \(cmd) len=\(body.count) (ไม่ตอบตามสเปก)")
        }
    }

    func startVideo() {
        auQueue = []
        awaitingKeyframe = true
        framesSent = 0
        let enc = H264StreamEncoder()
        encoder = enc
        enc.onDiagnosticLog = { [weak self] msg in Task { @MainActor in self?.log("สื่อ: \(msg)") } }
        enc.onEncodedAU = { [weak self] au in
            let data = au.annexBData; let isKey = au.isKeyFrame
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                if self.awaitingKeyframe && !isKey { return }
                if isKey { self.awaitingKeyframe = false }
                self.auQueue.append((data, isKey))
                while self.auQueue.count > 8 {
                    if let idx = self.auQueue.firstIndex(where: { !$0.1 }) { self.auQueue.remove(at: idx) } else { self.auQueue.removeFirst() }
                }
            }
        }
        location.requestAndStart()
        try? enc.reconfigureAndStart(H264StreamConfig(width: Int32(canvasW), height: Int32(canvasH), fps: 20, bitrateBps: 3_000_000, keyframeIntervalFrames: 30, stripSEI: false, audMode: .none, enableFileDump: false))
        mediaStarted = true
        renderTask?.cancel()
        renderTask = Task { @MainActor in
            var tick: Int64 = 0
            while !Task.isCancelled, self.isRunning {
                if let pb = DashFrameRenderer.render(width: self.canvasW, height: self.canvasH, tick: tick, speedKmh: self.location.speedKmh, headingDeg: self.location.headingDeg, framesSent: self.framesSent) {
                    self.encoder?.encode(pixelBuffer: pb)
                }
                tick += 1
                try? await Task.sleep(nanoseconds: 33_333_333)
            }
        }
    }

    func sendNextFrame(_ conn: NWConnection) {
        guard !auQueue.isEmpty else {
            // รอเฟรมสั้น ๆ แล้วลองอีกครั้ง ไม่ตอบเฟรมเปล่า
            Task { @MainActor in
                for _ in 0..<30 {
                    if !self.auQueue.isEmpty { break }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                if self.auQueue.isEmpty { self.log("สื่อ: จอขอเฟรมแต่ยังไม่มีภาพพร้อม"); return }
                self.writeFrame(conn)
            }
            return
        }
        writeFrame(conn)
    }

    func writeFrame(_ conn: NWConnection) {
        guard !auQueue.isEmpty else { return }
        let au = auQueue.removeFirst().0
        var out = Data()
        var size = Int32(au.count).littleEndian
        withUnsafeBytes(of: &size) { out.append(contentsOf: $0) }
        out.append(au)
        conn.send(content: out, completion: .contentProcessed { _ in })
        framesSent += 1
        var nals: [Int] = []
        var i = 0
        while i + 4 < au.count {
            if au[i] == 0 && au[i+1] == 0 && au[i+2] == 0 && au[i+3] == 1 {
                nals.append(Int(au[i+4] & 0x1F)); i += 4
            } else { i += 1 }
        }
        if nals.contains(5) { keyframesSent += 1 }
        lastNALs = "\(nals)"
        if framesSent <= 5 || framesSent % 30 == 0 || nals.contains(5) {
            log("สื่อ: ส่งเฟรม #\(framesSent) ขนาด \(au.count) ไบต์ NAL=\(nals)")
        }
    }
}

// MARK: - วาดภาพแดชบอร์ดลง pixel buffer
enum DashFrameRenderer {
    static func render(width: Int, height: Int, tick: Int64, speedKmh: Double = 0, headingDeg: Double = 0, framesSent: Int = 0) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true]
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb) == kCVReturnSuccess, let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        let w = CGFloat(width), h = CGFloat(height)
        // แบบสามช่องตามที่ Gemini Neon เสนอและวีอนุมัติ 28 ธ.ค. 2026
        // ซ้ายนำทาง กลางความเร็วตัวใหญ่ ขวาทิศ/เวลา พื้นดำอ่านแวบเดียวจบ
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let colW = w / 3
        ctx.setStrokeColor(CGColor(red: 0.25, green: 0.25, blue: 0.28, alpha: 1))
        ctx.setLineWidth(2)
        for x in [colW, colW * 2] {
            ctx.move(to: CGPoint(x: x, y: 24)); ctx.addLine(to: CGPoint(x: x, y: h - 24)); ctx.strokePath()
        }
        let green = UIColor(red: 0, green: 0.78, blue: 0.33, alpha: 1)
        let gold = UIColor(red: 1, green: 0.84, blue: 0, alpha: 1)
        let sky = UIColor(red: 0.31, green: 0.76, blue: 0.97, alpha: 1)
        // ซ้าย: ลูกศรนำทาง + เวลา
        draw(ctx, "↑", x: colW * 0.32, y: h * 0.52, size: h * 0.42, bold: true, color: green)
        draw(ctx, "ROUTE", x: 36, y: h * 0.30, size: h * 0.10, bold: true, color: .white)
        let f = DateFormatter(); f.dateFormat = "HH:mm"
        draw(ctx, f.string(from: Date()), x: 36, y: h * 0.12, size: h * 0.13, bold: false, color: sky)
        // กลาง: ความเร็ว GPS จริง เกิน 100 เปลี่ยนเป็นทอง
        let speed = Int(speedKmh.rounded())
        let speedText = "\(speed)"
        let speedSize = h * 0.52
        let speedW = CGFloat(speedText.count) * speedSize * 0.58
        draw(ctx, speedText, x: colW + (colW - speedW) / 2, y: h * 0.34, size: speedSize, bold: true,
             color: speed > 100 ? gold : .white)
        draw(ctx, "km/h", x: colW + colW * 0.38, y: h * 0.14, size: h * 0.11, bold: false, color: UIColor(white: 0.8, alpha: 1))
        // ขวา: ทิศ + สถานะ
        let dirs = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let dir = dirs[Int(((headingDeg + 22.5).truncatingRemainder(dividingBy: 360)) / 45) % 8]
        draw(ctx, dir, x: colW * 2 + 40, y: h * 0.58, size: h * 0.30, bold: true, color: green)
        draw(ctx, "\(Int(headingDeg.rounded()))°", x: colW * 2 + 44, y: h * 0.36, size: h * 0.13, bold: false, color: .white)
        draw(ctx, "CONNECTED", x: colW * 2 + 44, y: h * 0.20, size: h * 0.09, bold: true, color: sky)
        UIDevice.current.isBatteryMonitoringEnabled = true
        let batt = Int((UIDevice.current.batteryLevel * 100).rounded())
        draw(ctx, batt >= 0 ? "PHONE \(batt)%" : "PHONE --%", x: colW * 2 + 44, y: h * 0.09, size: h * 0.08, bold: false, color: UIColor(white: 0.85, alpha: 1))
        draw(ctx, "GPS \(speedKmh > 0 ? "OK" : "WAIT") · F\(framesSent)", x: 36, y: h * 0.03, size: h * 0.07, bold: false, color: UIColor(white: 0.7, alpha: 1))
        if framesSent < 150 {
            draw(ctx, "เชื่อมต่อสำเร็จ ✓", x: w * 0.36, y: h * 0.88, size: h * 0.11, bold: true, color: green)
        }
        // จุดวิ่งยืนยันภาพสด
        let px = 36 + CGFloat(tick % 240) / 240 * (w - 72)
        ctx.setFillColor(CGColor(red: 0.2, green: 0.9, blue: 0.5, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: px, y: 14, width: 16, height: 16))
        return pb
    }

    static func draw(_ ctx: CGContext, _ text: String, x: CGFloat, y: CGFloat, size: CGFloat, bold: Bool, color: UIColor) {
        let font = bold ? UIFont.boldSystemFont(ofSize: size) : UIFont.systemFont(ofSize: size)
        let attr: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attr))
        ctx.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, ctx)
    }
}
