//
//  PXCSession.swift
//  ZontesDash — Full PXC Control + Media Session (10930 probe, 10922/10921/10920)
//  Zontes 368G ETC 2026 v2 (channel=21334)
//  การเปลี่ยนแปลงเฉพาะจุดแก้จอดำใน v2.9.0: APPSTATUS width/height ใช้ขนาดจอมือถือแนวตั้งจริงจาก UIScreen
//

import Foundation
import Network
import VideoToolbox
import CoreMedia
import CoreVideo
import CoreGraphics
import UIKit
import AVFoundation
import SwiftUI

// MARK: - Protocol Constants

public enum PXCProtocolConstants {
    public static let defaultBikeHost = "192.168.3.1"
    public static let probePort: UInt16 = 10930
    public static let controlPort: UInt16 = 10922
    public static let mediaControlPort: UInt16 = 10921
    public static let mediaStreamPort: UInt16 = 10920

    public static let packageName = "com.cfmoto.cfmotointernational"
    public static let zontesChannel = 21334

    public static let cmdCarData: UInt32       = 0x20000
    public static let cmdAppStatus: UInt32     = 0x20020
    public static let cmdAppStatusAck: UInt32  = 0x20021
    public static let cmdCheckSNResult: UInt32 = 0x201C0
    public static let cmdSyncTimeOEM: UInt32   = 0x10451
}

// MARK: - Payloads (APPSTATUS + OEM Time Sync)

public struct PXCAppStatusPayload: Codable, Equatable {
    public let displayRotation: Int
    public let width: Int
    public let height: Int
    public let enableAccessibility: Bool
    public let enableAOAHid: Bool
    public let mode: Int

    /// ใช้ขนาดหน้าจอ iPhone แนวตั้งจริง (points) แทนค่าตายตัว 390x844
    @MainActor
    public static func currentPortraitDevice() -> PXCAppStatusPayload {
        let bounds = UIScreen.main.bounds
        let portraitW = max(1, Int(min(bounds.width, bounds.height).rounded()))
        let portraitH = max(1, Int(max(bounds.width, bounds.height).rounded()))
        return PXCAppStatusPayload(
            displayRotation: 0,
            width: portraitW,
            height: portraitH,
            enableAccessibility: false,
            enableAOAHid: true,
            mode: 2
        )
    }

    public func encodedJSONData() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.withoutEscapingSlashes]
        return try enc.encode(self)
    }
}

public struct PXCSystemTimeOEMPayload: Codable {
    public let time: Int64
    public let currentTime: Int64
    public let currentTimeZone: String
    public let dateTime: String

    public static func now() -> PXCSystemTimeOEMPayload {
        let now = Date()
        let tz = TimeZone.current
        let epochMs = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
        let offsetMs = Int64(tz.secondsFromGMT(for: now)) * 1000

        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = tz
        df.dateFormat = "dd.MM.yyyy HH:mm:ss:SSS"

        return PXCSystemTimeOEMPayload(
            time: epochMs,
            currentTime: epochMs + offsetMs,
            currentTimeZone: tz.identifier,
            dateTime: df.string(from: now)
        )
    }

    public func encodedJSONData() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.withoutEscapingSlashes]
        return try enc.encode(self)
    }
}

// MARK: - CmdBaseHead Framing Helper

public enum PXCCmdBaseHead {
    public static func encode(cmd: UInt32, payload: Data) -> Data {
        var out = Data(capacity: 8 + payload.count)
        var cmdLE = cmd.littleEndian
        var lenLE = UInt32(payload.count).littleEndian
        withUnsafeBytes(of: &cmdLE) { out.append(contentsOf: \$0) }
        withUnsafeBytes(of: &lenLE) { out.append(contentsOf: \$0) }
        out.append(payload)
        return out
    }
}

// MARK: - Internal H.264 Access Unit & Protected Queue

