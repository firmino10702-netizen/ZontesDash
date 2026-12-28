import UIKit
//
//  ContentView.swift
//  ZontesDash — เลย์เอาต์สไตล์แอปเก่า + ฟอนต์ Sarabun ทั้งแอป + ป้ายเวอร์ชันจาก Bundle.main
//

import SwiftUI
import AVKit

// MARK: - 1. Tab Definition (5 แท็บ ปุ่มกลางวงกลมฟ้าใหญ่ยื่นขึ้น)

enum ZontesMainTab: Int, CaseIterable {
    case home = 0
    case vehicle = 1
    case bikeScreen = 2
    case camera = 3
    case settings = 4

    public var title: String {
        switch self {
        case .home: return "หน้าหลัก"
        case .vehicle: return "ข้อมูลรถ"
        case .bikeScreen: return "จอรถ"
        case .camera: return "กล้อง"
        case .settings: return "ตั้งค่า"
        }
    }

    public var outlineIcon: String {
        switch self {
        case .home: return "house"
        case .vehicle: return "bicycle"
        case .bikeScreen: return "display"
        case .camera: return "video"
        case .settings: return "gearshape"
        }
    }
}

// MARK: - 2. ContentView (Root Shell + Sarabun App-Wide + Floating 5-Tab Bar)

struct ContentView: View {
    @StateObject private var hub: ZontesAppHub
    @State private var selectedTab: ZontesMainTab = .home

    @MainActor public init() {
        _hub = StateObject(wrappedValue: ZontesAppHub())
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            ZontesOldAppTheme.background
                .ignoresSafeArea()

            Group {
                switch selectedTab {
                case .home:
                    HomeView(hub: hub, onOpenBikeScreen: { selectedTab = .bikeScreen })
                case .vehicle:
                    ZontesVehicleAndPKETabView(hub: hub)
                case .bikeScreen:
                    ZontesBikeScreenTabView(hub: hub)
                case .camera:
                    ZontesRearCameraTabView(camera: hub.rearCamera)
                case .settings:
                    ZontesSettingsTabView(hub: hub)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            ZontesFloatingTabBar(selectedTab: $selectedTab)
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
        }
        .zontesSarabunAppFont(baseSize: 16)
        .preferredColorScheme(.dark)
        .onAppear {
            let missing = SarabunFontVerifier.missingFontNames()
            if !missing.isEmpty {
                hub.recentPXCLogs.insert("[FONT] ไม่พบฟอนต์ใน Bundle: \(missing.joined(separator: ", "))", at: 0)
            }
        }
    }
}

// MARK: - 3. Floating Rounded 5-Tab Bar

private struct ZontesFloatingTabBar: View {
    @Binding var selectedTab: ZontesMainTab

