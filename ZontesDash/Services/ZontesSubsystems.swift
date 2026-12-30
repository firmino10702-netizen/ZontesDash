//
//  ZontesSubsystems.swift
//  ZontesDash — โครงและสถานะระบบย่อยสำหรับ Zontes 368G ETC 2026 (v2)
//  แสดงเฉพาะสถานะและโครงสร้างที่ยืนยันได้ ไม่มีคำสั่งควบคุมรถ (ล็อก/ปลดล็อก/เบาะ/ฝาถัง)
//  และไม่มีฟังก์ชันติดตั้งลงจอรถหรือแตะเฟิร์มแวร์
//

import Foundation
import SwiftUI
import AVFoundation
import AVKit
import CoreImage
import NetworkExtension
import PhotosUI

// MARK: - 1. Shared Theme (Smart Auto Dark Style)

public enum SmartAutoTheme {
    public static let bg = Color.black
    public static let card = Color(red: 0.11, green: 0.11, blue: 0.12)       // #1C1C1E
    public static let cardBorder = Color.white.opacity(0.08)
    public static let accentBlue = Color(red: 0.04, green: 0.52, blue: 1.0)  // #0A84FF
    public static let textPrimary = Color.white
    public static let textSecondary = Color(white: 0.68)
}

public enum SubsystemReadiness: Equatable {
    case active(String)
    case partial(String)
    case pending(String)
    case factoryLocked(String)

    public var badgeText: String {
        switch self {
        case .active: return "พร้อมใช้"
        case .partial: return "ใช้ได้บางส่วน"
        case .pending: return "รอหลักฐานจริง"
        case .factoryLocked: return "คงโรงงาน"
        }
    }

    public var reason: String {
        switch self {
        case .active(let r), .partial(let r), .pending(let r), .factoryLocked(let r):
            return r
        }
    }

    public var tint: Color {
        switch self {
        case .active: return Color(red: 0.0, green: 0.85, blue: 0.45)
        case .partial: return Color(red: 1.0, green: 0.72, blue: 0.0)
        case .pending: return Color(red: 0.45, green: 0.72, blue: 1.0)
        case .factoryLocked: return Color(white: 0.55)
        }
    }
}

// MARK: - 2. Bike Wi-Fi Setup (192.168.3.x via NEHotspotConfiguration)

@MainActor
public final class ZontesWiFiManager: ObservableObject {
    @Published public var ssid: String = ""
    @Published public var password: String = ""
    @Published public var bikeMachineType: String = "--"
    @Published public var dvrFlag: String = "--"
    @Published public private(set) var statusText: String = "กรอกหรือสแกน Carbit QR เพื่อเกาะ Wi-Fi รถวง 192.168.3.x"
    @Published public private(set) var isJoining: Bool = false

    public init() {}

    public func joinBikeWiFi() {
        let trimmedSSID = ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSSID.isEmpty else {
            statusText = "กรุณาระบุชื่อ Wi-Fi (SSID) ของรถก่อน"
            return
        }
        isJoining = true
        statusText = "กำลังขอระบบ iOS เกาะ Wi-Fi \(trimmedSSID)..."

        let config = password.isEmpty
            ? NEHotspotConfiguration(ssid: trimmedSSID)
            : NEHotspotConfiguration(ssid: trimmedSSID, passphrase: password, isWEP: false)
        config.joinOnce = false

        NEHotspotConfigurationManager.shared.apply(config) { [weak self] error in
            Task { @MainActor in
                guard let self = self else { return }
                self.isJoining = false
                if let error = error as NSError? {
                    if error.domain == NEHotspotConfigurationErrorDomain &&
                        error.code == NEHotspotConfigurationError.alreadyAssociated.rawValue {
                        self.statusText = "เกาะ Wi-Fi \(trimmedSSID) อยู่แล้ว"
                    } else {
                        self.statusText = "เกาะ Wi-Fi ไม่สำเร็จ: \(error.localizedDescription)"
                    }
                } else {
                    self.statusText = "เชื่อมต่อ Wi-Fi \(trimmedSSID) สำเร็จ (วง 192.168.3.x)"
                }
            }
        }
    }
}

// MARK: - 3. QR Code Parser (Carbit Wi-Fi / Semicolon-10 / ZontesShare — Zero-Log สำหรับค่าอ่อนไหว)

public enum ZontesQRImportSummary: Equatable {
    case carbitWiFi(ssid: String, dvr: String, machineType: String)
    case semicolon10(candidateHex32Count: Int)
    case zontesShareEncrypted(length: Int)
    case unrecognized(length: Int)

    public var messageTH: String {
        switch self {
        case .carbitWiFi(let ssid, let dvr, let mt):
            return "นำเข้า Carbit Wi-Fi แล้ว: SSID=\(ssid), DVR=\(dvr), รุ่น=\(mt)"
        case .semicolon10(let count):
            return "พบ QR เซมิโคลอน 10 ช่อง (พบช่อง Hex 32 ตัวจำนวน \(count) ช่อง — ปิดบังค่าเพื่อความปลอดภัย)"
        case .zontesShareEncrypted(let len):
            return "พบ JSON ZontesShare (motoData เข้ารหัส ยาว \(len) ตัวอักษร — ยังไม่มีสเปกถอดรหัส)"
        case .unrecognized(let len):
            return "อ่าน QR สำเร็จ (\(len) ไบต์) แต่ไม่ตรงรูปแบบ Wi-Fi รถที่รู้จัก"
        }
    }
}

