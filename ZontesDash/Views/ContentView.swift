//
//  ContentView.swift
//  ZontesDash — Smart Auto Style UI (ฟอนต์ Sarabun ทั้งแอป + แถบแท็บล่างลอยมน 5 แท็บ)
//  เชื่อมต่อ PXCSession.shared โดยตรง พร้อมปุ่มคัดลอกบันทึก และป้ายเวอร์ชันจาก Bundle.main ทุกหน้า
//

import SwiftUI
import AVKit
import PhotosUI

// MARK: - 1. 5 Tabs (รถ / จอรถ / ปุ่มกลางวงกลมฟ้าใหญ่ยื่นขึ้น / ดูแลรถ / บัญชี)

public enum SmartAutoTab: Int, CaseIterable {
    case bike = 0          // รถ (หน้าแรก)
    case screen = 1        // จอรถ
    case quickCast = 2     // ปุ่มกลางวงกลมฟ้าใหญ่ยื่นขึ้น
    case care = 3          // ดูแลรถ
    case account = 4       // บัญชี

    public var title: String {
        switch self {
        case .bike: return "รถ"
        case .screen: return "จอรถ"
        case .quickCast: return "ส่งภาพ"
        case .care: return "ดูแลรถ"
        case .account: return "บัญชี"
        }
    }

    public var outlineIcon: String {
        switch self {
        case .bike: return "bicycle"
        case .screen: return "display"
        case .quickCast: return "dot.radiowaves.left.and.right"
        case .care: return "wrench.and.screwdriver"
        case .account: return "person"
        }
    }
}

// MARK: - 2. ContentView (Root Shell)

public struct ContentView: View {
    @ObservedObject private var session = PXCSession.shared
    @StateObject private var subsystems = ZontesSubsystemsStore()
    @State private var selectedTab: SmartAutoTab = .bike

    public init() {}

