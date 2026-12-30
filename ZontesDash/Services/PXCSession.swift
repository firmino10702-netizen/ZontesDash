//
//  PXCSession.swift
//  ZontesDash v2.9.0 (20) — Full PXC Control + Media Session (Zontes 368G ETC 2026, ch=21334)
//  Framing: CmdBaseHead 16 bytes (magic = cmd ^ totalLen, totalLen = 16 + payload.count)
//  การเปลี่ยนตัวแปรแก้จอดำเพียงจุดเดียวจาก v2.8: APPSTATUS (0x20020) ใช้ขนาดจอ iPhone แนวตั้งจริง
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

// MARK: - 1. Protocol Constants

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
    public static let cmdHUQueryTime: UInt32   = 0x10450
    public static let cmdSyncTimeOEM: UInt32   = 0x10451
}

// MARK: - 2. CmdBaseHead 16-Byte Framing (magic = cmd XOR totalLen)

public enum PXCCmdBaseHeadOrder {
    case magicCmdLenReserved   // [magic][cmd][totalLen][reserved]
    case cmdLenMagicReserved   // [cmd][totalLen][magic][reserved]
}

public struct PXCCmdBaseHeadFrame {
    public let magic: UInt32
    public let cmd: UInt32
    public let totalLen: UInt32
    public let reserved: UInt32
    public let payload: Data

    public var isMagicValid: Bool {
        magic == (cmd ^ totalLen)
    }
}

public enum PXCCmdBaseHead {
    public static let headerSize = 16
    /// สลับบรรทัดนี้บรรทัดเดียวหาก v2.8 เรียงลำดับฟิลด์เป็น cmd, totalLen, magic, reserved
    public static var fieldOrder: PXCCmdBaseHeadOrder = .cmdLenMagicReserved

    public static func encode(cmd: UInt32, payload: Data, reserved: UInt32 = 0) -> Data {
        let totalLen = UInt32(headerSize + payload.count)
        let magic = cmd ^ totalLen
        var out = Data(capacity: Int(totalLen))

        let fields: [UInt32]
        switch fieldOrder {
        case .magicCmdLenReserved:
            fields = [magic, cmd, totalLen, reserved]
        case .cmdLenMagicReserved:
            fields = [cmd, totalLen, magic, reserved]
        }

        for f in fields {
            var le = f.littleEndian
            withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        out.append(payload)
        return out
    }

    /// ดึงเฟรม 16-byte header ที่สมบูรณ์ออกจาก TCP stream buffer (รองรับ TCP fragmentation)
    public static func popFrames(from buffer: inout Data) -> [PXCCmdBaseHeadFrame] {
        var result: [PXCCmdBaseHeadFrame] = []
        while buffer.count >= headerSize {
            let w0 = readUInt32LE(buffer, offset: 0)
            let w1 = readUInt32LE(buffer, offset: 4)
            let w2 = readUInt32LE(buffer, offset: 8)
            let w3 = readUInt32LE(buffer, offset: 12)

            let magic: UInt32
            let cmd: UInt32
            let totalLen: UInt32
            let reserved = w3
            switch fieldOrder {
            case .magicCmdLenReserved:
                magic = w0; cmd = w1; totalLen = w2
            case .cmdLenMagicReserved:
                cmd = w0; totalLen = w1; magic = w2
            }

            guard magic == (cmd ^ totalLen),
                  totalLen >= UInt32(headerSize),
                  totalLen <= 262_144 else {
                // เลื่อนทีละ 1 ไบต์เพื่อ resync หากข้อมูลไม่ตรง magic
                buffer.removeFirst(1)
                continue
            }

            let frameLen = Int(totalLen)
            guard buffer.count >= frameLen else { break }

            let payload = Data(buffer.subdata(in: headerSize..<frameLen))
            buffer.removeFirst(frameLen)
            result.append(PXCCmdBaseHeadFrame(
                magic: magic, cmd: cmd, totalLen: totalLen, reserved: reserved, payload: payload
            ))
        }
        return result
    }

    private static func readUInt32LE(_ data: Data, offset: Int) -> UInt32 {
        let start = data.startIndex + offset
        let b0 = UInt32(data[start])
        let b1 = UInt32(data[start + 1]) << 8
        let b2 = UInt32(data[start + 2]) << 16
        let b3 = UInt32(data[start + 3]) << 24
        return b0 | b1 | b2 | b3
    }
}

// MARK: - 3. Payloads (APPSTATUS 0x20020 & OEM Time 0x10451)

public struct PXCAppStatusPayload: Codable, Equatable {
    public let displayRotation: Int
    public let width: Int
    public let height: Int
    public let enableAccessibility: Bool
    public let enableAOAHid: Bool
    public let mode: Int

