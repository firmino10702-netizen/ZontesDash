//
//  BikeProbe.swift
//  ZontesDash
//
//  ทดสอบพอร์ต TCP แบบอ่านอย่างเดียวในวง Wi-Fi ของรถ (iOS 16+)
//  - ส่งออกเฉพาะ TCP connect และ (พอร์ตเว็บเท่านั้น) "GET / HTTP/1.0"
//    ที่ไม่มีข้อมูลประจำตัวรถหรือรหัสใด ๆ
//  - ยอมยิงเฉพาะ IPv4 ส่วนตัวที่อยู่ในซับเน็ตเดียวกับ Wi-Fi (en0) ปัจจุบัน
//  - บังคับใช้อินเทอร์เฟซ Wi-Fi ห้ามออกทางเครือข่ายมือถือ
//  - Info.plist ต้องมี NSLocalNetworkUsageDescription
//

import Foundation
import Combine
import Network
import Darwin

// MARK: - Models

struct ProbePort: Hashable, Identifiable, Sendable {
    let port: UInt16
    let name: String
    let speaksHTTP: Bool
    var id: UInt16 { port }

    /// พอร์ตที่พบบ่อยในหน้าปัด/กล้องจีน — เป็น "ผู้สมัคร" ไม่ใช่ค่าที่ยืนยันแล้วของ Zontes
    static let defaults: [ProbePort] = [
        .init(port: 80,   name: "HTTP / DVR CGI",           speaksHTTP: true),
        .init(port: 8080, name: "HTTP alt",                 speaksHTTP: true),
        .init(port: 8000, name: "HTTP alt",                 speaksHTTP: true),
        .init(port: 8081, name: "HTTP alt",                 speaksHTTP: true),
        .init(port: 81,   name: "HTTP alt",                 speaksHTTP: true),
        .init(port: 443,  name: "HTTPS (เชื่อมอย่างเดียว)",   speaksHTTP: false),
        .init(port: 554,  name: "RTSP",                     speaksHTTP: false),
        .init(port: 8554, name: "RTSP alt",                 speaksHTTP: false),
        .init(port: 3333, name: "Novatek notify",           speaksHTTP: false),
        .init(port: 7878, name: "Ambarella JSON",           speaksHTTP: false),
        .init(port: 7236, name: "Miracast / WFD",           speaksHTTP: false),
        .init(port: 5000, name: "misc / UPnP",              speaksHTTP: false),
        .init(port: 23,   name: "telnet (เชื่อมอย่างเดียว)",  speaksHTTP: false),
        .init(port: 22,   name: "ssh (เชื่อมอย่างเดียว)",     speaksHTTP: false),
    ]

    /// แปลง "80, 8080 554" เป็นรายการพอร์ต (ตัดซ้ำ, สูงสุด 64 พอร์ต)
    static func parseList(_ text: String) -> [ProbePort] {
        let known = Dictionary(uniqueKeysWithValues: defaults.map { ($0.port, $0) })
        var seen = Set<UInt16>()
        var out: [ProbePort] = []
        for token in text.split(whereSeparator: { ", ;\n\t".contains($0) }) {
            guard let p = UInt16(token), p > 0, seen.insert(p).inserted else { continue }
            out.append(known[p] ?? ProbePort(port: p, name: "custom", speaksHTTP: false))
            if out.count >= 64 { break }
        }
        return out
    }
}

enum PortOutcome: Equatable, Sendable {
    case open
    case refused
    case timedOut
    case failed(String)

    var label: String {
        switch self {
        case .open:             return "เชื่อมติด"
        case .refused:          return "ปฏิเสธ"
        case .timedOut:         return "หมดเวลา"
        case .failed(let why):  return "ล้มเหลว: \(why)"
        }
    }
}

struct ProbeResult: Identifiable, Sendable {
    let id = UUID()
    let host: String
    let port: ProbePort
    let outcome: PortOutcome
    let elapsedMs: Int
    let httpLines: [String]
}

struct ProbeLogEntry: Identifiable, Sendable {
    let id = UUID()
    let date: Date
    let stamp: String
    let text: String
}

