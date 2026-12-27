import Foundation
import Network
import NetworkExtension

/// จัดการเชื่อมต่อ Wi-Fi หน้าปัดรถ และบังคับให้ NWConnection ส่งข้อมูลผ่าน Wi-Fi interface เท่านั้น
/// เพื่อให้ 4G/5G บน iPhone ยังคงใช้งานแผนที่และอินเทอร์เน็ตได้พร้อมกัน
@MainActor
final class DashWiFiManager: ObservableObject {
    @Published var wifiStatus: String = "ยังไม่เชื่อมต่อ"
    @Published var streamStatus: String = "หยุดอยู่"
    @Published var isConnected: Bool = false
    @Published var bytesSent: Int64 = 0

    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "local.zontesdash.wifi-stream", qos: .userInteractive)

    /// เชื่อมต่อ Wi-Fi หน้าปัดรถจากค่าที่สแกน QR ได้
    func joinBikeWiFi(ssid: String, password: String) {
        guard !ssid.isEmpty else {
            wifiStatus = "กรุณาสแกน QR หรือระบุชื่อ Wi-Fi"
            return
        }
        wifiStatus = "กำลังเชื่อมต่อ \(ssid)..."

        let config = password.isEmpty
            ? NEHotspotConfiguration(ssid: ssid)
            : NEHotspotConfiguration(ssid: ssid, passphrase: password, isWEP: false)
        config.joinOnce = false

        NEHotspotConfigurationManager.shared.apply(config) { [weak self] error in
            Task { @MainActor in
                if let error {
                    let nsError = error as NSError
                    // Already associated (error code 13) ถือว่าเชื่อมต่อแล้ว
                    if nsError.domain == NEHotspotConfigurationErrorDomain && nsError.code == 13 {
                        self?.wifiStatus = "เชื่อมต่อ \(ssid) อยู่แล้ว"
                    } else {
                        self?.wifiStatus = "ต่อ Wi-Fi ไม่สำเร็จ: \(error.localizedDescription)"
                    }
                } else {
                    self?.wifiStatus = "เชื่อมต่อ \(ssid) สำเร็จ"
                }
            }
        }
    }

    /// เปิดช่องทาง TCP/UDP ออกทาง Wi-Fi interface ไปยังจอ TFT
    func connectStreamSocket(host: String, port: UInt16, useUDP: Bool) {
        disconnectStreamSocket()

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
                case .ready:
                    self?.isConnected = true
                    self?.streamStatus = "พร้อมส่งภาพ (\(useUDP ? "UDP" : "TCP"))"
                case .failed(let err):
                    self?.isConnected = false
                    self?.streamStatus = "เชื่อมไม่สำเร็จ: \(err.localizedDescription)"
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
        connection?.cancel()
        connection = nil
        isConnected = false
        streamStatus = "หยุดอยู่"
    }
}