    var body: some View {
        HStack(spacing: 0) {
            tabItem(.home)
            tabItem(.vehicle)
            centerBlueCircleTab
            tabItem(.camera)
            tabItem(.settings)
        }
        .frame(height: 66)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .fill(ZontesOldAppTheme.card)
                .overlay(
                    RoundedRectangle(cornerRadius: 30, style: .continuous)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.55), radius: 16, y: 6)
        )
    }

    private func tabItem(_ tab: ZontesMainTab) -> some View {
        let isSelected = (selectedTab == tab)
        return Button {
            selectedTab = tab
        } label: {
            VStack(spacing: 3) {
                Image(systemName: tab.outlineIcon)
                    .font(.system(size: 20, weight: isSelected ? .semibold : .regular))
                    .foregroundColor(isSelected ? ZontesOldAppTheme.accentBlue : .white)
                Text(tab.title)
                    .font(.sarabun(12, weight: isSelected ? .bold : .medium))
                    .foregroundColor(isSelected ? ZontesOldAppTheme.accentBlue : .white.opacity(0.85))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.plain)
    }

    private var centerBlueCircleTab: some View {
        let isSelected = (selectedTab == .bikeScreen)
        return Button {
            selectedTab = .bikeScreen
        } label: {
            VStack(spacing: 3) {
                ZStack {
                    Circle()
                        .fill(ZontesOldAppTheme.accentBlue)
                        .frame(width: 64, height: 64)
                        .overlay(
                            Circle()
                                .stroke(Color.white.opacity(isSelected ? 0.9 : 0.25), lineWidth: isSelected ? 2.5 : 1)
                        )
                        .shadow(color: ZontesOldAppTheme.accentBlue.opacity(0.55), radius: 12, y: 4)

                    Image(systemName: ZontesMainTab.bikeScreen.outlineIcon)
                        .font(.system(size: 26, weight: .medium))
                        .foregroundColor(.white)
                }
                .offset(y: -18)

                Text(ZontesMainTab.bikeScreen.title)
                    .font(.sarabun(12, weight: .bold))
                    .foregroundColor(.white)
                    .offset(y: -14)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 4. HomeView (พื้นดำ หัวข้อใหญ่ซ้าย ป้ายเวอร์ชัน Bundle ปุ่มฟ้าเต็มความกว้าง)

struct HomeView: View {
    @ObservedObject var hub: ZontesAppHub
    let onOpenBikeScreen: () -> Void

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                sarabunHeader(
                    title: "ZontesDash",
                    subtitle: "\(hub.vehicleInfo.modelName) • \(hub.vehicleInfo.engineCode)"
                )

                ZontesPrimaryBlueButton(
                    title: hub.isPXCStreaming ? "กำลังส่งภาพขึ้นจอรถ (\(hub.framesSentCount) เฟรม)" : "เชื่อมต่อและส่งภาพขึ้นจอรถ",
                    systemImage: hub.isPXCStreaming ? "checkmark.circle" : "display"
                ) {
                    onOpenBikeScreen()
                }

                // การ์ดที่ 1: ภาพจอ PXC + CAR_DATA APPSTATUS
                ZontesDarkCard {
                    HStack {
                        Label("ภาพจอ TFT (PXC)", systemImage: "display")
                            .font(.sarabun(18, weight: .bold))
                            .foregroundColor(.white)
                        Spacer()
                        ZontesReadinessPill(readiness: .active("1280×528 @20fps"))
                    }
                    Text("CAR_DATA (0x20000): \(hub.pxcSession.isCarDataOpen ? "เปิดแล้ว" : "รอเปิด") • APPSTATUS TX: \(hub.pxcSession.appStatusSentCount) / ACK: \(hub.pxcSession.appStatusAckCount)")
                        .font(.sarabun(14, weight: .medium))
                        .foregroundColor(.white.opacity(0.9))
                    Text("Bluetooth: \(hub.pxcSession.bluetoothGate.summaryTH)")
                        .font(.sarabun(14, weight: .regular))
                        .foregroundColor(hub.pxcSession.bluetoothGate.isAnyBluetoothConnected ? .green : .orange)
                }

                // การ์ดที่ 2: PKE AT
                ZontesDarkCard {
                    HStack {
                        Label("กุญแจอัจฉริยะ PKE (AT)", systemImage: "key")
                            .font(.sarabun(18, weight: .bold))
                            .foregroundColor(.white)
                        Spacer()
                        ZontesReadinessPill(readiness: .partial("10,001,7 & 10,008"))
                    }
                    HStack(spacing: 10) {
                        Button("Handshake 10,001,7") { hub.pkeClient.sendHandshake10001_7() }
                            .font(.sarabun(14, weight: .semibold))
                            .buttonStyle(.borderedProminent)
                            .tint(ZontesOldAppTheme.accentBlue)
                        Button("อ่าน 10,008") { hub.pkeClient.sendStatusQuery10008() }
                            .font(.sarabun(14, weight: .semibold))
                            .buttonStyle(.bordered)
                    }
                    Text("ปุ่มล็อก/ปลดล็อก/เบาะ/ฝาถังปิดไว้จนกว่าจะจับรหัสคำสั่งจริงจากรถได้")
                        .font(.sarabun(13, weight: .regular))
                        .foregroundColor(ZontesOldAppTheme.textSecondary)
                }

                // การ์ดที่ 3: ลมยาง TPMS
                ZontesDarkCard {
                    HStack {
                        Label("ลมยาง (TPMS)", systemImage: "gauge.with.dots.needle.bottom.50percent")
                            .font(.sarabun(18, weight: .bold))
                            .foregroundColor(.white)
                        Spacer()
                        ZontesReadinessPill(readiness: hub.tpms.readiness)
                    }
                    HStack(spacing: 12) {
                        tireMiniBox(title: "ล้อหน้า", reading: hub.tpms.front)
                        tireMiniBox(title: "ล้อหลัง", reading: hub.tpms.rear)
                    }
                    Text(hub.tpms.readiness.reasonText)
                        .font(.sarabun(13, weight: .regular))
                        .foregroundColor(ZontesOldAppTheme.textSecondary)
                }

                // การ์ดที่ 4: กล้องหลัง DVR=3 & ปุ่มแฮนด์
                ZontesDarkCard {
                    HStack {
                        Label("กล้องหลัง (DVR=3) & ปุ่มแฮนด์", systemImage: "video")
                            .font(.sarabun(18, weight: .bold))
                            .foregroundColor(.white)
                        Spacer()
                        ZontesReadinessPill(readiness: hub.rearCamera.readiness)
                    }
                    Text("• กล้องหลัง: \(hub.rearCamera.readiness.reasonText)")
                        .font(.sarabun(14, weight: .regular))
                        .foregroundColor(ZontesOldAppTheme.textSecondary)
                    Text("• ปุ่มแฮนด์: \(hub.handlebar.readiness.reasonText)")
                        .font(.sarabun(14, weight: .regular))
                        .foregroundColor(ZontesOldAppTheme.textSecondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 110)
        }
        .background(ZontesOldAppTheme.background)
    }

    private func tireMiniBox(title: String, reading: ZontesTireReading) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.sarabun(13, weight: .medium))
                .foregroundColor(ZontesOldAppTheme.textSecondary)
            Text(reading.psiText)
                .font(.sarabun(20, weight: .bold))
                .foregroundColor(.white)
            Text(reading.tempText)
                .font(.sarabun(13, weight: .regular))
                .foregroundColor(ZontesOldAppTheme.textSecondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - 5. Tab กลาง: หน้า "จอรถ"

struct ZontesBikeScreenTabView: View {
    @ObservedObject var hub: ZontesAppHub

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                sarabunHeader(
                    title: "จอรถ",
                    subtitle: "PXC 1280×528 • 20fps • 3000kbps • APPSTATUS 0x20020"
                )

                ZontesPrimaryBlueButton(
                    title: hub.isPXCStreaming ? "หยุดส่งภาพขึ้นจอรถ" : "เริ่มส่งภาพขึ้นจอรถ (1280×528)",
                    systemImage: hub.isPXCStreaming ? "stop.circle" : "play.circle",
                    isDestructive: hub.isPXCStreaming
                ) {
                    hub.togglePXCStream()
                }

                ZontesDarkCard {
                    HStack {
                        Text("สถานะสตรีม PXC")
                            .font(.sarabun(18, weight: .bold))
                            .foregroundColor(.white)
                        Spacer()
                        Text(hub.isPXCStreaming ? "กำลังส่ง • \(hub.framesSentCount) เฟรม" : "หยุดอยู่")
                            .font(.sarabun(14, weight: .bold))
                            .foregroundColor(hub.isPXCStreaming ? .green : ZontesOldAppTheme.textSecondary)
                    }
                    Text("วง Wi-Fi รถ: \(hub.vehicleInfo.wifiSubnet)  |  พอร์ต: \(hub.vehicleInfo.pxcPorts)")
                        .font(.sarabun(13, weight: .regular))
                        .foregroundColor(ZontesOldAppTheme.textSecondary)
                }

                AppVersionBadge()

                ZontesDarkCard {
                    HStack {
                        Text("บันทึกสตรีมล่าสุด")
                            .font(.sarabun(18, weight: .bold))
                            .foregroundColor(.white)
                        Spacer()
                        Button("คัดลอกบันทึก") { UIPasteboard.general.string = hub.pxcSession.exportText }
                        Button("ล้าง") { hub.recentPXCLogs.removeAll() }
                            .font(.sarabun(14, weight: .semibold))
                            .foregroundColor(ZontesOldAppTheme.accentBlue)
                    }
                    if hub.recentPXCLogs.isEmpty {
                        Text("ยังไม่มีบันทึก — กดปุ่มฟ้าด้านบนเพื่อเริ่มเปิดพอร์ต 10920")
                            .font(.sarabun(14, weight: .regular))
                            .foregroundColor(ZontesOldAppTheme.textSecondary)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(hub.recentPXCLogs.prefix(25).enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.88))
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 110)
        }
        .background(ZontesOldAppTheme.background)
    }
}

// MARK: - 6. Tab 2: ข้อมูลรถ + PKE AT

struct ZontesVehicleAndPKETabView: View {
    @ObservedObject var hub: ZontesAppHub

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                sarabunHeader(title: "ข้อมูลรถ", subtitle: hub.vehicleInfo.modelName)

                ZontesPrimaryBlueButton(
                    title: "ส่ง Handshake PKE (10,001,7)",
                    systemImage: "key.radiowaves.forward"
                ) {
                    hub.pkeClient.sendHandshake10001_7()
                }

                ZontesDarkCard {
                    HStack {
                        Text("ข้อมูลตัวรถ & Telemetry")
                            .font(.sarabun(18, weight: .bold))
                            .foregroundColor(.white)
                        Spacer()
                        ZontesReadinessPill(readiness: hub.vehicleInfo.readiness)
                    }
                    infoRow("รุ่นรถ", hub.vehicleInfo.modelName)
                    infoRow("รหัสเครื่องยนต์", hub.vehicleInfo.engineCode)
                    infoRow("10,008 field1 (ดิบ)", hub.vehicleInfo.raw10008Field1)
                    infoRow("10,008 field2 (ดิบ)", hub.vehicleInfo.raw10008Field2)
                    infoRow("เลขไมล์ / น้ำมัน / วัดรอบ", "\(hub.vehicleInfo.odometerKm) / \(hub.vehicleInfo.fuelLevel) / \(hub.vehicleInfo.rpmText)")
                    Text(hub.vehicleInfo.readiness.reasonText)
                        .font(.sarabun(13, weight: .regular))
                        .foregroundColor(ZontesOldAppTheme.textSecondary)
                }

                ZontesDarkCard {
                    ZontesPKEATView(client: hub.pkeClient)
                        .frame(minHeight: 420)
                }

                ZontesDarkCard {
                    HStack {
                        Label("ปุ่มแฮนด์ Joystick", systemImage: "gamecontroller")
                            .font(.sarabun(18, weight: .bold))
                            .foregroundColor(.white)
                        Spacer()
                        ZontesReadinessPill(readiness: hub.handlebar.readiness)
                    }
                    Text(hub.handlebar.readiness.reasonText)
                        .font(.sarabun(14, weight: .regular))
                        .foregroundColor(ZontesOldAppTheme.textSecondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 110)
        }
        .background(ZontesOldAppTheme.background)
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.sarabun(15, weight: .regular))
                .foregroundColor(ZontesOldAppTheme.textSecondary)
            Spacer()
            Text(value)
                .font(.sarabun(15, weight: .semibold))
                .foregroundColor(.white)
        }
    }
}