// MARK: - IPv4 helpers

enum IPv4Util {
    static func parse(_ s: String) -> UInt32? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var value: UInt32 = 0
        for part in parts {
            guard (1...3).contains(part.count),
                  part.allSatisfy({ $0 >= "0" && $0 <= "9" }),
                  let byte = UInt8(part) else { return nil }
            value = (value << 8) | UInt32(byte)
        }
        return value
    }

    static func format(_ v: UInt32) -> String {
        "\((v >> 24) & 0xFF).\((v >> 16) & 0xFF).\((v >> 8) & 0xFF).\(v & 0xFF)"
    }

    /// 10/8, 172.16/12, 192.168/16
    static func isPrivate(_ v: UInt32) -> Bool {
        (v & 0xFF00_0000) == 0x0A00_0000 ||
        (v & 0xFFF0_0000) == 0xAC10_0000 ||
        (v & 0xFFFF_0000) == 0xC0A8_0000
    }
}

struct WiFiIPv4: Equatable, Sendable {
    let address: UInt32
    let netmask: UInt32

    var prefixLength: Int { netmask.nonzeroBitCount }
    var addressString: String { IPv4Util.format(address) }

    /// เดาเป็น host แรกของวง (.1 ใน /24) — เป็น "ค่าคาดการณ์" ไม่ใช่ gateway จริง
    var gatewayGuess: String? {
        guard prefixLength <= 30 else { return nil }
        let gw = (address & netmask) &+ 1
        return gw == address ? nil : IPv4Util.format(gw)
    }

    func contains(_ ip: UInt32) -> Bool {
        (ip & netmask) == (address & netmask)
    }

    /// อ่าน IPv4 + netmask ของ Wi-Fi (en0) จาก getifaddrs
    static func current(interface name: String = "en0") -> WiFiIPv4? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }

        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard String(cString: ifa.ifa_name) == name,
                  (ifa.ifa_flags & UInt32(IFF_UP)) != 0,
                  let addr = ifa.ifa_addr,
                  addr.pointee.sa_family == sa_family_t(AF_INET),
                  let mask = ifa.ifa_netmask else { continue }

            let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            let nm = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            guard ip != 0 else { continue }
            return WiFiIPv4(address: ip, netmask: nm)
        }
        return nil
    }
}

// MARK: - HTTP head summarizer

enum HTTPHead {
    /// header ที่อาจมี token/realm/ข้อมูลรถ → ปิดบังค่าก่อนเข้าบันทึก
    private static let redacted: Set<String> = [
        "set-cookie", "cookie", "authorization", "proxy-authorization",
        "www-authenticate", "proxy-authenticate"
    ]

    static func summarize(_ data: Data, maxHeaders: Int = 8) -> [String] {
        let end = data.range(of: Data("\r\n\r\n".utf8))?.lowerBound ?? data.endIndex
        let text = String(decoding: data[data.startIndex..<end], as: UTF8.self)
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)

        guard let first = lines.first else { return ["(ไม่มีข้อมูลตอบกลับ)"] }
        guard first.hasPrefix("HTTP/") else {
            return ["(ไม่ใช่ HTTP) " + clean(first, limit: 80)]
        }

        var out = [clean(first, limit: 120)]
        for line in lines.dropFirst().prefix(maxHeaders) {
            if let colon = line.firstIndex(of: ":") {
                let name = line[..<colon].trimmingCharacters(in: .whitespaces)
                if redacted.contains(name.lowercased()) {
                    out.append("\(name): [ปิดบัง]")
                    continue
                }
            }
            out.append(clean(line, limit: 160))
        }
        return out
    }

    /// แทนอักขระควบคุม/ไบนารีด้วย "·" และตัดความยาว
    static func clean(_ s: String, limit: Int) -> String {
        let mapped = String(s.unicodeScalars.map { scalar -> Character in
            (scalar.value < 0x20 || scalar.value == 0x7F || scalar == "\u{FFFD}")
                ? "·" : Character(scalar)
        })
        return mapped.count > limit ? String(mapped.prefix(limit)) + "…" : mapped
    }
}