    public var body: some View {
        ZStack(alignment: .bottom) {
            SmartAutoTheme.bg
                .ignoresSafeArea()

            Group {
                switch selectedTab {
                case .bike:
                    BikeHomeTabView(
                        session: session,
                        subsystems: subsystems,
                        onOpenScreenTab: { selectedTab = .screen }
                    )
                case .screen, .quickCast:
                    BikeScreenTabView(session: session, subsystems: subsystems)
                case .care:
                    BikeCareTabView(session: session, subsystems: subsystems)
                case .account:
                    AccountAndSetupTabView(session: session, subsystems: subsystems)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            SmartAutoFloatingTabBar(
                selectedTab: $selectedTab,
                isStreaming: session.isRunning,
                onCenterTap: {
                    selectedTab = .screen
                }
            )
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        }
        .font(.sarabun(16, weight: .regular))
        .preferredColorScheme(.dark)
    }
}

// MARK: - 3. Floating Rounded 5-Tab Bar (ปุ่มกลางวงกลมฟ้าใหญ่ยื่นขึ้น)

private struct SmartAutoFloatingTabBar: View {
    @Binding var selectedTab: SmartAutoTab
    let isStreaming: Bool
    let onCenterTap: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            tabButton(.bike)
            tabButton(.screen)
            centerBlueCircleButton
            tabButton(.care)
            tabButton(.account)
        }
        .frame(height: 66)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .fill(SmartAutoTheme.card)
                .overlay(
                    RoundedRectangle(cornerRadius: 30, style: .continuous)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.55), radius: 16, y: 6)
        )
    }

    private func tabButton(_ tab: SmartAutoTab) -> some View {
        let active = (selectedTab == tab)
        return Button {
            selectedTab = tab
        } label: {
            VStack(spacing: 3) {
                Image(systemName: tab.outlineIcon)
                    .font(.system(size: 20, weight: active ? .semibold : .regular))
                    .foregroundColor(active ? SmartAutoTheme.accentBlue : .white)
                Text(tab.title)
                    .font(.sarabun(12, weight: active ? .bold : .medium))
                    .foregroundColor(active ? SmartAutoTheme.accentBlue : .white.opacity(0.88))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.plain)
    }

    private var centerBlueCircleButton: some View {
        Button(action: onCenterTap) {
            VStack(spacing: 2) {
                ZStack {
                    Circle()
                        .fill(isStreaming ? Color.green : SmartAutoTheme.accentBlue)
                        .frame(width: 64, height: 64)
                        .overlay(
                            Circle()
                                .stroke(Color.white.opacity(0.85), lineWidth: 2)
                        )
                        .shadow(color: SmartAutoTheme.accentBlue.opacity(0.55), radius: 12, y: 4)

                    Image(systemName: isStreaming ? "display" : "dot.radiowaves.left.and.right")
                        .font(.system(size: 26, weight: .medium))
                        .foregroundColor(.white)
                }
                .offset(y: -18)

                Text(isStreaming ? "กำลังส่ง" : SmartAutoTab.quickCast.title)
                    .font(.sarabun(12, weight: .bold))
                    .foregroundColor(.white)
                    .offset(y: -14)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 4. Tab 1: "รถ" (หน้าแรก — หัวข้อใหญ่ซ้าย ปุ่มฟ้าใหญ่เต็มความกว้าง การ์ดเรียงลงมา)

private struct BikeHomeTabView: View {
    @ObservedObject var session: PXCSession
    @ObservedObject var subsystems: ZontesSubsystemsStore
    let onOpenScreenTab: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SmartAutoHeader(
                    title: "รถของฉัน",
                    subtitle: "\(subsystems.bikeModel) • \(subsystems.engineCode)"
                )

                SmartAutoBlueButton(
                    title: session.isRunning ? "กำลังเชื่อมต่อจอรถ (\(session.framesSent) เฟรม)" : "เริ่มส่งภาพขึ้นจอรถ",
                    icon: session.isRunning ? "checkmark.circle" : "display",
                    isDestructive: false
                ) {
                    if !session.isRunning { session.start() }
                    onOpenScreenTab()
                }

                // การ์ดสถานะเชื่อมต่อและสาเหตุล่าสุด
                SmartAutoCard {
                    HStack {
                        Label("สถานะเชื่อมต่อจอรถ (PXC)", systemImage: "display")
                            .font(.sarabun(18, weight: .bold))
                            .foregroundColor(.white)
                        Spacer()
                        Text(session.isRunning ? "ทำงานอยู่" : "หยุดอยู่")
                            .font(.sarabun(13, weight: .bold))
                            .foregroundColor(session.isRunning ? .green : .orange)
                    }
                    Text("สถานะ: \(session.statusTitle)")
                        .font(.sarabun(16, weight: .semibold))
                        .foregroundColor(.white)
                    Text("สาเหตุ/คำแนะนำ: \(session.statusReason)")
                        .font(.sarabun(14, weight: .regular))
                        .foregroundColor(SmartAutoTheme.textSecondary)
                    Divider().background(Color.white.opacity(0.12))
                    HStack {
                        statusChip("CAR_DATA", session.isCarDataOpen ? "เปิด" : "ปิด", session.isCarDataOpen ? .green : .gray)
                        statusChip("APPSTATUS", "\(session.appStatusSentCount)/\(session.appStatusAckCount)", .cyan)
                        statusChip("เฟรม", "\(session.framesSent)", .blue)
                    }
                }

                // การ์ดสถานะตัวควบคุมรถ (ปิดปุ่มที่ยังไม่มีหลักฐานพร้อมบอกเหตุ)
                SmartAutoCard {
                    HStack {
                        Label("ตัวควบคุมรถ (PKE)", systemImage: "key")
                            .font(.sarabun(18, weight: .bold))
                            .foregroundColor(.white)
                        Spacer()
                        SmartAutoStatusPill(readiness: subsystems.pkeStatus)
                    }
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        disabledStatusButton("ล็อกรถ", "lock")
                        disabledStatusButton("ปลดล็อก", "lock.open")
                        disabledStatusButton("เปิดเบาะ", "chair.lounge")
                        disabledStatusButton("เปิดฝาถัง", "fuelpump")
                    }
                    Text(subsystems.pkeStatus.reason)
                        .font(.sarabun(13, weight: .regular))
                        .foregroundColor(SmartAutoTheme.textSecondary)
                }

                // การ์ด CarPlay ผ่านมือถือ & ปุ่มแฮนด์
                SmartAutoCard {
                    HStack {
                        Label("CarPlay & ปุ่มแฮนด์", systemImage: "iphone.radiowaves.left.and.right")
                            .font(.sarabun(18, weight: .bold))
                            .foregroundColor(.white)
                        Spacer()
                        SmartAutoStatusPill(readiness: subsystems.carPlayStatus)
                    }
                    Text("• CarPlay: \(subsystems.carPlayStatus.reason)")
                        .font(.sarabun(14, weight: .regular))
                        .foregroundColor(SmartAutoTheme.textSecondary)
                    Text("• ปุ่มแฮนด์: \(subsystems.handlebarStatus.reason)")
                        .font(.sarabun(14, weight: .regular))
                        .foregroundColor(SmartAutoTheme.textSecondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 110)
        }
        .background(SmartAutoTheme.bg)
    }

    private func statusChip(_ label: String, _ value: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.sarabun(11, weight: .medium))
                .foregroundColor(SmartAutoTheme.textSecondary)
            Text(value)
                .font(.sarabun(15, weight: .bold))
                .foregroundColor(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func disabledStatusButton(_ title: String, _ icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
            Text(title)
                .font(.sarabun(15, weight: .semibold))
        }
        .foregroundColor(.white.opacity(0.45))
        .frame(maxWidth: .infinity, minHeight: 46)
        .background(Color.white.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - 5. Tab 2: "จอรถ" (เริ่ม/หยุดส่งภาพ, สถานะ/สาเหตุ, ปุ่มคัดลอกบันทึก)

private struct BikeScreenTabView: View {
    @ObservedObject var session: PXCSession
    @ObservedObject var subsystems: ZontesSubsystemsStore
    @State private var copiedNotice: Bool = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SmartAutoHeader(
                    title: "จอรถ",
                    subtitle: "PXC 1280×528 • 20fps • 3000kbps • ch \(subsystems.pxcChannel)"
                )

                SmartAutoBlueButton(
                    title: session.isRunning ? "หยุดส่งภาพขึ้นจอรถ" : "เริ่มส่งภาพขึ้นจอรถ",
                    icon: session.isRunning ? "stop.circle" : "play.circle",
                    isDestructive: session.isRunning
                ) {
                    if session.isRunning { session.stop() } else { session.start() }
                }

                // การ์ดสถานะ & สาเหตุแบบละเอียด
                SmartAutoCard {
                    HStack {
                        Text("สถานะเซสชัน PXC")
                            .font(.sarabun(18, weight: .bold))
                            .foregroundColor(.white)
                        Spacer()
                        Text(session.isRunning ? "กำลังส่ง" : "หยุดอยู่")
                            .font(.sarabun(14, weight: .bold))
                            .foregroundColor(session.isRunning ? .green : .orange)
                    }
                    infoLine("สถานะ", session.statusTitle)
                    infoLine("สาเหตุ", session.statusReason)
                    infoLine("เหตุการณ์ล่าสุด", session.lastEvent)
                    infoLine("เฟรมที่ส่งแล้ว", "\(session.framesSent)")
                    infoLine("CAR_DATA (0x20000)", session.isCarDataOpen ? "เปิดแล้ว" : "ยังไม่เปิด")
                    infoLine("APPSTATUS (0x20020)", "TX \(session.appStatusSentCount) • ACK \(session.appStatusAckCount) • ขนาดจอ \(session.activeAppStatusDimensions)")
                    infoLine("CHECK_SN (0x201C0)", session.checkSNSentOnCarData ? "ส่งบน CAR_DATA แล้ว" : "รอส่ง")
                    infoLine("OEM Time (0x10451)", "ตอบแล้ว \(session.timeSyncReplyCount) ครั้ง")
                    infoLine("Bluetooth", session.isBluetoothConnected ? "เชื่อมต่อแล้ว" : "ยังไม่พบการเชื่อมต่อ")

                    Toggle("ส่งภาพแถบสี Test Pattern ขึ้นจอรถ", isOn: $session.useColorBarsOverlay)
                        .font(.sarabun(15, weight: .medium))
                        .padding(.top, 4)
                }

                // การ์ดบันทึกการทำงาน + ปุ่มคัดลอกบันทึก (ใช้ได้จริง)
                SmartAutoCard {
                    HStack {
                        Text("บันทึกวินิจฉัย (\(session.lines.count))")
                            .font(.sarabun(18, weight: .bold))
                            .foregroundColor(.white)
                        Spacer()
                        Button {
                            UIPasteboard.general.string = session.exportText
                            copiedNotice = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                                copiedNotice = false
                            }
                        } label: {
                            Label(copiedNotice ? "คัดลอกแล้ว" : "คัดลอกบันทึก", systemImage: copiedNotice ? "checkmark" : "doc.on.doc")
                                .font(.sarabun(14, weight: .bold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(copiedNotice ? .green : SmartAutoTheme.accentBlue)

                        Button("ล้าง") { session.clearLogs() }
                            .font(.sarabun(14, weight: .semibold))
                            .foregroundColor(.red)
                    }

                    if session.lines.isEmpty {
                        Text("ยังไม่มีบันทึก — กดปุ่มฟ้าด้านบนเพื่อเริ่มเซสชันและเก็บ log")
                            .font(.sarabun(14, weight: .regular))
                            .foregroundColor(SmartAutoTheme.textSecondary)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(session.lines.prefix(40).enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.9))
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 110)
        }
        .background(SmartAutoTheme.bg)
    }

    private func infoLine(_ key: String, _ val: String) -> some View {
        HStack(alignment: .top) {
            Text(key)
                .font(.sarabun(14, weight: .medium))
                .foregroundColor(SmartAutoTheme.textSecondary)
            Spacer()
            Text(val)
                .font(.sarabun(14, weight: .semibold))
                .foregroundColor(.white)
                .multilineTextAlignment(.trailing)
        }
    }
}

// MARK: - 6. Tab 4: "ดูแลรถ" (กล้องหลัง/มุมอับ, ลมยาง, ข้อมูลรถ)

private struct BikeCareTabView: View {
    @ObservedObject var session: PXCSession
    @ObservedObject var subsystems: ZontesSubsystemsStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SmartAutoHeader(
                    title: "ดูแลรถ",
                    subtitle: "กล้องหลัง • ลมยาง • ข้อมูลตัวรถ"
                )

                // การ์ดกล้องหลัง & เตือนมุมอับ
                SmartAutoCard {
                    HStack {
                        Label("กล้องหลัง & เตือนมุมอับ", systemImage: "video")
                            .font(.sarabun(18, weight: .bold))
                            .foregroundColor(.white)
                        Spacer()
                        SmartAutoStatusPill(readiness: subsystems.rearCameraStatus)
                    }
                    if let player = subsystems.rearCameraPlayer {
                        VideoPlayer(player: player)
                            .frame(height: 200)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    TextField("วาง URL สตรีมจริงของ DVR=3 (ไม่เดาอัตโนมัติ)", text: $subsystems.rearCameraURLInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.sarabun(14, weight: .regular))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    HStack(spacing: 10) {
                        Button("เปิดดูจาก URL จริง") { subsystems.openVerifiedRearCameraURL() }
                            .font(.sarabun(14, weight: .bold))
                            .buttonStyle(.borderedProminent)
                            .tint(SmartAutoTheme.accentBlue)
                        if subsystems.rearCameraPlayer != nil {
                            Button("หยุด") { subsystems.stopRearCamera() }
                                .font(.sarabun(14, weight: .semibold))
                                .buttonStyle(.bordered)
                        }
                    }
                    Text(subsystems.rearCameraNote)
                        .font(.sarabun(13, weight: .regular))
                        .foregroundColor(SmartAutoTheme.textSecondary)
                }

                // การ์ดลมยาง TPMS
                SmartAutoCard {
                    HStack {
                        Label("ลมยาง (TPMS)", systemImage: "gauge.with.dots.needle.bottom.50percent")
                            .font(.sarabun(18, weight: .bold))
                            .foregroundColor(.white)
                        Spacer()
                        SmartAutoStatusPill(readiness: subsystems.tpmsStatus)
                    }
                    HStack(spacing: 12) {
                        tireCard("ล้อหน้า", subsystems.frontTirePSI, subsystems.frontTireTemp)
                        tireCard("ล้อหลัง", subsystems.rearTirePSI, subsystems.rearTireTemp)
                    }
                    Text(subsystems.tpmsStatus.reason)
                        .font(.sarabun(13, weight: .regular))
                        .foregroundColor(SmartAutoTheme.textSecondary)
                }

                // การ์ดข้อมูลรถ
                SmartAutoCard {
                    HStack {
                        Label("ข้อมูลรถ", systemImage: "info.circle")
                            .font(.sarabun(18, weight: .bold))
                            .foregroundColor(.white)
                        Spacer()
                        SmartAutoStatusPill(readiness: subsystems.vehicleInfoStatus)
                    }
                    row("รุ่นรถ", subsystems.bikeModel)
                    row("รหัสเครื่องยนต์", subsystems.engineCode)
                    row("PXC Channel", subsystems.pxcChannel)
                    row("วง Wi-Fi รถ", subsystems.wifiSubnet)
                    Text(subsystems.vehicleInfoStatus.reason)
                        .font(.sarabun(13, weight: .regular))
                        .foregroundColor(SmartAutoTheme.textSecondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 110)
        }
        .background(SmartAutoTheme.bg)
    }

    private func tireCard(_ title: String, _ psi: String, _ temp: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.sarabun(13, weight: .medium))
                .foregroundColor(SmartAutoTheme.textSecondary)
            Text(psi)
                .font(.sarabun(20, weight: .bold))
                .foregroundColor(.white)
            Text(temp)
                .font(.sarabun(13, weight: .regular))
                .foregroundColor(SmartAutoTheme.textSecondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).font(.sarabun(15, weight: .regular)).foregroundColor(SmartAutoTheme.textSecondary)
            Spacer()
            Text(v).font(.sarabun(15, weight: .semibold)).foregroundColor(.white)
        }
    }
}

// MARK: - 7. Tab 5: "บัญชี" (ตั้งค่า Wi-Fi รถ, สแกน QR + เลือกรูป QR, เวอร์ชันจาก Bundle)

private struct AccountAndSetupTabView: View {
    @ObservedObject var session: PXCSession
    @ObservedObject var subsystems: ZontesSubsystemsStore

    @State private var showCameraQR = false
    @State private var selectedPhotoItem: PhotosPickerItem? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SmartAutoHeader(
                    title: "บัญชีและตั้งค่า",
                    subtitle: "ZontesDash \(Bundle.main.zontesVersionDisplay)"
                )

                // การ์ดสแกน QR + เลือกรูป QR จากคลังภาพ
                SmartAutoCard {
                    Label("นำเข้า QR รถ (Wi-Fi / ข้อมูลรถ)", systemImage: "qrcode.viewfinder")
                        .font(.sarabun(18, weight: .bold))
                        .foregroundColor(.white)

                    HStack(spacing: 10) {
                        Button {
                            showCameraQR = true
                        } label: {
                            Label("สแกนด้วยกล้อง", systemImage: "camera")
                                .font(.sarabun(15, weight: .bold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(SmartAutoTheme.accentBlue)

                        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                            Label("เลือกรูป QR", systemImage: "photo")
                                .font(.sarabun(15, weight: .bold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                    }

                    if let msg = subsystems.lastQRImportMessage {
                        Text(msg)
                            .font(.sarabun(13, weight: .medium))
                            .foregroundColor(.green)
                    }
                }

                // การ์ดตั้งค่า Wi-Fi รถ (192.168.3.x)
                SmartAutoCard {
                    Label("ตั้งค่า Wi-Fi รถ (192.168.3.x)", systemImage: "wifi")
                        .font(.sarabun(18, weight: .bold))
                        .foregroundColor(.white)

                    TextField("SSID Wi-Fi รถ", text: $subsystems.wifi.ssid)
                        .textFieldStyle(.roundedBorder)
                        .font(.sarabun(15, weight: .regular))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    SecureField("รหัสผ่าน Wi-Fi รถ", text: $subsystems.wifi.password)
                        .textFieldStyle(.roundedBorder)
                        .font(.sarabun(15, weight: .regular))

                    SmartAutoBlueButton(
                        title: subsystems.wifi.isJoining ? "กำลังเกาะ Wi-Fi รถ..." : "เกาะ Wi-Fi รถ",
                        icon: "wifi"
                    ) {
                        subsystems.wifi.joinBikeWiFi()
                    }

                    Text("รุ่น: \(subsystems.wifi.bikeMachineType) • DVR: \(subsystems.wifi.dvrFlag)")
                        .font(.sarabun(13, weight: .regular))
                        .foregroundColor(SmartAutoTheme.textSecondary)
                    Text(subsystems.wifi.statusText)
                        .font(.sarabun(13, weight: .regular))
                        .foregroundColor(SmartAutoTheme.textSecondary)
                }

                // การ์ดข้อมูลเวอร์ชันจาก Bundle (ห้ามเขียนเลขตายตัว)
                SmartAutoCard {
                    Label("ข้อมูลแอป (อ่านจาก Bundle)", systemImage: "app.badge")
                        .font(.sarabun(18, weight: .bold))
                        .foregroundColor(.white)
                    HStack {
                        Text("CFBundleShortVersionString").font(.sarabun(14, weight: .regular)).foregroundColor(SmartAutoTheme.textSecondary)
                        Spacer()
                        Text(Bundle.main.zontesShortVersion).font(.sarabun(15, weight: .bold)).foregroundColor(.white)
                    }
                    HStack {
                        Text("CFBundleVersion").font(.sarabun(14, weight: .regular)).foregroundColor(SmartAutoTheme.textSecondary)
                        Spacer()
                        Text(Bundle.main.zontesBuildNumber).font(.sarabun(15, weight: .bold)).foregroundColor(.white)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 110)
        }
        .background(SmartAutoTheme.bg)
        .sheet(isPresented: $showCameraQR) {
            ZontesCameraQRScannerSheet { raw in
                showCameraQR = false
                let summary = ZontesQRDecoder.process(rawPayload: raw, into: subsystems.wifi)
                subsystems.lastQRImportMessage = summary.messageTH
            } onCancel: {
                showCameraQR = false
            }
        }
        .onChange(of: selectedPhotoItem) { newItem in
            guard let item = newItem else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let img = UIImage(data: data),
                   let qrText = ZontesQRDecoder.detectQRString(in: img) {
                    let summary = ZontesQRDecoder.process(rawPayload: qrText, into: subsystems.wifi)
                    subsystems.lastQRImportMessage = summary.messageTH
                } else {
                    subsystems.lastQRImportMessage = "ไม่พบ QR Code ในรูปที่เลือก"
                }
            }
        }
    }
}