private struct PXCEncodedAU {
    let frameIndex: Int
    let isKeyFrame: Bool
    let nalTypes: [UInt8]
    let annexBData: Data

    func pxc10920Packet() -> Data {
        var pkt = Data(capacity: 4 + annexBData.count)
        var lenLE = Int32(annexBData.count).littleEndian
        withUnsafeBytes(of: &lenLE) { pkt.append(contentsOf: \$0) }
        pkt.append(annexBData)
        return pkt
    }
}

private final class PXCFrameQueue {
    private let lock = NSLock()
    private let sem = DispatchSemaphore(value: 0)
    private var pending: PXCEncodedAU?
    private var lastIDR: PXCEncodedAU?

    func enqueue(_ au: PXCEncodedAU) {
        lock.lock()
        let wasEmpty = (pending == nil)
        if au.isKeyFrame {
            lastIDR = au
            pending = au
        } else if pending?.isKeyFrame != true {
            pending = au
        }
        lock.unlock()
        if wasEmpty { sem.signal() }
    }

    func dequeue(timeout: TimeInterval = 0.25) -> (au: PXCEncodedAU, fallback: Bool)? {
        if let f = popPending() { return (f, false) }
        _ = sem.wait(timeout: .now() + timeout)
        if let f = popPending() { return (f, false) }
        lock.lock()
        let fb = lastIDR
        lock.unlock()
        return fb.map { (\$0, true) }
    }

    func reset() {
        lock.lock()
        pending = nil
        lastIDR = nil
        lock.unlock()
    }

    private func popPending() -> PXCEncodedAU? {
        lock.lock()
        defer { lock.unlock() }
        let item = pending
        pending = nil
        return item
    }
}

// MARK: - PXCSession (Singleton + Full Required API)

public final class PXCSession: ObservableObject {
    public static let shared = PXCSession()

    // API หลักที่ UI / Hub ต้องใช้ครบ
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var framesSent: Int = 0
    @Published public private(set) var lines: [String] = []
    @Published public private(set) var isCarDataOpen: Bool = false
    @Published public private(set) var appStatusSentCount: Int = 0
    @Published public private(set) var appStatusAckCount: Int = 0

    // สถานะ/สาเหตุแสดงทั้งหน้าแรก หน้าจอรถ และบนภาพส่งขึ้นจอรถ
    @Published public private(set) var statusTitle: String = "พร้อมเชื่อมต่อ"
    @Published public private(set) var statusReason: String = "เกาะ Wi-Fi รถ (192.168.3.x) และเปิดหน้า QR บนจอรถก่อนกดเริ่ม"
    @Published public private(set) var lastEvent: String = "ยังไม่เริ่มเซสชัน"
    @Published public private(set) var checkSNSentOnCarData: Bool = false
    @Published public private(set) var timeSyncReplyCount: Int = 0
    @Published public private(set) var isBluetoothConnected: Bool = false
    @Published public private(set) var activeAppStatusDimensions: String = "--"

    @Published public var bikeHost: String = PXCProtocolConstants.defaultBikeHost
    @Published public var useColorBarsOverlay: Bool = false

    /// ข้อความบันทึกเต็มสำหรับปุ่มคัดลอกบันทึก (Copy Log)
    public var exportText: String {
        let header = "ZontesDash \(Bundle.main.zontesVersionDisplay) | status=\(statusTitle) | frames=\(framesSent) | CAR_DATA=\(isCarDataOpen) | APPSTATUS=\(appStatusSentCount)/ACK=\(appStatusAckCount) | dim=\(activeAppStatusDimensions)"
        return ([header] + lines.reversed()).joined(separator: "\n")
    }

    /// เปิดโอกาสให้เสียบ CmdBaseHead encoder เฉพาะหากต่างจากค่าเริ่มต้น
    public var cmdBaseHeadEncoder: (UInt32, Data) -> Data = PXCCmdBaseHead.encode