// MARK: - Single-port TCP session

private struct RawProbe: Sendable {
    var outcome: PortOutcome
    var elapsedMs: Int
    var http: [String]
}

/// state ทั้งหมดถูกแตะบน `queue` (serial) เท่านั้น จึงปลอดภัยแม้ประกาศ @unchecked Sendable
private final class TCPProbeSession: @unchecked Sendable {
    private let host: String
    private let port: NWEndpoint.Port
    private let connectTimeout: TimeInterval
    private let httpTimeout: TimeInterval
    private let wantsHTTP: Bool
    private let queue: DispatchQueue

    private var connection: NWConnection?
    private var completion: (@Sendable (RawProbe) -> Void)?
    private var done = false
    private var connected = false
    private var startedAt: UInt64 = 0
    private var connectMs: Int?
    private var buffer = Data()

    private static let maxHTTPBytes = 8192

    init(host: String, port: NWEndpoint.Port,
         connectTimeout: TimeInterval, httpTimeout: TimeInterval, wantsHTTP: Bool) {
        self.host = host
        self.port = port
        self.connectTimeout = connectTimeout
        self.httpTimeout = httpTimeout
        self.wantsHTTP = wantsHTTP
        self.queue = DispatchQueue(label: "ZontesDash.BikeProbe.\(port.rawValue)")
    }

    func start(_ completion: @escaping @Sendable (RawProbe) -> Void) {
        queue.async {
            // ถูกยกเลิกก่อนเริ่มจริง
            if self.done {
                completion(RawProbe(outcome: .failed("ยกเลิก"), elapsedMs: 0, http: []))
                return
            }
            self.completion = completion

            let tcp = NWProtocolTCP.Options()
            tcp.connectionTimeout = Int(self.connectTimeout.rounded(.up)) + 1 // ให้ deadline ของเราตัดก่อน
            tcp.noDelay = true

            let params = NWParameters(tls: nil, tcp: tcp)
            params.requiredInterfaceType = .wifi
            params.prohibitedInterfaceTypes = [.cellular]
            params.preferNoProxies = true

            let conn = NWConnection(host: NWEndpoint.Host(self.host), port: self.port, using: params)
            self.connection = conn
            self.startedAt = DispatchTime.now().uptimeNanoseconds

            conn.stateUpdateHandler = { state in self.handle(state) }
            conn.start(queue: self.queue)

            self.queue.asyncAfter(deadline: .now() + self.connectTimeout) {
                if !self.connected { self.finish(.timedOut, http: []) }
            }
        }
    }

    func cancel() {
        queue.async { self.finish(.failed("ยกเลิก"), http: []) }
    }

    // MARK: private

    private var elapsedMs: Int {
        Int((DispatchTime.now().uptimeNanoseconds &- startedAt) / 1_000_000)
    }

    private func handle(_ state: NWConnection.State) {
        guard !done else { return }
        switch state {
        case .ready:
            guard !connected else { return }
            connected = true
            connectMs = elapsedMs
            if wantsHTTP { sendHTTPGet() } else { finish(.open, http: []) }

        case .waiting(let error), .failed(let error):
            // .waiting = Network.framework จะ retry เอง — สำหรับ probe ถือว่าได้ผลแล้ว
            if connected {
                finish(.open, http: httpSummary(note: "การเชื่อมต่อสะดุด: \(error)"))
            } else if connection?.currentPath?.unsatisfiedReason == .localNetworkDenied {
                finish(.failed("ไม่ได้รับสิทธิ์ Local Network"), http: [])
            } else {
                finish(Self.classify(error), http: [])
            }

        default:
            break
        }
    }

