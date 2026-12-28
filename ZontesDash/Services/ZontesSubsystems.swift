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

public enum ZontesSubsystemReadiness: Equatable {
    case active(String)
    case partial(String)
    case pendingEvidence(String)
    case hardwareLocked(String)

    public var badgeText: String {
        switch self {
        case .active: return "พร้อมใช้"
        case .partial: return "ใช้ได้บางส่วน"
        case .pendingEvidence: return "รอหลักฐานจริง"
        case .hardwareLocked: return "คงโรงงาน"
        }
    }

    public var reasonText: String {
        switch self {
        case .active(let r), .partial(let r), .pendingEvidence(let r), .hardwareLocked(let r):
            return r
        }
    }

    public var tintColor: Color {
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
public final class ZontesRearCameraManager: ObservableObject {
    @Published public var verifiedStreamURLString: String = ""
    @Published public private(set) var player: AVPlayer? = nil
    @Published public private(set) var isPlaying: Bool = false
    @Published public private(set) var statusNote: String = "ยืนยัน DVR=3 จาก Carbit QR (วง 192.168.3.x) แต่ยังไม่มี URL สตรีมจริงของ JC_368GV25_* จึงยังไม่เดา"

    public let readiness: ZontesSubsystemReadiness = .pendingEvidence(
        "พบ DVR=3 ใน QR รถ แต่ยังไม่จับ RTSP/HTTP URL จริงของรุ่น JC_368GV25_*"
    )

    public init() {}

    /// เปิดเล่นเฉพาะเมื่อผู้ใช้กรอก URL จริงที่จับได้จากรถ/แอปเก่าแล้วเท่านั้น
    public func openVerifiedStream() {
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

    public func stopStream() {
        player?.pause()
        player = nil
        isPlaying = false
        statusNote = "หยุดแสดงภาพกล้องแล้ว"
    }
}

// MARK: - 3. TPMS Tire Pressure Subsystem (รอเฟรมจริง — ไม่เดาค่า)

public struct ZontesTireReading: Equatable {
    public var pressurePSI: Double? = nil
    public var temperatureC: Double? = nil
    public var updatedAt: Date? = nil

    public var psiText: String {
        guard let psi = pressurePSI else { return "-- PSI" }
        return String(format: "%.1f PSI", psi)
    }

    public var tempText: String {
        guard let c = temperatureC else { return "-- °C" }
        return String(format: "%.0f °C", c)
    }
}

@MainActor
public final class ZontesTPMSManager: ObservableObject {
    @Published public private(set) var front = ZontesTireReading()
    @Published public private(set) var rear = ZontesTireReading()
    @Published public private(set) var readiness: ZontesSubsystemReadiness = .pendingEvidence(
        "ยังไม่พบเฟรม BLE/AT ลมยางที่ยืนยันแล้วจากรถรุ่นนี้ — ไม่แสดงค่าจำลอง"
    )

    public init() {}

    /// เรียกเมื่อจับและถอดรหัสเฟรม TPMS จริงจากรถได้ในอนาคต
    public func ingestVerifiedTPMS(frontPSI: Double?, frontTempC: Double?, rearPSI: Double?, rearTempC: Double?) {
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
public final class ZontesHandlebarController: ObservableObject {
    @Published public private(set) var lastEventDescription: String = "ไม่มีสัญญาณเข้า"
    public let readiness: ZontesSubsystemReadiness = .hardwareLocked(
        "ปุ่มแฮนด์ joystick คงโรงงาน ไม่ส่งสัญญาณออกมาทาง BLE/Wi-Fi จึงไม่จำลองหรือเดาปุ่ม"
    )

    public init() {}
}

// MARK: - 5. Vehicle Info Subsystem (ข้อมูลจริงรุ่นรถ + ค่าดิบ 10,008)

@MainActor
public final class ZontesVehicleInfoStore: ObservableObject {
    public let modelName = "Zontes 368G ETC 2026 (v2)"
    public let engineCode = "ZT1P79MP-A"
    public let wifiSubnet = "192.168.3.x"
    public let pxcPorts = "10922 / 10921 / 10920"

    @Published public var raw10008Field1: String = "--"
    @Published public var raw10008Field2: String = "--"
    @Published public var odometerKm: String = "--"
    @Published public var fuelLevel: String = "--"
    @Published public var rpmText: String = "--"

    public let readiness: ZontesSubsystemReadiness = .partial(
        "แสดงข้อมูลรุ่นรถจริงและค่าดิบ 10,008 จาก PKE — เลขไมล์/น้ำมัน/วัดรอบรอจับเฟรม telemetry จริง"
    )

    public init() {}

    public func syncFrom10008(_ result: ZontesPKEQuery10008Result?) {
        guard let r = result else { return }
        raw10008Field1 = r.rawField1
        raw10008Field2 = r.rawField2
    }
}

// MARK: - 6. Unified App Hub (รวมทุกระบบไว้ที่เดียว)

@MainActor
public final class ZontesAppHub: ObservableObject {
    public let pxcSession: PXCSession
    public let pkeClient: ZontesPKEATClient
    public let rearCamera: ZontesRearCameraManager
    public let tpms: ZontesTPMSManager
    public let handlebar: ZontesHandlebarController
    public let vehicleInfo: ZontesVehicleInfoStore

    @Published public var isPXCStreaming: Bool = false
    @Published public var framesSentCount: Int = 0
    @Published public var recentPXCLogs: [String] = []

    private var cancellables = Set<AnyCancellable>()

    public init(
        pxcSession: PXCSession = PXCSession(),
        pkeClient: ZontesPKEATClient = ZontesPKEATClient()
    ) {
        self.pxcSession = pxcSession
        self.pkeClient = pkeClient
        self.rearCamera = ZontesRearCameraManager()
        self.tpms = ZontesTPMSManager()
        self.handlebar = ZontesHandlebarController()
        self.vehicleInfo = ZontesVehicleInfoStore()

        self.pxcSession.onStreamStateChanged = { [weak self] active, count in
            Task { @MainActor in
                self?.isPXCStreaming = active
                self?.framesSentCount = count
            }
        }

        self.pxcSession.onLog = { [weak self] line in
            Task { @MainActor in
                guard let self = self else { return }
                self.recentPXCLogs.insert(line, at: 0)
                if self.recentPXCLogs.count > 80 {
                    self.recentPXCLogs.removeLast(self.recentPXCLogs.count - 80)
                }
            }
        }

        self.pkeClient.$lastQuery10008
            .receive(on: DispatchQueue.main)
            .sink { [weak self] res in
                self?.vehicleInfo.syncFrom10008(res)
            }
            .store(in: &cancellables)
    }

    public func togglePXCStream() {
        if isPXCStreaming || pxcSession.shouldRenderFrames {
            pxcSession.stopMediaStream()
            isPXCStreaming = false
        } else {
            do {
                try pxcSession.startMediaStreamListener(port: 10920)
                _ = pxcSession.handleConfigCapture(requestedWidth: 1092, requestedHeight: 456)
                isPXCStreaming = true
            } catch {
                recentPXCLogs.insert("[PXC] เปิดพอร์ต 10920 ไม่สำเร็จ: \(error.localizedDescription)", at: 0)
            }
        }
    }
}

// MARK: - 7. Shared Dark Theme Components (พื้นดำ การ์ดมนเทาเข้ม ปุ่มฟ้าใหญ่)

public enum ZontesOldAppTheme {
    public static let background = Color.black
    public static let card = Color(red: 0.11, green: 0.11, blue: 0.12)       // เทาเข้ม #1C1C1E
    public static let cardStroke = Color.white.opacity(0.08)
    public static let accentBlue = Color(red: 0.04, green: 0.52, blue: 1.0)  // ฟ้าสด #0A84FF
    public static let textPrimary = Color.white
    public static let textSecondary = Color(white: 0.68)
}

public struct ZontesDarkCard<Content: View>: View {
    private let content: () -> Content

    public init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    public var body: some View {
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

public struct ZontesPrimaryBlueButton: View {
    let title: String
    let systemImage: String
    let isDestructive: Bool
    let action: () -> Void

    public init(title: String, systemImage: String, isDestructive: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.isDestructive = isDestructive
        self.action = action
    }

    public var body: some View {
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

public struct ZontesReadinessPill: View {
    let readiness: ZontesSubsystemReadiness

    public var body: some View {
        Text(readiness.badgeText)
            .font(.system(size: 12, weight: .bold))
            .foregroundColor(readiness.tintColor)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(readiness.tintColor.opacity(0.16))
            .clipShape(Capsule())
    }
}

public struct ZontesPageHeader: View {
    let title: String
    let subtitle: String?

    public init(title: String, subtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
    }

    public var body: some View {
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