public enum ZontesQRDecoder {
    /// ถอดรหัส QR จาก UIImage (สำหรับปุ่ม "เลือกรูป QR จากคลังภาพ")
    public static func detectQRString(in image: UIImage) -> String? {
        guard let ciImage = CIImage(image: image) else { return nil }
        let detector = CIDetector(
            ofType: CIDetectorTypeQRCode,
            context: nil,
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        )
        let features = detector?.features(in: ciImage) as? [CIQRCodeFeature]
        return features?.first?.messageString
    }

    /// แยกแยะ QR โดยไม่บันทึกค่าอ่อนไหวลง log
    @MainActor
    public static func process(rawPayload: String, into wifi: ZontesWiFiManager) -> ZontesQRImportSummary {
        let trimmed = rawPayload.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1) JSON ZontesShare
        if trimmed.hasPrefix("{"),
           let data = trimmed.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let motoData = json["motoData"] as? String {
            return .zontesShareEncrypted(length: motoData.count)
        }

        // 2) Carbit Wi-Fi QR (ssid, pwd, DVR=3, machinetype=JC_368GV25_...)
        if trimmed.contains("JC_368GV25_") ||
            (trimmed.localizedCaseInsensitiveContains("ssid") && trimmed.localizedCaseInsensitiveContains("dvr=")) {
            let kv = parseKV(trimmed)
            let ssid = kv["ssid"] ?? ""
            let pwd = kv["pwd"] ?? kv["password"] ?? ""
            let dvr = kv["dvr"] ?? "--"
            let mt = kv["machinetype"] ?? "--"
            if !ssid.isEmpty {
                wifi.ssid = ssid
                wifi.password = pwd
                wifi.dvrFlag = dvr
                wifi.bikeMachineType = mt
            }
            return .carbitWiFi(ssid: ssid.isEmpty ? "--" : ssid, dvr: dvr, machineType: mt)
        }

        // 3) Semicolon 10-field QR
        let parts = trimmed.components(separatedBy: ";")
        if parts.count == 10 {
            let hex32Count = parts.filter { part in
                let s = part.trimmingCharacters(in: .whitespacesAndNewlines)
                return s.count == 32 && s.allSatisfy { $0.isHexDigit }
            }.count
            return .semicolon10(candidateHex32Count: hex32Count)
        }

        return .unrecognized(length: trimmed.utf8.count)
    }

    private static func parseKV(_ text: String) -> [String: String] {
        var map: [String: String] = [:]
        let body = text.components(separatedBy: "?").last ?? text
        for token in body.components(separatedBy: CharacterSet(charactersIn: "&;\n\r,")) {
            let pair = token.split(separator: "=", maxSplits: 1).map(String.init)
            if pair.count == 2 {
                map[pair[0].trimmingCharacters(in: .whitespaces).lowercased()] =
                    pair[1].trimmingCharacters(in: .whitespaces)
            }
        }
        return map
    }
}

// MARK: - 4. Camera QR Scanner Sheet (AVFoundation)

public struct ZontesCameraQRScannerSheet: View {
    let onScanned: (String) -> Void
    let onCancel: () -> Void

    public init(onScanned: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.onScanned = onScanned
        self.onCancel = onCancel
    }

    public var body: some View {
        NavigationView {
            CameraQRRepresentable(onScanned: onScanned)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("สแกน QR รถ")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("ยกเลิก", action: onCancel)
                    }
                }
        }
    }
}

private struct CameraQRRepresentable: UIViewControllerRepresentable {
    let onScanned: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerVC {
        let vc = ScannerVC()
        vc.onScanned = onScanned
        return vc
    }

    func updateUIViewController(_ uiViewController: ScannerVC, context: Context) {}

    final class ScannerVC: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onScanned: ((String) -> Void)?
        private let session = AVCaptureSession()
        private var preview: AVCaptureVideoPreviewLayer?
        private var didReturn = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            guard let dev = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: dev),
                  session.canAddInput(input) else { return }
            session.addInput(input)

            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]

            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = view.layer.bounds
            view.layer.addSublayer(layer)
            preview = layer

            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.session.startRunning()
            }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            preview?.frame = view.layer.bounds
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            if session.isRunning { session.stopRunning() }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput,
                            didOutput metadataObjects: [AVMetadataObject],
                            from connection: AVCaptureConnection) {
            guard !didReturn,
                  let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let value = obj.stringValue else { return }
            didReturn = true
            session.stopRunning()
            onScanned?(value)
        }
    }
}

// MARK: - 5. Status-Only Subsystems Store (ไม่มีคำสั่งควบคุมรถ)

@MainActor
public final class ZontesSubsystemsStore: ObservableObject {
    public let wifi = ZontesWiFiManager()