    @MainActor
    public static func currentPortraitDevice() -> PXCAppStatusPayload {
        let bounds = UIScreen.main.bounds
        let w = max(1, Int(min(bounds.width, bounds.height).rounded()))
        let h = max(1, Int(max(bounds.width, bounds.height).rounded()))
        return PXCAppStatusPayload(
            displayRotation: 0, width: w, height: h,
            enableAccessibility: false, enableAOAHid: true, mode: 2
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

// MARK: - 4. Internal H.264 Access Unit & IDR-Protected Queue

private struct PXCEncodedAU {
    let frameIndex: Int
    let isKeyFrame: Bool
    let nalTypes: [UInt8]
    let annexBData: Data

    func pxc10920Packet() -> Data {
        var pkt = Data(capacity: 4 + annexBData.count)
        var lenLE = Int32(annexBData.count).littleEndian
        withUnsafeBytes(of: &lenLE) { pkt.append(contentsOf: $0) }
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
        if let fresh = popPending() { return (fresh, false) }
        _ = sem.wait(timeout: .now() + timeout)
        if let fresh = popPending() { return (fresh, false) }
        lock.lock()
        let fb = lastIDR
        lock.unlock()
        return fb.map { ($0, true) }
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

// MARK: - 5. PXCSession (Singleton + Full UI/Hub API)

public final class PXCSession: ObservableObject {
    public static let shared = PXCSession()

    // Core API ที่ UI / Hub ใช้
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var framesSent: Int = 0
    @Published public private(set) var lines: [String] = []
    @Published public private(set) var isCarDataOpen: Bool = false
    @Published public private(set) var appStatusSentCount: Int = 0
    @Published public private(set) var appStatusAckCount: Int = 0

    // สถานะ/สาเหตุแสดงทั้งหน้าแรก หน้าจอรถ และบนภาพที่ส่งขึ้นจอรถ
    @Published public private(set) var statusTitle: String = "พร้อมเชื่อมต่อ"
    @Published public private(set) var statusReason: String = "เกาะ Wi-Fi รถ (192.168.3.x) และเปิดหน้า QR บนจอรถก่อนกดเริ่ม"
    @Published public private(set) var lastEvent: String = "ยังไม่เริ่มเซสชัน"
    @Published public private(set) var checkSNSentOnCarData: Bool = false
    @Published public private(set) var timeSyncReplyCount: Int = 0
    @Published public private(set) var isBluetoothConnected: Bool = false
    @Published public private(set) var activeAppStatusDimensions: String = "--"

    @Published public var bikeHost: String = PXCProtocolConstants.defaultBikeHost
    @Published public var useColorBarsOverlay: Bool = false


    // Compatibility API for legacy views (HomeView/ProbeView)
    public var stage: String { statusTitle }
    public var keyframesSent: Int { framesSent / 20 }
    public var lastNALs: String { framesSent > 0 ? "[7, 8, 6, 5] IDR / [1] P" : "-" }
    public func start(host: String) { bikeHost = host; start() }

    public var exportText: String {
        let head = "ZontesDash \(Bundle.main.zontesVersionDisplay) | status=\(statusTitle) | frames=\(framesSent) | CAR_DATA=\(isCarDataOpen) | APPSTATUS=\(appStatusSentCount)/ACK=\(appStatusAckCount) | dim=\(activeAppStatusDimensions)"
        return ([head] + lines.reversed()).joined(separator: "\n")
    }

    public let canvasWidth: Int = 1280
    public let canvasHeight: Int = 528
    public let targetFPS: Int32 = 20
    public let bitrateBps: Int = 3_000_000

    private let ioQueue = DispatchQueue(label: "com.zontesdash.pxc.io", qos: .userInteractive)
    private let renderQueue = DispatchQueue(label: "com.zontesdash.pxc.render", qos: .userInteractive)
    private let frameQueue = PXCFrameQueue()
    private let stateLock = NSLock()

    private var ctrlListener: NWListener?
    private var mediaCtrlListener: NWListener?
    private var streamListener: NWListener?

    private var carDataConn: NWConnection?
    private var mediaCtrlConn: NWConnection?
    private var streamConn: NWConnection?
    private var carDataRxBuffer = Data()

    private var vtSession: VTCompressionSession?
    private var renderTimer: DispatchSourceTimer?
    private var appStatusTimer: DispatchSourceTimer?
    private var pollWatchdog: DispatchSourceTimer?

    private var frameCounter: Int = 0
    private var sentCountInternal: Int = 0
    private var lastPollTime: CFAbsoluteTime = 0
    private var isEncodingActive: Bool = false
    private var lastDedupErr: String? = nil
    private var cachedStatusTitle: String = "พร้อมเชื่อมต่อ"
    private var cachedAppStatusPayload = PXCAppStatusPayload(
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

    // MARK: Public Lifecycle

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
            self.appendLog("START \(Bundle.main.zontesVersionDisplay) | pkg=\(PXCProtocolConstants.packageName) | ch=\(PXCProtocolConstants.zontesChannel) | CmdBaseHead=16B | APPSTATUS=\(realPortrait.width)x\(realPortrait.height)")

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
        DispatchQueue.main.async { self.lines.removeAll() }
    }

    public func refreshBluetoothStatus() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        let ok = outputs.contains {
            $0.portType == .bluetoothHFP || $0.portType == .bluetoothA2DP || $0.portType == .bluetoothLE
        }
        DispatchQueue.main.async { self.isBluetoothConnected = ok }
    }

    // MARK: Listeners (10922 / 10921 / 10920) & Wake Probe (10930)

    private func bootListenersAndProbe() {
        lastDedupErr = nil
        sentCountInternal = 0
        carDataRxBuffer.removeAll(keepingCapacity: false)
        frameQueue.reset()

        do {
            ctrlListener = try makeTCPListener(port: PXCProtocolConstants.controlPort) { [weak self] c in
                self?.acceptCarData(c)
            }
            mediaCtrlListener = try makeTCPListener(port: PXCProtocolConstants.mediaControlPort) { [weak self] c in
                self?.acceptMediaControl(c)
            }
            streamListener = try makeTCPListener(port: PXCProtocolConstants.mediaStreamPort) { [weak self] c in
                self?.acceptMediaStream(c)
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
                let json = "{\"packageName\":\"\(PXCProtocolConstants.packageName)\",\"channel\":\(PXCProtocolConstants.zontesChannel)}"
                conn.send(content: Data(json.utf8), completion: .contentProcessed { _ in
                    self.appendLog("PROBE 10930 sent -> \(self.bikeHost)")
                    conn.cancel()
                })
            case .failed(let err):
                self.logOnce(key: "probe_fail", msg: "PROBE 10930 failed: \(err.localizedDescription)")
                self.updateStatus(title: "รอจอรถต่อกลับ", reason: "ส่ง probe 10930 ไม่ถึง \(self.bikeHost) (ตรวจ Wi-Fi 192.168.3.x)", event: "probe 10930 failed")
                conn.cancel()
            default:
                break
            }
        }
        conn.start(queue: ioQueue)
    }

    // MARK: Port 10922 — CAR_DATA (16-Byte CmdBaseHead)

    private func acceptCarData(_ conn: NWConnection) {
        carDataConn?.cancel()
        carDataConn = conn
        carDataRxBuffer.removeAll(keepingCapacity: false)

        conn.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                DispatchQueue.main.async { self.isCarDataOpen = true }
                self.appendLog("CAR_DATA (10922) opened -> APPSTATUS 0x20020 in 130ms, repeat 1.0s")
                self.updateStatus(
                    title: "CAR_DATA เปิดแล้ว",
                    reason: "ส่ง APPSTATUS 0x20020 (\(self.cachedAppStatusPayload.width)x\(self.cachedAppStatusPayload.height)) ทุก 1 วิ",
                    event: "CAR_DATA opened"
                )
                self.startAppStatusLoop(on: conn)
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
            let frame = PXCCmdBaseHead.encode(cmd: PXCProtocolConstants.cmdAppStatus, payload: json)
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
                        self.appendLog("CAR_DATA TX APPSTATUS (0x20020) #\(n) \(self.cachedAppStatusPayload.width)x\(self.cachedAppStatusPayload.height) [16B head]")
                    }
                }
            })
        } catch {
            logOnce(key: "appstatus_json", msg: "APPSTATUS JSON encode failed: \(error.localizedDescription)")
        }
    }

