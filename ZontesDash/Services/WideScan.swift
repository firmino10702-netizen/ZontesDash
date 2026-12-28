//
//  WideScan.swift
//  ZontesDash v1.6 — สแกนพอร์ตกว้าง + ฟัง 8081 อย่างเดียว (อ่านอย่างเดียว)
//  - TCP connect อย่างเดียว ไม่ส่งไบต์ใด ๆ เลย ข้ามพอร์ต 23 เสมอ
//  - ยอมเฉพาะ IPv4 ส่วนตัวในวง Wi-Fi (en0) ปัจจุบัน บังคับออก Wi-Fi
//  - ชุดพอร์ตอิงเอกสาร OpenCfMoto/opencfmoto-ios (AGPL-3.0):
//    EasyConn สแกน 10915-10935, Yunmo fallback :8200
//

import Foundation
import Combine
import Network

@MainActor
final class WidePortScan: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var lines: [String] = []
    @Published private(set) var openPorts: [UInt16] = []

    private var task: Task<Void, Never>?
    private var connection: NWConnection?

    static let ports: [UInt16] = {
        var set = Set<UInt16>()
        for r in [10915...10935, 7000...7010, 8000...8010, 8080...8090] {
            for p in r { set.insert(UInt16(p)) }
        }
        for p in [8200, 8888, 9000, 10000, 18080, 27015, 37015, 49152] {
            set.insert(UInt16(p))
        }
        set.remove(23)
        return set.sorted()
    }()

    var exportText: String { lines.joined(separator: "\n") }

    private func log(_ text: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        lines.append("\(f.string(from: Date()))  สแกนกว้าง: \(EventLogger.scrub(text))")
        if lines.count > 500 { lines.removeFirst(lines.count - 500) }
    }

    func start(host rawHost: String) {
        guard !isRunning else { return }
        let host = rawHost.trimmingCharacters(in: .whitespaces)
        guard let wifi = WiFiIPv4.current() else {
            log("ไม่รับ: ยังไม่ได้เกาะ Wi-Fi"); return
        }
        guard let ip = IPv4Util.parse(host), IPv4Util.isPrivate(ip),
              wifi.contains(ip), ip != wifi.address else {
            log("ไม่รับ: IP ต้องเป็นส่วนตัวในวง Wi-Fi ปัจจุบัน และไม่ใช่ IP เครื่องนี้"); return
        }
        isRunning = true
        openPorts = []
        log("เริ่มสแกน \(host) · \(Self.ports.count) พอร์ต · connect อย่างเดียว timeout 700ms · ข้าม :23")
        task = Task { [weak self] in
            guard let self else { return }
            var refused = 0, timedOut = 0, failed = 0
            for port in Self.ports {
                if Task.isCancelled { break }
                let outcome = await self.connectOnce(host: host, port: port)
                switch outcome {
                case .open:
                    self.openPorts.append(port)
                    self.log("← :\(port) เปิด")
                case .refused: refused += 1
                case .timedOut:
                    timedOut += 1
                    self.log("← :\(port) หมดเวลา (อาจเปิดแต่เงียบ)")
                case .failed: failed += 1
                }
            }
            self.log("สรุป: เปิด \(self.openPorts.map(String.init).joined(separator: ", ")) · ปฏิเสธ \(refused) · หมดเวลา \(timedOut) · ล้มเหลว \(failed)")
            self.isRunning = false
        }
    }

    func stop() {
        task?.cancel()
        connection?.cancel()
        connection = nil
        if isRunning { log("หยุดโดยผู้ใช้") }
        isRunning = false
    }

    private func connectOnce(host: String, port: UInt16) async -> PortOutcome {
        await withCheckedContinuation { cont in
            let params = NWParameters.tcp
            params.requiredInterfaceType = .wifi
            guard let nwPort = NWEndpoint.Port(rawValue: port) else {
                cont.resume(returning: .failed("พอร์ตไม่ถูกต้อง")); return
            }
            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
            connection = conn
            var done = false
            let finish: @Sendable (PortOutcome) -> Void = { outcome in
                DispatchQueue.main.async {
                    guard !done else { return }
                    done = true
                    conn.cancel()
                    cont.resume(returning: outcome)
                }
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(.open)
                case .failed(let err):
                    if case .posix(let code) = err, code == .ECONNREFUSED {
                        finish(.refused)
                    } else { finish(.failed("\(err)")) }
                case .waiting(let err):
                    if case .posix(let code) = err, code == .ECONNREFUSED {
                        finish(.refused)
                    }
                default: break
                }
            }
            conn.start(queue: .global(qos: .utility))
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.7) {
                finish(.timedOut)
            }
        }
    }
}