    // สเปกภาพ v2.8/v2.9 Baseline ตรงแอปเก่า: 1280x528 @20fps 3000kbps everyIDR
    public let canvasWidth: Int = 1280
    public let canvasHeight: Int = 528
    public let targetFPS: Int32 = 20
    public let bitrateBps: Int = 3_000_000

    private let ioQueue = DispatchQueue(label: "com.zontesdash.pxc.io", qos: .userInteractive)
    private let renderQueue = DispatchQueue(label: "com.zontesdash.pxc.render", qos: .userInteractive)
    private let frameQueue = PXCFrameQueue()
    private let stateLock = NSLock()

    private var ctrlListener: NWListener?      // 10922
    private var mediaCtrlListener: NWListener? // 10921
    private var streamListener: NWListener?    // 10920

    private var carDataConn: NWConnection?
    private var mediaCtrlConn: NWConnection?
    private var streamConn: NWConnection?

    private var vtSession: VTCompressionSession?
    private var renderTimer: DispatchSourceTimer?
    private var appStatusTimer: DispatchSourceTimer?
    private var pollWatchdog: DispatchSourceTimer?

    private var frameCounter: Int = 0
    private var sentCountInternal: Int = 0
    private var lastPollTime: CFAbsoluteTime = 0
    private var isEncodingActive: Bool = false
    private var lastDedupErr: String? = nil
    private var cachedAppStatusPayload: PXCAppStatusPayload = PXCAppStatusPayload(
        displayRotation: 0, width: 390, height: 844,
        enableAccessibility: false, enableAOAHid: true, mode: 2
    )

