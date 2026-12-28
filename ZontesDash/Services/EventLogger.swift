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
        lines.append("[\(stamp)] \(message)")
        if lines.count > 500 {
            lines.removeFirst(lines.count - 500)
        }
    }

    func clear() {
        lines.removeAll()
        log("ล้างบันทึกแล้ว")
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