@MainActor
final class Listen8081: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var lines: [String] = []

    private var connection: NWConnection?
    private var timer: Task<Void, Never>?
    private var totalBytes = 0
    private var firstBytes = Data()

    var exportText: String { lines.joined(separator: "\n") }

    private func log(_ text: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        lines.append("\(f.string(from: Date()))  ฟัง8081: \(EventLogger.scrub(text))")
        if lines.count > 500 { lines.removeFirst(lines.count - 500) }
    }

    func start(host rawHost: String) {
        guard !isRunning else { return }
        let host = rawHost.trimmingCharacters(in: .whitespaces)
        guard let wifi = WiFiIPv4.current() else {
            log("ไม่รับ: ยังไม่ได้เกาะ Wi-Fi"); return
        }
        guard let ip = IPv4Util.parse(host), IPv4Util.isPrivate(ip),
              wifi.contains(ip), ip != wifi.address else {
            log("ไม่รับ: IP ต้องเป็นส่วนตัวในวง Wi-Fi ปัจจุบัน และไม่ใช่ IP เครื่องนี้"); return
        }
        isRunning = true
        totalBytes = 0
        firstBytes = Data()
        log("ต่อ \(host):8081 ฟังอย่างเดียว ไม่ส่งไบต์ใด ๆ รอ 20 วินาที")
        let params = NWParameters.tcp
        params.requiredInterfaceType = .wifi
        let conn = NWConnection(host: NWEndpoint.Host(host), port: 8081, using: params)
        connection = conn
        conn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                switch state {
                case .ready:
                    self.log("เชื่อมติดแล้ว รอข้อมูลจากจอ…")
                    self.receiveLoop(conn)
                case .failed(let err):
                    self.log("เชื่อมล้มเหลว: \(err)")
                    self.finish()
                case .waiting(let err):
                    self.log("รอเส้นทาง: \(err)")
                default: break
                }
            }
        }
        conn.start(queue: .global(qos: .utility))
        timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard let self, self.isRunning, !Task.isCancelled else { return }
            self.log("ครบ 20 วินาที")
            self.finish()
        }
    }

    private func receiveLoop(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                if let data, !data.isEmpty {
                    self.totalBytes += data.count
                    if self.firstBytes.count < 64 {
                        self.firstBytes.append(data.prefix(64 - self.firstBytes.count))
                    }
                    let hex = self.firstBytes.map { String(format: "%02x", $0) }.joined(separator: " ")
                    let ascii = String(bytes: self.firstBytes.map { (32...126).contains($0) ? $0 : 46 },
                                       encoding: .ascii) ?? ""
                    self.log("ได้รับ +\(data.count) ไบต์ (รวม \(self.totalBytes)) · hex64แรก: \(hex) · ascii: \(ascii)")
                }
                if let error {
                    self.log("รับข้อมูลผิดพลาด: \(error)")
                    self.finish()
                } else if isComplete {
                    self.log("จอปิดสาย")
                    self.finish()
                } else {
                    self.receiveLoop(conn)
                }
            }
        }
    }

    private func finish() {
        timer?.cancel()
        connection?.cancel()
        connection = nil
        log("จบ: ได้รับรวม \(totalBytes) ไบต์")
        isRunning = false
    }

    func stop() {
        guard isRunning else { return }
        log("หยุดโดยผู้ใช้")
        finish()
    }
}