// MARK: - 7. Tab 4: กล้องหลัง

struct ZontesRearCameraTabView: View {
    @ObservedObject var camera: ZontesRearCameraManager

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                sarabunHeader(title: "กล้องหลัง", subtitle: "DVR=3 • วง Wi-Fi รถ 192.168.3.x")

                ZontesPrimaryBlueButton(
                    title: camera.isPlaying ? "หยุดภาพกล้องหลัง" : "เปิดสตรีมจาก URL จริง",
                    systemImage: camera.isPlaying ? "stop.circle" : "video",
                    isDestructive: camera.isPlaying
                ) {
                    if camera.isPlaying { camera.stopStream() } else { camera.openVerifiedStream() }
                }

                ZontesDarkCard {
                    HStack {
                        Text("สถานะระบบกล้อง DVR")
                            .font(.sarabun(18, weight: .bold))
                            .foregroundColor(.white)
                        Spacer()
                        ZontesReadinessPill(readiness: camera.readiness)
                    }

                    if let player = camera.player {
                        VideoPlayer(player: player)
                            .frame(height: 220)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } else {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.white.opacity(0.05))
                            .frame(height: 190)
                            .overlay(
                                VStack(spacing: 8) {
                                    Image(systemName: "video.slash")
                                        .font(.system(size: 36))
                                        .foregroundColor(ZontesOldAppTheme.textSecondary)
                                    Text("รอ RTSP/HTTP URL จริงของ JC_368GV25_*")
                                        .font(.sarabun(15, weight: .semibold))
                                        .foregroundColor(.white)
                                }
                            )
                    }

