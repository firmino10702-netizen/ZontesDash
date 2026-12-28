import Combine
import Foundation

/// บันทึกเหตุการณ์ในแอปพร้อมประทับเวลา ใช้วินิจฉัยหน้างานแทนการเดาสาเหตุ
@MainActor
final class EventLogger: ObservableObject {
    static let shared = EventLogger()

    @Published private(set) var lines: [String] = []

    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private init() {}

    func log(_ message: String) {
        let stamp = formatter.string(from: Date())
        lines.append("[\(stamp)] \(Self.scrub(message))")
        if lines.count > 500 {
            lines.removeFirst(lines.count - 500)
        }
    }

    func clear() {
        lines.removeAll()
        log("ล้างบันทึกแล้ว")
    }

    /// ปิดบังข้อมูลอ่อนไหวตั้งแต่ต้นทางก่อนเข้าบันทึก (v1.5)
    static func scrub(_ message: String) -> String {
        var out = message
        let patterns = [
            #"(?i)\b(pwd|password|pass|sn|mac|ssid|name|motoData|token|key)\s*[:=]\s*[^\s&,;\]}"]+"#,
            #"(?i)"(pwd|password|sn|mac|ssid|name|motoData|token)"\s*:\s*"[^"]*""#,
            #"(?i)\bZT_[A-Za-z0-9_]+"#,
            #"(?i)\b(?:[0-9a-f]{2}:){5}[0-9a-f]{2}\b"#,
            #"(?i)\b[0-9a-f]{32,}\b"#,
            #"[A-Za-z0-9+/]{80,}={0,2}"#
        ]
        for pattern in patterns {
            out = out.replacingOccurrences(of: pattern, with: "***", options: .regularExpression)
        }
        return out
    }

    var allText: String {
        lines.joined(separator: "\n")
    }

    /// IP Wi-Fi จริงของ iPhone บน interface en0 (nil ถ้าไม่ได้เกาะ Wi-Fi)
    static func wifiIPv4Address() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            let interface = current.pointee
            let name = String(cString: interface.ifa_name)
            if name == "en0", let addr = interface.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                               &hostname, socklen_t(hostname.count),
                               nil, 0, NI_NUMERICHOST) == 0 {
                    address = String(cString: hostname)
                }
            }
            pointer = interface.ifa_next
        }
        return address
    }
}