    private func sendHTTPGet() {
        let hostHeader = port.rawValue == 80 ? host : "\(host):\(port.rawValue)"
        // ไม่มีข้อมูลประจำตัวรถ/รหัสใด ๆ — มีแค่ IP ปลายทางและ UA ทั่วไป
        let request = "GET / HTTP/1.0\r\n"
            + "Host: \(hostHeader)\r\n"
            + "User-Agent: ZontesDash-Probe\r\n"
            + "Accept: */*\r\n"
            + "Connection: close\r\n\r\n"

        connection?.send(content: Data(request.utf8), completion: .contentProcessed { error in
            if let error {
                self.finish(.open, http: ["(ส่ง GET ไม่สำเร็จ: \(error))"])
                return
            }
            self.receiveMore()
        })

        queue.asyncAfter(deadline: .now() + httpTimeout) {
            self.finish(.open, http: self.httpSummary(note: "หมดเวลารอ HTTP \(self.httpTimeout)s"))
        }
    }

    private func receiveMore() {
        guard !done, let connection else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, isComplete, error in
            guard !self.done else { return }
            if let data, !data.isEmpty { self.buffer.append(data) }

            let headerDone = self.buffer.range(of: Data("\r\n\r\n".utf8)) != nil
            if headerDone || isComplete || error != nil || self.buffer.count >= Self.maxHTTPBytes {
                self.finish(.open, http: self.httpSummary(note: nil))
            } else {
                self.receiveMore()
            }
        }
    }

    private func httpSummary(note: String?) -> [String] {
        var lines = buffer.isEmpty ? ["(ไม่มีข้อมูลตอบกลับ)"] : HTTPHead.summarize(buffer)
        if let note { lines.append("(\(note))") }
        return lines
    }

    private func finish(_ outcome: PortOutcome, http: [String]) {
        guard !done else { return }
        done = true
        let ms = connectMs ?? (startedAt == 0 ? 0 : elapsedMs)
        if let c = connection {
            c.stateUpdateHandler = nil   // ตัด retain cycle
            c.cancel()
        }
        connection = nil
        let callback = completion
        completion = nil
        callback?(RawProbe(outcome: outcome, elapsedMs: ms, http: http))
    }

    private static func classify(_ error: NWError) -> PortOutcome {
        switch error {
        case .posix(let code):
            switch code {
            case .ECONNREFUSED:                         return .refused
            case .ETIMEDOUT:                            return .timedOut
            case .EHOSTUNREACH, .ENETUNREACH, .EHOSTDOWN:
                return .failed("ไปไม่ถึงโฮสต์ (\(code))")
            case .ENETDOWN:
                return .failed("เครือข่ายไม่พร้อม / สิทธิ์ Local Network?")
            default:
                return .failed("POSIX \(code.rawValue)")
            }
        default:
            return .failed("\(error)")
        }
    }
}

// MARK: - Public probe runner

@MainActor
final class BikeProbe: ObservableObject {
    @Published private(set) var results: [ProbeResult] = []
    @Published private(set) var log: [ProbeLogEntry] = []
    @Published private(set) var isRunning = false
    @Published private(set) var currentPort: UInt16?
    @Published private(set) var wifi: WiFiIPv4?

    var connectTimeout: TimeInterval = 1.5
    var httpTimeout: TimeInterval = 2.5
    var pauseBetweenPorts: TimeInterval = 0.2
    var maxLogEntries = 500

    private var runTask: Task<Void, Never>?

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    /// ค่าเริ่มต้นสำหรับช่อง host — คาดการณ์จากวง Wi-Fi ปัจจุบัน
    var suggestedHost: String { wifi?.gatewayGuess ?? "192.168.3.1" }

    func refreshWiFi() {
        let now = WiFiIPv4.current()
        guard now != wifi else { return }
        wifi = now
        if let now {
            addLog("Wi-Fi: \(now.addressString)/\(now.prefixLength) · gateway คาดการณ์ (ไม่ยืนยัน): \(now.gatewayGuess ?? "-")")
        } else {
            addLog("ไม่พบ IPv4 บน Wi-Fi (en0)")
        }
    }