    // ข้อมูลรถที่ยืนยันแล้ว
    public let bikeModel = "Zontes 368G ETC 2026 (v2)"
    public let engineCode = "ZT1P79MP-A"
    public let pxcChannel = "21334"
    public let wifiSubnet = "192.168.3.x"

    // กล้องหลัง / เตือนมุมอับ (โครง+สถานะ — ไม่เดา URL)
    @Published public var rearCameraURLInput: String = ""
    @Published public private(set) var rearCameraPlayer: AVPlayer? = nil
    @Published public private(set) var rearCameraNote: String = "กล้องหลังเมื่อเปิดไฟเลี้ยวทำงานผ่านระบบภายในจอรถ — สำหรับดูในแอปยังรอ RTSP/HTTP URL จริงของ DVR=3"

    // ลมยาง TPMS (โครง+สถานะ — ไม่ใส่ค่าหลอก)
    @Published public var frontTirePSI: String = "-- PSI"
    @Published public var frontTireTemp: String = "-- °C"
    @Published public var rearTirePSI: String = "-- PSI"
    @Published public var rearTireTemp: String = "-- °C"

    // ผลนำเข้า QR ล่าสุด
    @Published public var lastQRImportMessage: String? = nil

    // สถานะแต่ละระบบ (ตรงตามหลักฐานจริง)
    public let carPlayStatus: SubsystemReadiness = .pending(
        "CarPlay บนมือถือของแอปเก่าต้องใช้ MFi Identity / iAP2 / RTSP — แอปนี้ใช้แดชบอร์ด Native ส่งผ่าน PXC แทน"
    )
    public let handlebarStatus: SubsystemReadiness = .factoryLocked(
        "ปุ่มแฮนด์ joystick คงโรงงาน ไม่ส่งสัญญาณออกมาทาง BLE/Wi-Fi"
    )
    public let rearCameraStatus: SubsystemReadiness = .partial(
        "ภาพกล้องหลังตอนเปิดไฟเลี้ยวบนจอรถใช้ได้จริง; สตรีมเข้าแอปยังรอ URL จริงของ DVR=3 และสัญญาณเตือนมุมอับยังไม่มีเฟรมยืนยัน"
    )
    public let tpmsStatus: SubsystemReadiness = .pending(
        "ยังไม่มีเฟรม BLE/AT ลมยางที่ยืนยันจากรถรุ่นนี้ — ไม่แสดงค่าจำลอง"
    )
    public let vehicleInfoStatus: SubsystemReadiness = .partial(
        "แสดงรุ่นรถและสถานะ PXC จริง; เลขไมล์/น้ำมัน/วัดรอบรอเฟรม telemetry จริง"
    )
    public let pkeStatus: SubsystemReadiness = .pending(
        "แสดงเฉพาะสถานะ — ปิดปุ่มควบคุมรถทั้งหมด (ล็อก/ปลดล็อก/เบาะ/ฝาถัง) เพราะยังไม่มีเฟรมคำสั่งจริงและไม่เดาคำสั่ง"
    )

    public init() {}

    public func openVerifiedRearCameraURL() {
        let trimmed = rearCameraURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              ["http", "https", "rtsp"].contains(scheme) else {
            rearCameraNote = "กรุณาวาง URL สตรีมจริงที่จับได้ (http:// หรือ rtsp://) — แอปไม่เดา URL"
            return
        }
        let player = AVPlayer(url: url)
        rearCameraPlayer = player
        player.play()
        rearCameraNote = "กำลังเปิดสตรีมจาก URL ที่ระบุ"
    }

    public func stopRearCamera() {
        rearCameraPlayer?.pause()
        rearCameraPlayer = nil
        rearCameraNote = "หยุดแสดงภาพกล้องแล้ว"
    }
}

// MARK: - 6. Reusable Smart Auto UI Components

public struct SmartAutoCard<Content: View>: View {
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
        .background(SmartAutoTheme.card)
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(SmartAutoTheme.cardBorder, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

public struct SmartAutoBlueButton: View {
    let title: String
    let icon: String
    let isDestructive: Bool
    let action: () -> Void

    public init(title: String, icon: String, isDestructive: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.isDestructive = isDestructive
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .semibold))
                Text(title)
                    .font(.sarabun(18, weight: .bold))
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(isDestructive ? Color.red : SmartAutoTheme.accentBlue)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

public struct SmartAutoStatusPill: View {
    let readiness: SubsystemReadiness

    public var body: some View {
        Text(readiness.badgeText)
            .font(.sarabun(12, weight: .bold))
            .foregroundColor(readiness.tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(readiness.tint.opacity(0.16))
            .clipShape(Capsule())
    }
}

public struct SmartAutoHeader: View {
    let title: String
    let subtitle: String

    public var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.sarabun(34, weight: .bold))
                    .foregroundColor(.white)
                Text(subtitle)
                    .font(.sarabun(15, weight: .medium))
                    .foregroundColor(SmartAutoTheme.textSecondary)
            }
            Spacer()
            AppVersionBadge()
        }
    }
}