                    TextField("วาง URL สตรีมจริงที่จับได้ (ไม่เดาอัตโนมัติ)", text: $camera.verifiedStreamURLString)
                        .textFieldStyle(.roundedBorder)
                        .font(.sarabun(14, weight: .regular))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    Text(camera.statusNote)
                        .font(.sarabun(13, weight: .regular))
                        .foregroundColor(ZontesOldAppTheme.textSecondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 110)
        }
        .background(ZontesOldAppTheme.background)
    }
}

// MARK: - 8. Tab 5: ตั้งค่า

struct ZontesSettingsTabView: View {
    @ObservedObject var hub: ZontesAppHub
    @State private var mcuKeyInput: String = ""

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                sarabunHeader(title: "ตั้งค่า", subtitle: "ZontesDash \(Bundle.main.zontesVersionDisplay)")

                ZontesDarkCard {
                    Text("ข้อมูลเวอร์ชันแอป (อ่านจาก Bundle อัตโนมัติ)")
                        .font(.sarabun(18, weight: .bold))
                        .foregroundColor(.white)
                    HStack {
                        Text("CFBundleShortVersionString")
                            .font(.sarabun(14, weight: .regular))
                            .foregroundColor(ZontesOldAppTheme.textSecondary)
                        Spacer()
                        Text(Bundle.main.zontesShortVersion)
                            .font(.system(.body, design: .monospaced).bold())
                            .foregroundColor(.white)
                    }
                    HStack {
                        Text("CFBundleVersion")
                            .font(.sarabun(14, weight: .regular))
                            .foregroundColor(ZontesOldAppTheme.textSecondary)
                        Spacer()
                        Text(Bundle.main.zontesBuildNumber)
                            .font(.system(.body, design: .monospaced).bold())
                            .foregroundColor(.white)
                    }
                }

