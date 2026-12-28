//
//  ZontesSubsystems.swift
//  ZontesDash — โมดูลย่อยทุกระบบของ Zontes 368G ETC 2026 v2 (ZT1P79MP-A)
//  หลักการ: ระบบที่มีหลักฐานจริงทำงานทันที / ระบบที่ยังไม่มีเฟรมจริงแสดงโครงพร้อมเหตุผลชัด ห้ามเดาคำสั่งรถ
//

import Foundation
import SwiftUI
import Combine
import AVKit

// MARK: - 1. Subsystem Readiness Model

enum ZontesSubsystemReadiness: Equatable {
    case active(String)
    case partial(String)
    case pendingEvidence(String)
    case hardwareLocked(String)

    var badgeText: String {
        switch self {
        case .active: return "พร้อมใช้"
        case .partial: return "ใช้ได้บางส่วน"
        case .pendingEvidence: return "รอหลักฐานจริง"
        case .hardwareLocked: return "คงโรงงาน"
        }
    }

    var reasonText: String {
        switch self {
        case .active(let r), .partial(let r), .pendingEvidence(let r), .hardwareLocked(let r):
            return r
        }
    }

    var tintColor: Color {
        switch self {
        case .active: return Color(red: 0.0, green: 0.85, blue: 0.45)
        case .partial: return Color(red: 1.0, green: 0.72, blue: 0.0)
        case .pendingEvidence: return Color(red: 0.45, green: 0.72, blue: 1.0)
        case .hardwareLocked: return Color(white: 0.55)
        }
    }
}

// MARK: - 2. Rear Camera / DVR Subsystem (DVR=3 บน 192.168.3.x — ไม่เดา URL)

@MainActor
final class ZontesRearCameraManager: ObservableObject {
    @Published var verifiedStreamURLString: String = ""
    @Published private(set) var player: AVPlayer? = nil
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var statusNote: String = "ยืนยัน DVR=3 จาก Carbit QR (วง 192.168.3.x) แต่ยังไม่มี URL สตรีมจริงของ JC_368GV25_* จึงยังไม่เดา"

    let readiness: ZontesSubsystemReadiness = .pendingEvidence(
        "พบ DVR=3 ใน QR รถ แต่ยังไม่จับ RTSP/HTTP URL จริงของรุ่น JC_368GV25_*"
    )

    init() {}

    /// เปิดเล่นเฉพาะเมื่อผู้ใช้กรอก URL จริงที่จับได้จากรถ/แอปเก่าแล้วเท่านั้น
    func openVerifiedStream() {
        let trimmed = verifiedStreamURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              ["http", "https", "rtsp"].contains(scheme) else {
            statusNote = "กรุณาวาง URL จริงที่จับได้ (เช่น http://192.168.3.x/... หรือ rtsp://...) — ระบบไม่เดา URL"
            return
        }
        let newPlayer = AVPlayer(url: url)
        self.player = newPlayer
        newPlayer.play()
        self.isPlaying = true
        self.statusNote = "กำลังเปิดสตรีมจาก URL ที่ผู้ใช้ระบุ"
    }

    func stopStream() {
        player?.pause()
        player = nil
        isPlaying = false
        statusNote = "หยุดแสดงภาพกล้องแล้ว"
    }
}

// MARK: - 3. TPMS Tire Pressure Subsystem (รอเฟรมจริง — ไม่เดาค่า)

struct ZontesTireReading: Equatable {
    var pressurePSI: Double? = nil
    var temperatureC: Double? = nil
    var updatedAt: Date? = nil

    var psiText: String {
        guard let psi = pressurePSI else { return "-- PSI" }
        return String(format: "%.1f PSI", psi)
    }

    var tempText: String {
        guard let c = temperatureC else { return "-- °C" }
        return String(format: "%.0f °C", c)
    }
}

@MainActor
final class ZontesTPMSManager: ObservableObject {
    @Published private(set) var front = ZontesTireReading()
    @Published private(set) var rear = ZontesTireReading()
    @Published private(set) var readiness: ZontesSubsystemReadiness = .pendingEvidence(
        "ยังไม่พบเฟรม BLE/AT ลมยางที่ยืนยันแล้วจากรถรุ่นนี้ — ไม่แสดงค่าจำลอง"
    )

    init() {}

    /// เรียกเมื่อจับและถอดรหัสเฟรม TPMS จริงจากรถได้ในอนาคต
    func ingestVerifiedTPMS(frontPSI: Double?, frontTempC: Double?, rearPSI: Double?, rearTempC: Double?) {
        let now = Date()
        if frontPSI != nil || frontTempC != nil {
            front = ZontesTireReading(pressurePSI: frontPSI, temperatureC: frontTempC, updatedAt: now)
        }
        if rearPSI != nil || rearTempC != nil {
            rear = ZontesTireReading(pressurePSI: rearPSI, temperatureC: rearTempC, updatedAt: now)
        }
        readiness = .active("รับค่าลมยางจริงจากเซนเซอร์รถแล้ว")
    }
}

// MARK: - 4. Handlebar Joystick Subsystem (คงโรงงาน)

@MainActor
final class ZontesHandlebarController: ObservableObject {
    @Published private(set) var lastEventDescription: String = "ไม่มีสัญญาณเข้า"
    let readiness: ZontesSubsystemReadiness = .hardwareLocked(
        "ปุ่มแฮนด์ joystick คงโรงงาน ไม่ส่งสัญญาณออกมาทาง BLE/Wi-Fi จึงไม่จำลองหรือเดาปุ่ม"
    )