    public func sendCheckSNResultOnCarData(payload: Data = Data("{\"result\":0}".utf8)) {
        ioQueue.async { [weak self] in
            guard let self = self, let conn = self.carDataConn else { return }
            let frame = PXCCmdBaseHead.encode(cmd: PXCProtocolConstants.cmdCheckSNResult, payload: payload)
            conn.send(content: frame, completion: .contentProcessed { err in
                if err == nil {
                    DispatchQueue.main.async { self.checkSNSentOnCarData = true }
                    self.appendLog("CAR_DATA TX CHECK_SN_RESULT (0x201C0) \(payload.count)B")
                }
            })
        }
    }

    private func sendOEMTimeReply(on conn: NWConnection) {
        do {
            let json = try PXCSystemTimeOEMPayload.now().encodedJSONData()
            let frame = PXCCmdBaseHead.encode(cmd: PXCProtocolConstants.cmdSyncTimeOEM, payload: json)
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
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            if let error = error {
                self.logOnce(key: "10922_rx", msg: "CAR_DATA RX err: \(error.localizedDescription)")
                self.stopAppStatusLoop()
                return
            }
            if let data = data, !data.isEmpty {
                self.carDataRxBuffer.append(data)
                let frames = PXCCmdBaseHead.popFrames(from: &self.carDataRxBuffer)
                for f in frames {
                    self.handleCarDataFrame(f, on: conn)
                }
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

    private func handleCarDataFrame(_ frame: PXCCmdBaseHeadFrame, on conn: NWConnection) {
        switch frame.cmd {
        case PXCProtocolConstants.cmdAppStatusAck:
            // กลืน ACK 0x20021 ไม่ตอบซ้ำ
            DispatchQueue.main.async {
                self.appStatusAckCount += 1
                let n = self.appStatusAckCount
                if n == 1 || n % 30 == 0 {
                    self.appendLog("CAR_DATA RX APPSTATUS_ACK (0x20021) #\(n) swallowed")
                }
            }
        case PXCProtocolConstants.cmdHUQueryTime, PXCProtocolConstants.cmdSyncTimeOEM:
            sendOEMTimeReply(on: conn)
        case PXCProtocolConstants.cmdCheckSNResult:
            sendCheckSNResultOnCarData()
        default:
            break
        }
    }

    // MARK: Port 10921 — Media Control

    private func acceptMediaControl(_ conn: NWConnection) {
        mediaCtrlConn?.cancel()
        mediaCtrlConn = conn
        conn.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            if case .ready = state {
                self.appendLog("10921 Media Control ready -> 1280x528 @20fps 3000kbps Baseline everyIDR")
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

    // MARK: Port 10920 — Media Stream (cmd114 poll -> [size i32 LE][Annex-B AU])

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
                self.updateStatus(title: "จอหยุดขอเฟรม", reason: "ไม่มี cmd114 เกิน 5 วิ (หยุด encode กัน -12903)", event: "poll stalled #\(self.sentCountInternal)")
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

    // MARK: VideoToolbox H.264 Encoder (1280x528 @20fps 3000kbps Baseline 3.1 everyIDR)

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
        timer.schedule(deadline: .now(), repeating: .milliseconds(50))
        timer.setEventHandler { [weak self] in
            self?.renderAndEncodeNextFrame()
        }
        timer.resume()
        renderTimer = timer
    }

    private func stopEncoderAndRenderLoop() {
        renderTimer?.cancel()
        renderTimer = nil

        stateLock.lock()
        let oldVT = vtSession
        vtSession = nil
        isEncodingActive = false
        stateLock.unlock()

        if let s = oldVT {
            VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(s)
        }
    }

    private func renderAndEncodeNextFrame() {
        stateLock.lock()
        guard isEncodingActive, let vt = vtSession else {
            stateLock.unlock()
            return
        }
        let idx = frameCounter
        frameCounter += 1
        stateLock.unlock()

        guard let buffer = makeBikeStatusPixelBuffer(frameIndex: idx) else { return }

        let forceIDR = (idx == 0 || idx % Int(targetFPS) == 0)
        let pts = CMTime(value: CMTimeValue(idx), timescale: targetFPS)
        let dur = CMTime(value: 1, timescale: targetFPS)
        let props: CFDictionary? = forceIDR
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary
            : nil

        let err = VTCompressionSessionEncodeFrame(
            vt,
            imageBuffer: buffer,
            presentationTimeStamp: pts,
            duration: dur,
            frameProperties: props,
            sourceFrameRefcon: UnsafeMutableRawPointer(bitPattern: idx),
            infoFlagsOut: nil
        )
        if err != noErr {
            logOnce(key: "vt_enc_\(err)", msg: "VT encode error (\(err)) at frame #\(idx) -> halting encoder")
            if err == kVTInvalidSessionErr || err == kVTVideoEncoderMalfunctionErr {
                stopEncoderAndRenderLoop()
            }
        }
    }

    private static let vtCallback: VTCompressionOutputCallback = {
        refcon, sourceFrameRefCon, status, _, sampleBuffer in
        guard let refcon = refcon else { return }
        let session = Unmanaged<PXCSession>.fromOpaque(refcon).takeUnretainedValue()
        let idx = sourceFrameRefCon.map { Int(bitPattern: $0) } ?? 0
        guard status == noErr, let sb = sampleBuffer, CMSampleBufferDataIsReady(sb) else {
            if status != noErr {
                session.logOnce(key: "vt_cb_\(status)", msg: "VT callback error (\(status)) at #\(idx)")
            }
            return
        }
        session.handleEncodedSampleBuffer(sb, frameIndex: idx)
    }

    private func handleEncodedSampleBuffer(_ sampleBuffer: CMSampleBuffer, frameIndex: Int) {
        let isKey = Self.isKeyFrame(sampleBuffer)
        var annexB = Data()
        var nalTypes: [UInt8] = []

        if isKey, let fmt = CMSampleBufferGetFormatDescription(sampleBuffer) {
            var count = 0
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                fmt, parameterSetIndex: 0, parameterSetPointerOut: nil,
                parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil
            )
            for i in 0..<count {
                var ptr: UnsafePointer<UInt8>?
                var size = 0
                if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    fmt, parameterSetIndex: i, parameterSetPointerOut: &ptr,
                    parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
                ) == noErr, let ptr = ptr, size > 0 {
                    let nal = Data(bytes: ptr, count: size)
                    annexB.append(Self.startCode)
                    annexB.append(nal)
                    nalTypes.append(nal[0] & 0x1F)
                }
            }
        }

        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var totalLen = 0
        var dataPtr: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(
            block, atOffset: 0, lengthAtOffsetOut: nil,
            totalLengthOut: &totalLen, dataPointerOut: &dataPtr
        ) == kCMBlockBufferNoErr, let base = dataPtr else { return }

        var offset = 0
        while offset + 4 <= totalLen {
            var beLen: UInt32 = 0
            memcpy(&beLen, base.advanced(by: offset), 4)
            let nalLen = Int(CFSwapInt32BigToHost(beLen))
            offset += 4
            guard nalLen > 0, offset + nalLen <= totalLen else { break }
            let start = base.advanced(by: offset)
            let nalType = UInt8(bitPattern: start.pointee) & 0x1F
            annexB.append(Self.startCode)
            annexB.append(UnsafeBufferPointer(
                start: UnsafeRawPointer(start).assumingMemoryBound(to: UInt8.self),
                count: nalLen
            ))
            nalTypes.append(nalType)
            offset += nalLen
        }

        guard !annexB.isEmpty else { return }
        frameQueue.enqueue(PXCEncodedAU(
            frameIndex: frameIndex, isKeyFrame: isKey, nalTypes: nalTypes, annexBData: annexB
        ))
    }

    private func makeBikeStatusPixelBuffer(frameIndex: Int) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        guard CVPixelBufferCreate(
            kCFAllocatorDefault, canvasWidth, canvasHeight,
            kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb
        ) == kCVReturnSuccess, let buffer = pb else { return nil }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }

        let bpr = CVPixelBufferGetBytesPerRow(buffer)
        let cs = CGColorSpaceCreateDeviceRGB()
        let bi = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: base, width: canvasWidth, height: canvasHeight,
            bitsPerComponent: 8, bytesPerRow: bpr, space: cs, bitmapInfo: bi
        ) else { return nil }

