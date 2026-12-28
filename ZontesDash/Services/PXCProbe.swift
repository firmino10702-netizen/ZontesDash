import Combine
import Foundation
import Network

/// เคาะจอ PXC แบบฟังอย่างเดียว (v1.5)
/// โปรโตคอล/ค่าคงที่ probe อ้างอิงเอกสารสเปกของโครงการ open source
/// OpenCfMoto / opencfmoto-ios (AGPL-3.0): https://github.com/zanderp/open-cfmoto
/// และ https://github.com/Kevinparra535/opencfmoto-ios
/// มือถือเปิด listener 10922/10921/10920 ส่ง probe frame ไปจอ :10930 แล้วรอจอต่อกลับ
/// โมดูลนี้ไม่ส่งคำสั่งควบคุม/เขียนใด ๆ นอกจาก probe frame เดียว และไม่แตะ telnet
@MainActor
final class PXCProbe: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var lines: [String] = []

    private var listeners: [NWListener] = []
    private var connections: [NWConnection] = []
    private var probeConnection: NWConnection?
    private var stopTask: Task<Void, Never>?
    private let queue = DispatchQueue(label: "pxc.probe")

    private static let listenPorts: [UInt16] = [10922, 10921, 10920]

    func start(host: String) {
        guard !isRunning else { return }
        let target = host.trimmingCharacters(in: .whitespaces)
        guard !target.isEmpty else { log("PXC: ไม่ได้ใส่ IP จอรถ"); return }
        isRunning = true
        log("PXC: เริ่มเคาะจอ \(target):10930 (ฟังอย่างเดียว ไม่ส่งคำสั่งควบคุม)")
        if let ip = EventLogger.wifiIPv4Address() {
            log("PXC: IP Wi-Fi เครื่องนี้ \(ip)")
        } else {
            log("PXC: ไม่พบ IP Wi-Fi — เกาะ Wi-Fi รถก่อน ไม่งั้นจอต่อกลับไม่ได้")
        }
        startListeners()
        // ให้ listener พร้อมก่อนส่ง probe ตามสเปก
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard self.isRunning else { return }
            self.sendProbe(host: target)
        }
        stopTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 25_000_000_000)
            guard !Task.isCancelled, self.isRunning else { return }
            self.log("PXC: ครบ 25 วินาที หยุดฟังอัตโนมัติ")
            self.stop()
        }
    }

    func stop() {
        stopTask?.cancel(); stopTask = nil
        probeConnection?.cancel(); probeConnection = nil
        connections.forEach { $0.cancel() }; connections = []
        listeners.forEach { $0.cancel() }; listeners = []
        if isRunning { log("PXC: หยุดแล้ว") }
        isRunning = false
    }

    var exportText: String { lines.joined(separator: "\n") }

    private func log(_ message: String) {
        let stamp = DateFormatter.pxc.string(from: Date())
        let line = "\(stamp)  \(EventLogger.scrub(message))"
        lines.append(line)
        if lines.count > 300 { lines.removeFirst(lines.count - 300) }
        EventLogger.shared.log(message)
    }

    private func startListeners() {
        for port in Self.listenPorts {
            guard let nwPort = NWEndpoint.Port(rawValue: port) else { continue }
            let params = NWParameters.tcp
            params.requiredInterfaceType = .wifi
            params.allowLocalEndpointReuse = true
            do {
                let listener = try NWListener(using: params, on: nwPort)
                listener.stateUpdateHandler = { [weak self] state in
                    Task { @MainActor in
                        guard let self else { return }
                        switch state {
                        case .ready: self.log("PXC: listener :\(port) พร้อม")
                        case .failed(let err): self.log("PXC: listener :\(port) พัง: \(err.localizedDescription)")
                        case .cancelled: break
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
                log("PXC: เปิด listener :\(port) ไม่ได้: \(error.localizedDescription)")
            }
        }
    }

    private func accept(_ conn: NWConnection, localPort: UInt16) {
        connections.append(conn)
        log("PXC: จอต่อกลับมาที่ :\(localPort) แล้ว")
        conn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                switch state {
                case .ready: self.log("PXC: สาย :\(localPort) พร้อมรับข้อมูล")
                case .failed(let err): self.log("PXC: สาย :\(localPort) พัง: \(err.localizedDescription)")
                case .cancelled: self.log("PXC: สาย :\(localPort) ปิด")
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
                guard let self else { return }
                var buf = buffer
                if let data, !data.isEmpty {
                    buf.append(data)
                    self.describe(buffer: &buf, localPort: localPort)
                }
                if let error {
                    self.log("PXC: สาย :\(localPort) อ่านพลาด: \(error.localizedDescription)")
                    return
                }
                if isComplete {
                    self.log("PXC: จอปิดสาย :\(localPort) (ค้างในบัฟเฟอร์ \(buf.count) ไบต์)")
                    return
                }
                self.receiveLoop(conn, localPort: localPort, buffer: buf)
            }
        }
    }

    /// แยกเฟรม CmdBaseHead (16 ไบต์ LE: cmd,totalLen,magic=cmd^totalLen,reserved)
    /// ลงบันทึกเฉพาะ cmd ความยาว และชื่อคีย์ JSON ไม่ลงค่า
    private func describe(buffer: inout Data, localPort: UInt16) {
        while buffer.count >= 16 {
            let cmd = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: Int32.self) }
            let totalLen = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int32.self) }
            let magic = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: Int32.self) }
            guard (cmd ^ totalLen) == magic, totalLen >= 16, totalLen <= 1_000_000 else {
                log("PXC: :\(localPort) ข้อมูล \(buffer.count) ไบต์ ไม่ใช่เฟรม CmdBaseHead (cmd=\(String(format: "0x%x", UInt32(bitPattern: cmd))))")
                buffer.removeAll()
                return
            }
            guard buffer.count >= Int(totalLen) else { return }
            let payload = buffer.subdata(in: 16..<Int(totalLen))
            var detail = "payload \(payload.count) ไบต์"
            if let obj = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] {
                detail += " คีย์ JSON: \(obj.keys.sorted().joined(separator: ","))"
            }
            log("PXC: :\(localPort) เฟรม cmd=\(String(format: "0x%x", UInt32(bitPattern: cmd))) \(detail)")
            buffer.removeSubrange(0..<Int(totalLen))
        }
    }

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
                    let frame = Self.probeFrame()
                    conn.send(content: frame, completion: .contentProcessed { err in
                        Task { @MainActor in
                            if let err {
                                self.log("PXC: ส่ง probe พลาด: \(err.localizedDescription)")
                            } else {
                                self.log("PXC: ส่ง probe ไป \(host):10930 แล้ว (\(frame.count) ไบต์) รอคำตอบ")
                                self.readProbeReply(conn)
                            }
                        }
                    })
                case .failed(let err):
                    self.log("PXC: ต่อ probe \(host):10930 พัง: \(err.localizedDescription)")
                case .waiting(let err):
                    self.log("PXC: probe รอเส้นทาง: \(err.localizedDescription)")
                default: break
                }
            }
        }
        conn.start(queue: queue)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if self.probeConnection === conn {
                self.log("PXC: probe ไม่มีคำตอบใน 6 วินาที (ยังฟังต่อถึงครบ 25 วิ)")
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
                    var buf = data
                    self.log("PXC: probe ตอบกลับ \(data.count) ไบต์")
                    self.describe(buffer: &buf, localPort: 10930)
                    if let text = String(data: data, encoding: .utf8), text.contains("\"status\":true") {
                        self.log("PXC: จอรับ probe แล้ว (status true) รอจอต่อกลับมาที่ 10920-10922")
                    } else if let text = String(data: data, encoding: .utf8), text.contains("\"status\":false") {
                        self.log("PXC: จอปฏิเสธ probe (status false) — ลองเปิดหน้าเชื่อมต่อ/QR บนจอค้างไว้")
                    }
                } else if let error {
                    self.log("PXC: อ่านคำตอบ probe พลาด: \(error.localizedDescription)")
                } else {
                    self.log("PXC: จอปิดสาย probe โดยไม่ตอบ")
                }
                conn.cancel()
                if self.probeConnection === conn { self.probeConnection = nil }
            }
        }
    }

    /// probe frame ตามสเปก PXC: cmd 0x70000010 + JSON (ค่าคงที่จาก OpenCfMoto AGPL-3.0)
    static func probeFrame() -> Data {
        let payload = Data(#"{"phoneType":"Android","packageName":"com.cfmoto.cfmotointernational"}"#.utf8)
        let cmd: Int32 = 0x70000010
        let totalLen = Int32(16 + payload.count)
        var frame = Data()
        for value in [cmd, totalLen, cmd ^ totalLen, Int32(0)] {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { frame.append(contentsOf: $0) }
        }
        frame.append(payload)
        return frame
    }
}

private extension DateFormatter {
    static let pxc: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()
}