    private static let startCode = Data([0x00, 0x00, 0x00, 0x01])
    private static let timeFmt: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        return df
    }()

    private init() {
        refreshBluetoothStatus()
    }

    // MARK: - Public Lifecycle API (start / stop / clearLogs)

    public func start() {
        guard !isRunning else { return }
        refreshBluetoothStatus()

        Task { @MainActor in
            let realPortrait = PXCAppStatusPayload.currentPortraitDevice()
            self.cachedAppStatusPayload = realPortrait
            self.activeAppStatusDimensions = "\(realPortrait.width)x\(realPortrait.height)"
            self.isRunning = true
            self.framesSent = 0
            self.isCarDataOpen = false
            self.appStatusSentCount = 0
            self.appStatusAckCount = 0
            self.checkSNSentOnCarData = false
            self.timeSyncReplyCount = 0
            self.updateStatus(
                title: "กำลังเปิดพอร์ต PXC",
                reason: "รอจอรถต่อกลับ 10922/10921/10920 (APPSTATUS \(realPortrait.width)x\(realPortrait.height))",
                event: "start() \(Bundle.main.zontesVersionDisplay)"
            )
            self.appendLog("START \(Bundle.main.zontesVersionDisplay) | pkg=\(PXCProtocolConstants.packageName) | ch=\(PXCProtocolConstants.zontesChannel) | APPSTATUS=\(realPortrait.width)x\(realPortrait.height)")

            self.ioQueue.async { [weak self] in
                self?.bootListenersAndProbe()
            }
        }
    }

    public func stop() {
        ioQueue.async { [weak self] in
            self?.teardownAll(reason: "ผู้ใช้สั่งหยุดเซสชัน")
        }
    }

    public func clearLogs() {
        DispatchQueue.main.async {
            self.lines.removeAll()
        }
    }

    public func refreshBluetoothStatus() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        let connected = outputs.contains {
            \$0.portType == .bluetoothHFP || \$0.portType == .bluetoothA2DP || \$0.portType == .bluetoothLE
        }
        DispatchQueue.main.async {
            self.isBluetoothConnected = connected
        }
    }

    // MARK: - Listeners (10922 / 10921 / 10920) & Wake Probe (10930)

    private func bootListenersAndProbe() {
        lastDedupErr = nil
        sentCountInternal = 0
        frameQueue.reset()

        do {
            ctrlListener = try makeTCPListener(port: PXCProtocolConstants.controlPort) { [weak self] conn in
                self?.acceptCarDataOrControl(conn)
            }
            mediaCtrlListener = try makeTCPListener(port: PXCProtocolConstants.mediaControlPort) { [weak self] conn in
                self?.acceptMediaControl(conn)
            }
            streamListener = try makeTCPListener(port: PXCProtocolConstants.mediaStreamPort) { [weak self] conn in
                self?.acceptMediaStream(conn)
            }
            appendLog("LISTEN OK: 10922 / 10921 / 10920")
            sendWakeProbe10930()
        } catch {
            appendLog("LISTEN FAILED: \(error.localizedDescription)")
            teardownAll(reason: "เปิดพอร์ต PXC ไม่สำเร็จ: \(error.localizedDescription)")
        }
    }

    private func makeTCPListener(port: UInt16, handler: @escaping (NWConnection) -> Void) throws -> NWListener {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw NSError(domain: "PXCSession", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid port \(port)"])
        }
        let params = NWParameters.tcp
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
            tcp.enableKeepalive = true
        }
        let listener = try NWListener(using: params, on: nwPort)
        listener.newConnectionHandler = handler
        listener.start(queue: ioQueue)
        return listener
    }

    private func sendWakeProbe10930() {
        let host = NWEndpoint.Host(bikeHost)
        guard let port = NWEndpoint.Port(rawValue: PXCProtocolConstants.probePort) else { return }
        let conn = NWConnection(host: host, port: port, using: .tcp)
        conn.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                let probeJSON = "{\"packageName\":\"\(PXCProtocolConstants.packageName)\",\"channel\":\(PXCProtocolConstants.zontesChannel)}"
                conn.send(content: Data(probeJSON.utf8), completion: .contentProcessed { _ in
                    self.appendLog("PROBE 10930 sent -> \(self.bikeHost) (pkg=\(PXCProtocolConstants.packageName))")
                    conn.cancel()
                })
            case .failed(let err):
                self.logOnce(key: "probe_fail", msg: "PROBE 10930 failed: \(err.localizedDescription) — ตรวจว่าเกาะ Wi-Fi 192.168.3.x และจออยู่หน้า QR")
                self.updateStatus(title: "รอจอรถต่อกลับ", reason: "ส่ง probe 10930 ไม่ถึง \(self.bikeHost) (ตรวจ Wi-Fi 192.168.3.x)", event: "probe 10930 failed")
                conn.cancel()
            default:
                break
            }
        }
        conn.start(queue: ioQueue)
    }

    // MARK: - Port 10922: CAR_DATA (0x20000) + APPSTATUS (0x20020/0x20021) + CHECK_SN_RESULT (0x201C0) + OEM Time (0x10451)

    private func acceptCarDataOrControl(_ conn: NWConnection) {
        carDataConn?.cancel()
        carDataConn = conn
        conn.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                self.handleCarDataOpened(conn)
                self.receiveCarDataLoop(on: conn)
            case .failed(let err):
                self.logOnce(key: "10922_fail", msg: "CAR_DATA 10922 failed: \(err.localizedDescription)")
                self.stopAppStatusLoop()
                DispatchQueue.main.async { self.isCarDataOpen = false }
            case .cancelled:
                self.stopAppStatusLoop()
                DispatchQueue.main.async { self.isCarDataOpen = false }
            default:
                break
            }
        }
        conn.start(queue: ioQueue)
    }

    public func handleCarDataOpened(_ conn: NWConnection) {
        DispatchQueue.main.async {
            self.isCarDataOpen = true
        }
        appendLog("CAR_DATA (0x20000) opened -> scheduling APPSTATUS (0x20020) in 130ms, repeat 1.0s")
        updateStatus(title: "CAR_DATA เปิดแล้ว", reason: "กำลังส่ง APPSTATUS 0x20020 (\(cachedAppStatusPayload.width)x\(cachedAppStatusPayload.height)) ทุก 1 วิ", event: "CAR_DATA opened")
        startAppStatusLoop(on: conn)
    }

    private func startAppStatusLoop(on conn: NWConnection) {
        stopAppStatusLoop()
        let timer = DispatchSource.makeTimerSource(queue: ioQueue)
        timer.schedule(deadline: .now() + .milliseconds(130), repeating: 1.0, leeway: .milliseconds(20))
        timer.setEventHandler { [weak self] in
            self?.sendAppStatusOnce(on: conn)
        }
        timer.resume()
        appStatusTimer = timer
    }

    private func stopAppStatusLoop() {
        appStatusTimer?.cancel()
        appStatusTimer = nil
    }

    private func sendAppStatusOnce(on conn: NWConnection) {
        do {
            let json = try cachedAppStatusPayload.encodedJSONData()
            let frame = cmdBaseHeadEncoder(PXCProtocolConstants.cmdAppStatus, json)
            conn.send(content: frame, completion: .contentProcessed { [weak self] err in
                guard let self = self else { return }
                if let err = err {
                    self.logOnce(key: "appstatus_tx", msg: "APPSTATUS TX error: \(err.localizedDescription)")
                    return
                }
                DispatchQueue.main.async {
                    self.appStatusSentCount += 1
                    let n = self.appStatusSentCount
                    if n == 1 || n % 30 == 0 {
                        self.appendLog("CAR_DATA TX APPSTATUS (0x20020) #\(n) \(self.cachedAppStatusPayload.width)x\(self.cachedAppStatusPayload.height)")
                    }
                }
            })
        } catch {
            logOnce(key: "appstatus_json", msg: "APPSTATUS encode error: \(error.localizedDescription)")
        }
    }

    /// ส่ง CHECK_SN_RESULT (0x201C0) บนสาย CAR_DATA เท่านั้น (ไม่ส่งบน CAR_CTRL)
    public func sendCheckSNResultOnCarData(payload: Data) {
        ioQueue.async { [weak self] in
            guard let self = self, let conn = self.carDataConn else { return }
            let frame = self.cmdBaseHeadEncoder(PXCProtocolConstants.cmdCheckSNResult, payload)
            conn.send(content: frame, completion: .contentProcessed { err in
                if err == nil {
                    DispatchQueue.main.async { self.checkSNSentOnCarData = true }
                    self.appendLog("CAR_DATA TX CHECK_SN_RESULT (0x201C0) \(payload.count)B")
                }
            })
        }
    }

    /// ตอบเวลา JSON 0x10451 แบบ Zontes OEM
    public func sendOEMTimeSyncReply(on conn: NWConnection) {
        do {
            let json = try PXCSystemTimeOEMPayload.now().encodedJSONData()
            let frame = cmdBaseHeadEncoder(PXCProtocolConstants.cmdSyncTimeOEM, json)
            conn.send(content: frame, completion: .contentProcessed { [weak self] err in
                guard let self = self, err == nil else { return }
                DispatchQueue.main.async { self.timeSyncReplyCount += 1 }
                self.appendLog("CAR_DATA TX OEM_TIME (0x10451) \(json.count)B")
            })
        } catch {
            logOnce(key: "time_enc", msg: "OEM_TIME encode failed: \(error.localizedDescription)")
        }
    }

    private func receiveCarDataLoop(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 8, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            if let error = error {
                self.logOnce(key: "10922_rx", msg: "CAR_DATA RX err: \(error.localizedDescription)")
                self.stopAppStatusLoop()
                return
            }
            if let data = data, data.count >= 8 {
                let cmd = data.withUnsafeBytes { \$0.load(as: UInt32.self) }.littleEndian
                self.handleIncomingCarData(cmd: cmd, payload: data.dropFirst(8), on: conn)
            }
            if isComplete {
                self.appendLog("CAR_DATA EOF by bike")
                self.stopAppStatusLoop()
                DispatchQueue.main.async { self.isCarDataOpen = false }
                return
            }
            self.receiveCarDataLoop(on: conn)
        }
    }

    private func handleIncomingCarData(cmd: UInt32, payload: Data, on conn: NWConnection) {
        switch cmd {
        case PXCProtocolConstants.cmdAppStatusAck:
            // กลืน ACK 0x20021 ห้ามตอบซ้ำ
            DispatchQueue.main.async {
                self.appStatusAckCount += 1
                let n = self.appStatusAckCount
                if n == 1 || n % 30 == 0 {
                    self.appendLog("CAR_DATA RX APPSTATUS_ACK (0x20021) #\(n) swallowed")
                }
            }
        case PXCProtocolConstants.cmdSyncTimeOEM:
            sendOEMTimeSyncReply(on: conn)
        case PXCProtocolConstants.cmdCheckSNResult:
            sendCheckSNResultOnCarData(payload: Data("{\"result\":0}".utf8))
        default:
            break
        }
    }

    // MARK: - Port 10921: Media Control

    private func acceptMediaControl(_ conn: NWConnection) {
        mediaCtrlConn?.cancel()
        mediaCtrlConn = conn
        conn.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            if case .ready = state {
                self.appendLog("10921 Media Control connected -> preparing 1280x528 @20fps 3000kbps")
                self.startVideoEncoderAndRenderLoop()
                self.receiveMediaControlLoop(on: conn)
            } else if case .failed(let err) = state {
                self.logOnce(key: "10921_fail", msg: "10921 failed: \(err.localizedDescription)")
                self.stopEncoderAndRenderLoop()
            }
        }
        conn.start(queue: ioQueue)
    }

    private func receiveMediaControlLoop(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 2048) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            if let error = error {
                self.logOnce(key: "10921_rx", msg: "10921 RX err: \(error.localizedDescription)")
                self.stopEncoderAndRenderLoop()
                return
            }
            if isComplete && (data == nil || data?.isEmpty == true) {
                self.appendLog("10921 EOF by bike")
                self.stopEncoderAndRenderLoop()
                return
            }
            self.receiveMediaControlLoop(on: conn)
        }
    }

    // MARK: - Port 10920: Media Stream (cmd114 poll -> raw [size i32 LE][Annex-B AU])

    private func acceptMediaStream(_ conn: NWConnection) {
        streamConn?.cancel()
        streamConn = conn
        sentCountInternal = 0
        lastPollTime = CFAbsoluteTimeGetCurrent()

        conn.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                self.appendLog("10920 Media Stream connected")
                self.updateStatus(title: "กำลังส่งภาพขึ้นจอรถ", reason: "1280×528 @20fps 3000kbps Baseline everyIDR", event: "10920 connected")
                self.startVideoEncoderAndRenderLoop()
                self.startPollWatchdog()
                self.readNextPoll114(on: conn)
            case .failed(let err):
                self.logOnce(key: "10920_fail", msg: "10920 failed at #\(self.sentCountInternal): \(err.localizedDescription)")
                self.stopEncoderAndRenderLoop()
                self.stopPollWatchdog()
            case .cancelled:
                self.stopEncoderAndRenderLoop()
                self.stopPollWatchdog()
            default:
                break
            }
        }
        conn.start(queue: ioQueue)
    }

    private func readNextPoll114(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 512) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            if let error = error {
                self.logOnce(key: "10920_rx", msg: "10920 RX err at #\(self.sentCountInternal): \(error.localizedDescription)")
                self.stopEncoderAndRenderLoop()
                conn.cancel()
                return
            }
            if isComplete && (data == nil || data?.isEmpty == true) {
                self.appendLog("10920 EOF at #\(self.sentCountInternal)")
                self.stopEncoderAndRenderLoop()
                conn.cancel()
                return
            }

            let now = CFAbsoluteTimeGetCurrent()
            let gapMs = Int((now - self.lastPollTime) * 1000.0)
            self.lastPollTime = now

            guard let item = self.frameQueue.dequeue(timeout: 0.25) else {
                self.readNextPoll114(on: conn)
                return
            }

            let pkt = item.au.pxc10920Packet()
            self.sentCountInternal += 1
            let n = self.sentCountInternal

            if item.au.isKeyFrame || n <= 3 || n % 20 == 0 {
                let fb = item.fallback ? " [FB]" : ""
                self.appendLog("10920 TX #\(n) NAL=\(item.au.nalTypes) size=\(item.au.annexBData.count)B gap=\(gapMs)ms\(fb)")
                DispatchQueue.main.async { self.framesSent = n }
            }

            conn.send(content: pkt, completion: .contentProcessed { [weak self] sendErr in
                guard let self = self else { return }
                if let sendErr = sendErr {
                    self.logOnce(key: "10920_tx", msg: "10920 TX err at #\(n): \(sendErr.localizedDescription)")
                    self.stopEncoderAndRenderLoop()
                    conn.cancel()
                    return
                }
                self.readNextPoll114(on: conn)
            })
        }
    }

    private func startPollWatchdog() {
        stopPollWatchdog()
        let t = DispatchSource.makeTimerSource(queue: ioQueue)
        t.schedule(deadline: .now() + 1.0, repeating: 1.0)
        t.setEventHandler { [weak self] in
            guard let self = self else { return }
            let elapsed = CFAbsoluteTimeGetCurrent() - self.lastPollTime
            if elapsed >= 5.0 && self.sentCountInternal > 0 {
                self.logOnce(key: "poll_stall", msg: "10920 poll stalled \(Int(elapsed))s at #\(self.sentCountInternal) -> pausing encoder")
                self.updateStatus(title: "จอหยุดขอเฟรม", reason: "ไม่มี cmd114 เกิน 5 วิ (หยุด encode เพื่อกัน -12903)", event: "poll stalled #\(self.sentCountInternal)")
                self.stopEncoderAndRenderLoop()
                self.stopPollWatchdog()
            }
        }
        t.resume()
        pollWatchdog = t
    }

    private func stopPollWatchdog() {
        pollWatchdog?.cancel()
        pollWatchdog = nil
    }

    // MARK: - VideoToolbox H.264 (1280x528 @20fps 3000kbps Baseline 3.1 everyIDR) + Status Overlay Renderer

    private func startVideoEncoderAndRenderLoop() {
        stateLock.lock()
        let alreadyActive = isEncodingActive && vtSession != nil
        stateLock.unlock()
        if alreadyActive { return }

        stopEncoderAndRenderLoop()

        var newVT: VTCompressionSession?
        let st = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(canvasWidth),
            height: Int32(canvasHeight),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: Self.vtCallback,
            refcon: UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque()),
            compressionSessionOut: &newVT
        )
        guard st == noErr, let vt = newVT else {
            logOnce(key: "vt_create", msg: "VTCompressionSessionCreate failed (\(st))")
            return
        }

        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Baseline_3_1)
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_H264EntropyMode, value: kVTH264EntropyMode_CAVLC)
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: NSNumber(value: 1))
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: targetFPS))
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: bitrateBps))
        let rateLimits: [NSNumber] = [NSNumber(value: bitrateBps / 8), NSNumber(value: 1)]
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_DataRateLimits, value: rateLimits as CFArray)
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: targetFPS))
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: 1.0))
        VTCompressionSessionPrepareToEncodeFrames(vt)

        stateLock.lock()
        vtSession = vt
        isEncodingActive = true
        frameCounter = 0
        stateLock.unlock()

        let timer = DispatchSource.makeTimerSource(queue: renderQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(50)) // 20fps
        timer