                ZontesDarkCard {
                    Text("คีย์ MCU (Hex 32 ตัว / 16 ไบต์)")
                        .font(.sarabun(18, weight: .bold))
                        .foregroundColor(.white)
                    SecureField("วางคีย์ MCU 32-hex (เก็บใน Keychain ไม่ลง log)", text: $mcuKeyInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.sarabun(14, weight: .regular))
                    HStack {
                        Button("บันทึกคีย์ลง Keychain") {
                            hub.pkeClient.saveMCUKeyFromHex32(mcuKeyInput)
                            mcuKeyInput = ""
                        }
                        .font(.sarabun(14, weight: .semibold))
                        .buttonStyle(.borderedProminent)
                        .tint(ZontesOldAppTheme.accentBlue)

                        if hub.pkeClient.hasMCUKey {
                            Button("ลบคีย์", role: .destructive) {
                                hub.pkeClient.clearMCUKey()
                            }
                            .font(.sarabun(14, weight: .semibold))
                            .buttonStyle(.bordered)
                        }
                    }
                }

                ZontesDarkCard {
                    Text("PXC Identity (wake probe & CLIENT_INFO)")
                        .font(.sarabun(18, weight: .bold))
                        .foregroundColor(.white)
                    TextField("package_name", text: $hub.pxcSession.clientPackageName)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 14, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 110)
        }
        .background(ZontesOldAppTheme.background)
    }
}

// MARK: - Helper Header (Sarabun Bold 34pt + AppVersionBadge จาก Bundle)

private func sarabunHeader(title: String, subtitle: String? = nil) -> some View {
    HStack(alignment: .firstTextBaseline) {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.sarabun(34, weight: .bold))
                .foregroundColor(.white)
            if let sub = subtitle {
                Text(sub)
                    .font(.sarabun(15, weight: .medium))
                    .foregroundColor(ZontesOldAppTheme.textSecondary)
            }
        }
        Spacer()
        AppVersionBadge()
    }
}
