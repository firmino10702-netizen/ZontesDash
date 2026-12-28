import Foundation
import Network
import UIKit

/// จัดการเชื่อมต่อ Wi-Fi หน้าปัดรถ และบังคับให้ NWConnection ส่งข้อมูลผ่าน Wi-Fi interface เท่านั้น
/// เพื่อให้ 4G/5G บน iPhone ยังคงใช้งานแผนที่และอินเทอร์เน็ตได้พร้อมกัน
@MainActor
final class DashWiFiManager: ObservableObject {
    @Published var wifiStatus: String = "ยังไม่เชื่อมต่อ"
    @Published var streamStatus: String = "หยุดอยู่"
    @Published var isConnected: Bool = false
    @Published var bytesSent: Int64 = 0
    @Published var localWiFiIP: String = "ไม่พบ (ไม่ได้เกาะ Wi-Fi?)"
    private var timeoutTask: Task<Void, Never>?

    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "local.zontesdash.wifi-stream", qos: .userInteractive)

    /// ก๊อปรหัส Wi-Fi รถที่ผู้ใช้กรอกเองลง Clipboard แล้วเปิดหน้า Settings
    /// ให้ผู้ใช้แตะเชื่อม Wi-Fi หน้าปัดรถเอง (Free Apple ID ใช้สิทธิ์เชื่อมอัตโนมัติไม่ได้)
    func copyPasswordAndOpenWiFiSettings(ssid: String, password: String) {
        guard !ssid.isEmpty else {
            wifiStatus = "กรุณาสแกน QR หรือระบุชื่อ Wi-Fi"
            return
        }
        if !password.isEmpty {
            UIPasteboard.general.string = password
            wifiStatus = "ก๊อปรหัส \(ssid) แล้ว แตะชื่อ Wi-Fi รถในหน้า Settings แล้ววางรหัส"
        } else {
            wifiStatus = "เปิดหน้า Settings แล้วแตะชื่อ Wi-Fi \(ssid)"
        }
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    /// เปิดช่องทาง TCP/UDP ออกทาง Wi-Fi interface ไปยังจอ TFT
    func refreshLocalIP() {
        let found = EventLogger.wifiIPv4Address() ?? "ไม่พบ (ไม่ได้เกาะ Wi-Fi?)"
        if found != localWiFiIP {
            localWiFiIP = found
            EventLogger.shared.log("IP Wi-Fi ของ iPhone (en0): \(localWiFiIP)")
        }
    }

    func connectStreamSocket(host: String, port: UInt16, useUDP: Bool) {
        disconnectStreamSocket()
        refreshLocalIP()
        EventLogger.shared.log("เริ่มต่อสตรีมไป \(host):\(port) (\(useUDP ? "UDP" : "TCP"))")

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            streamStatus = "Port ไม่ถูกต้อง"
            return
        }

        let parameters: NWParameters = useUDP ? .udp : .tcp
        // บังคับให้ออกทาง Wi-Fi interface เพื่อไม่ให้แย่งเส้นทางเน็ต 4G/5G
        parameters.requiredInterfaceType = .wifi
        parameters.prohibitExpensivePaths = false

        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: parameters)
        conn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                switch state {
                case .preparing:
                    self?.streamStatus = "กำลังเชื่อมจอ \(host):\(port)..."
                case .waiting(let err):
                    self?.streamStatus = "รอเส้นทางเครือข่าย: \(err.localizedDescription)"
                    EventLogger.shared.log("สตรีมรอเส้นทาง: \(err.localizedDescription)")
                case .ready:
                    self?.timeoutTask?.cancel()
                    self?.isConnected = true
                    self?.streamStatus = "พร้อมส่งภาพ (\(useUDP ? "UDP" : "TCP"))"
                    EventLogger.shared.log("สตรีมเชื่อมสำเร็จ \(host):\(port)")
                case .failed(let err):
                    self?.timeoutTask?.cancel()
                    self?.isConnected = false
                    self?.streamStatus = "เชื่อมไม่สำเร็จ: \(Self.describe(err))"
                    EventLogger.shared.log("สตรีมล้มเหลว \(host):\(port): \(Self.describe(err))")
                case .cancelled:
                    self?.isConnected = false
                    self?.streamStatus = "ตัดการเชื่อมต่อแล้ว"
                default:
                    break
                }
            }
        }

        connection = conn
        conn.start(queue: queue)
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled, let self, !self.isConnected else { return }
            self.streamStatus = "หมดเวลา 5 วินาที เชื่อม \(host):\(port) ไม่ได้ (IP/พอร์ตน่าจะผิด หรือจอไม่ตอบ)"
            EventLogger.shared.log("สตรีมหมดเวลา 5 วินาทีที่ \(host):\(port)")
            self.connection?.cancel()
            self.connection = nil
        }
    }

    private static func describe(_ err: NWError) -> String {
        switch err {
        case .posix(let code):
            switch code {
            case .ECONNREFUSED: return "ปลายทางปฏิเสธการเชื่อมต่อ (พอร์ตปิดหรือไม่มีบริการนี้)"
            case .ETIMEDOUT: return "หมดเวลา ปลายทางไม่ตอบ"
            case .EHOSTUNREACH: return "ไปไม่ถึงปลายทาง (คนละวงเครือข่ายหรือ IP ผิด)"
            case .ENETUNREACH: return "ไม่มีเส้นทางเครือข่าย (ยังไม่ได้เกาะ Wi-Fi รถ?)"
            default: return "POSIX \(code.rawValue): \(err.localizedDescription)"
            }
        default:
            return err.localizedDescription
        }
    }

    /// ส่งข้อมูลดิบ (เช่น H.264 Annex-B พร้อม Header ของจอ TFT)
    func sendPacket(_ data: Data) {
        guard let conn = connection else { return }
        conn.send(content: data, completion: .contentProcessed { [weak self] error in
            if error == nil {
                Task { @MainActor in
                    self?.bytesSent += Int64(data.count)
                }
            }
        })
    }

    func disconnectStreamSocket() {
        timeoutTask?.cancel()
        connection?.cancel()
        connection = nil
        isConnected = false
        streamStatus = "หยุดอยู่"
    }
}