    func start(host rawHost: String, ports: [ProbePort] = ProbePort.defaults) {
        guard !isRunning else { return }
        refreshWiFi()

        let input = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let ip = IPv4Util.parse(input) else {
            addLog("ไม่รับ: \"\(HTTPHead.clean(input, limit: 40))\" ไม่ใช่ IPv4"); return
        }
        guard IPv4Util.isPrivate(ip) else {
            addLog("ไม่รับ: \(IPv4Util.format(ip)) ไม่ใช่ IP วงส่วนตัว"); return
        }
        guard let wifi else {
            addLog("ไม่รับ: ยังไม่ได้เกาะ Wi-Fi"); return
        }
        guard wifi.contains(ip) else {
            addLog("ไม่รับ: \(IPv4Util.format(ip)) อยู่นอกวง \(wifi.addressString)/\(wifi.prefixLength)"); return
        }
        guard ip != wifi.address else {
            addLog("ไม่รับ: เป็น IP ของ iPhone เอง"); return
        }
        guard !ports.isEmpty else {
            addLog("ไม่มีพอร์ตให้ทดสอบ"); return
        }

        let host = IPv4Util.format(ip)
        let ct = connectTimeout, ht = httpTimeout, pause = pauseBetweenPorts
        results.removeAll()
        isRunning = true
        runTask = Task { [weak self] in
            await self?.run(host: host, ports: ports, connectTimeout: ct, httpTimeout: ht, pause: pause)
        }
    }

    func cancel() {
        guard isRunning else { return }
        addLog("ขอหยุด probe")
        runTask?.cancel()
    }

    func clearLog() { log.removeAll() }

    func exportLogText() -> String {
        log.map { "\($0.stamp) \($0.text)" }.joined(separator: "\n")
    }

    // MARK: private

    private func run(host: String, ports: [ProbePort],
                     connectTimeout: TimeInterval, httpTimeout: TimeInterval,
                     pause: TimeInterval) async {
        addLog("เริ่ม probe \(host) · \(ports.count) พอร์ต · timeout \(connectTimeout)s")

        for (index, port) in ports.enumerated() {
            if Task.isCancelled { break }
            currentPort = port.port
            addLog("→ :\(port.port) [\(port.name)]")

            let raw = await Self.probe(host: host, port: port,
                                       connectTimeout: connectTimeout, httpTimeout: httpTimeout)
            if Task.isCancelled {
                addLog("ยกเลิกระหว่างพอร์ต \(port.port)")
                break
            }

            results.append(ProbeResult(host: host, port: port, outcome: raw.outcome,
                                       elapsedMs: raw.elapsedMs, httpLines: raw.http))
            addLog("← :\(port.port) \(raw.outcome.label) (\(raw.elapsedMs) ms)")
            for line in raw.http { addLog("   \(line)") }

            if index < ports.count - 1, pause > 0 {
                try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
            }
        }

        let open = results.filter { $0.outcome == .open }.map { String($0.port.port) }
        let refused = results.filter { $0.outcome == .refused }.count
        let timedOut = results.filter { $0.outcome == .timedOut }.count
        let failed = results.filter {
            if case .failed = $0.outcome { return true } else { return false }
        }.count
        addLog("สรุป: เปิด [\(open.isEmpty ? "-" : open.joined(separator: ", "))] · ปฏิเสธ \(refused) · หมดเวลา \(timedOut) · ล้มเหลว \(failed)")

        currentPort = nil
        isRunning = false
        runTask = nil
    }

    private nonisolated static func probe(host: String, port: ProbePort,
                                          connectTimeout: TimeInterval,
                                          httpTimeout: TimeInterval) async -> RawProbe {
        guard let nwPort = NWEndpoint.Port(rawValue: port.port) else {
            return RawProbe(outcome: .failed("พอร์ตไม่ถูกต้อง"), elapsedMs: 0, http: [])
        }
        let session = TCPProbeSession(host: host, port: nwPort,
                                      connectTimeout: connectTimeout,
                                      httpTimeout: httpTimeout,
                                      wantsHTTP: port.speaksHTTP)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<RawProbe, Never>) in
                session.start { continuation.resume(returning: $0) }
            }
        } onCancel: {
            session.cancel()
        }
    }

    private func addLog(_ text: String) {
        let now = Date()
        log.append(ProbeLogEntry(date: now,
                                 stamp: Self.stampFormatter.string(from: now),
                                 text: text))
        if log.count > maxLogEntries {
            log.removeFirst(log.count - maxLogEntries)
        }
    }
}