    init() {}
}

// MARK: - 5. Vehicle Info Subsystem (ข้อมูลจริงรุ่นรถ + ค่าดิบ 10,008)

@MainActor
final class ZontesVehicleInfoStore: ObservableObject {
    let modelName = "Zontes 368G ETC 2026 (v2)"
    let engineCode = "ZT1P79MP-A"
    let wifiSubnet = "192.168.3.x"
    let pxcPorts = "10922 / 10921 / 10920"

    @Published var raw10008Field1: String = "--"
    @Published var raw10008Field2: String = "--"
    @Published var odometerKm: String = "--"
    @Published var fuelLevel: String = "--"
    @Published var rpmText: String = "--"

    let readiness: ZontesSubsystemReadiness = .partial(
        "แสดงข้อมูลรุ่นรถจริงและค่าดิบ 10,008 จาก PKE — เลขไมล์/น้ำมัน/วัดรอบรอจับเฟรม telemetry จริง"
    )

    init() {}

    func syncFrom10008(_ result: ZontesPKEQuery10008Result?) {
        guard let r = result else { return }
        raw10008Field1 = r.rawField1
        raw10008Field2 = r.rawField2
    }
}

// MARK: - 6. Unified App Hub (รวมทุกระบบไว้ที่เดียว)

@MainActor
final class ZontesAppHub: ObservableObject {
    let pxcSession: PXCSession
    let pkeClient: ZontesPKEATClient
    let rearCamera: ZontesRearCameraManager
    let tpms: ZontesTPMSManager
    let handlebar: ZontesHandlebarController
    let vehicleInfo: ZontesVehicleInfoStore

    @Published var isPXCStreaming: Bool = false
    @Published var framesSentCount: Int = 0
    @Published var recentPXCLogs: [String] = []

    private var cancellables = Set<AnyCancellable>()

    init() {
        self.pxcSession = PXCSession.shared
        self.pkeClient = ZontesPKEATClient()
        self.rearCamera = ZontesRearCameraManager()
        self.tpms = ZontesTPMSManager()
        self.handlebar = ZontesHandlebarController()
        self.vehicleInfo = ZontesVehicleInfoStore()



        self.pxcSession.$framesSent.receive(on: DispatchQueue.main).sink { [weak self] v in self?.framesSentCount = v }.store(in: &cancellables)
        self.pxcSession.$isRunning.receive(on: DispatchQueue.main).sink { [weak self] v in self?.isPXCStreaming = v }.store(in: &cancellables)
        self.pxcSession.$lines.receive(on: DispatchQueue.main).sink { [weak self] v in self?.recentPXCLogs = Array(v.suffix(40).reversed()) }.store(in: &cancellables)
        self.pkeClient.$lastQuery10008
            .receive(on: DispatchQueue.main)
            .sink { [weak self] res in
                self?.vehicleInfo.syncFrom10008(res)
            }
            .store(in: &cancellables)
    }

    func togglePXCStream() {
        if isPXCStreaming {
            pxcSession.stop()
            isPXCStreaming = false
        } else {
            do {
                pxcSession.start(host: "192.168.3.1")
                isPXCStreaming = true
            } catch {
                recentPXCLogs.insert("[PXC] เปิดพอร์ต 10920 ไม่สำเร็จ: \(error.localizedDescription)", at: 0)
            }
        }
    }
}

// MARK: - 7. Shared Dark Theme Components (พื้นดำ การ์ดมนเทาเข้ม ปุ่มฟ้าใหญ่)

enum ZontesOldAppTheme {
    static let background = Color.black
    static let card = Color(red: 0.11, green: 0.11, blue: 0.12)       // เทาเข้ม #1C1C1E
    static let cardStroke = Color.white.opacity(0.08)
    static let accentBlue = Color(red: 0.04, green: 0.52, blue: 1.0)  // ฟ้าสด #0A84FF
    static let textPrimary = Color.white
    static let textSecondary = Color(white: 0.68)
}

struct ZontesDarkCard<Content: View>: View {
    private let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ZontesOldAppTheme.card)
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(ZontesOldAppTheme.cardStroke, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

struct ZontesPrimaryBlueButton: View {
    let title: String
    let systemImage: String
    let isDestructive: Bool
    let action: () -> Void

    init(title: String, systemImage: String, isDestructive: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.isDestructive = isDestructive
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 20, weight: .semibold))
                Text(title)
                    .font(.system(size: 18, weight: .bold))
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(isDestructive ? Color.red : ZontesOldAppTheme.accentBlue)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

struct ZontesReadinessPill: View {
    let readiness: ZontesSubsystemReadiness

    var body: some View {
        Text(readiness.badgeText)
            .font(.system(size: 12, weight: .bold))
            .foregroundColor(readiness.tintColor)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(readiness.tintColor.opacity(0.16))
            .clipShape(Capsule())
    }
}

struct ZontesPageHeader: View {
    let title: String
    let subtitle: String?

    init(title: String, subtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 34, weight: .bold))
                    .foregroundColor(.white)
                if let sub = subtitle {
                    Text(sub)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(ZontesOldAppTheme.textSecondary)
                }
            }
            Spacer()
            AppVersionBadge()
        }
    }
}