        if useColorBarsOverlay {
            let bars: [UIColor] = [.white, .yellow, .cyan, .green, .magenta, .red, .blue]
            let bw = CGFloat(canvasWidth) / CGFloat(bars.count)
            for (i, c) in bars.enumerated() {
                ctx.setFillColor(c.cgColor)
                ctx.fill(CGRect(x: CGFloat(i) * bw, y: 0, width: ceil(bw), height: CGFloat(canvasHeight)))
            }
        } else {
            ctx.setFillColor(UIColor.black.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight))
        }

        let card = CGRect(x: 90, y: 110, width: canvasWidth - 180, height: canvasHeight - 220)
        ctx.setFillColor(UIColor(white: 0.11, alpha: 0.90).cgColor)
        ctx.fill(card)

        UIGraphicsPushContext(ctx)
        ctx.translateBy(x: 0, y: CGFloat(canvasHeight))
        ctx.scaleBy(x: 1, y: -1)

        let title = "ZontesDash \(Bundle.main.zontesVersionDisplay)  •  FRAME #\(frameIndex)"
        let info = "STATUS: \(cachedStatusTitle)  |  1280x528 @20fps 3000kbps"
        let tAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.sarabun(size: 38, weight: .bold),
            .foregroundColor: UIColor.systemCyan
        ]
        let sAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.sarabun(size: 28, weight: .semibold),
            .foregroundColor: UIColor.white
        ]
        (title as NSString).draw(at: CGPoint(x: card.minX + 36, y: card.minY + 60), withAttributes: tAttrs)
        (info as NSString).draw(at: CGPoint(x: card.minX + 36, y: card.minY + 135), withAttributes: sAttrs)
        UIGraphicsPopContext()

        return buffer
    }

    // MARK: Teardown & Helpers

    private func teardownAll(reason: String) {
        stopAppStatusLoop()
        stopPollWatchdog()
        stopEncoderAndRenderLoop()

        carDataConn?.cancel(); carDataConn = nil
        mediaCtrlConn?.cancel(); mediaCtrlConn = nil
        streamConn?.cancel(); streamConn = nil

        ctrlListener?.cancel(); ctrlListener = nil
        mediaCtrlListener?.cancel(); mediaCtrlListener = nil
        streamListener?.cancel(); streamListener = nil

        carDataRxBuffer.removeAll(keepingCapacity: false)
        frameQueue.reset()

        DispatchQueue.main.async {
            self.isRunning = false
            self.isCarDataOpen = false
        }
        updateStatus(title: "หยุดเซสชันแล้ว", reason: reason, event: "stop()")
        appendLog("STOP (\(reason))")
    }

    private func updateStatus(title: String, reason: String, event: String) {
        cachedStatusTitle = title
        DispatchQueue.main.async {
            self.statusTitle = title
            self.statusReason = reason
            self.lastEvent = event
        }
    }

    private func logOnce(key: String, msg: String) {
        stateLock.lock()
        let dup = (lastDedupErr == key)
        if !dup { lastDedupErr = key }
        stateLock.unlock()
        if !dup { appendLog(msg) }
    }

    private func appendLog(_ text: String) {
        let stamped = "[\(Self.timeFmt.string(from: Date()))] \(text)"
        DispatchQueue.main.async {
            self.lines.insert(stamped, at: 0)
            if self.lines.count > 150 {
                self.lines.removeLast(self.lines.count - 150)
            }
        }
    }

    private static func isKeyFrame(_ sb: CMSampleBuffer) -> Bool {
        guard let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]],
              let first = arr.first else { return true }
        return !((first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false)
    }
}
// === END OF FILE: PXCSession.swift (~575 lines) ===
