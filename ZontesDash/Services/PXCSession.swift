//
//  PXCSession.swift
//  ZontesDash — PXC Media & CAR_DATA Session (Zontes 368G ETC 2026, channel=21334)
//  เพิ่ม:
//    - CAR_DATA (0x20000) opened -> delay 130ms -> ส่ง APPSTATUS (0x20020) ซ้ำทุก 1 วินาที
//    - รับ ACK (0x20021) -> กลืนเงียบไม่ตอบซ้ำ
//    - ส่ง CHECK_SN_RESULT (0x201C0) บน CAR_DATA เท่านั้น (ไม่ส่งบน CAR_CTRL)
//

import Foundation
import Network
import CoreVideo
import AVFoundation
import SwiftUI

// MARK: - Protocol Identity & Command IDs (Zontes 368 / channel=21334)

enum PXCIdentity {
    public static let packageName = "com.cfmoto.cfmotointernational"
    public static let zontes368Channel: Int = 21334
}

enum PXCCommandID {
    public static let carDataChannel: UInt32 = 0x20000
    public static let appStatus: UInt32      = 0x20020
    public static let appStatusAck: UInt32   = 0x20021
    public static let checkSNResult: UInt32  = 0x201C0
}

// MARK: - APPSTATUS JSON Payload (cmd = 0x20020)

struct PXCAppStatusPayload: Codable, Equatable {
    public let displayRotation: Int
    public let width: Int
    public let height: Int
    public let enableAccessibility: Bool
    public let enableAOAHid: Bool
    public let mode: Int

    /// ค่ามาตรฐานตรงตาม RideScreen AA สำหรับ Zontes 368 (channel=21334)
    public static let zontes368Default = PXCAppStatusPayload(
        displayRotation: 0,
        width: 390,
        height: 844,
        enableAccessibility: false,
        enableAOAHid: true,
        mode: 2
    )

    public func encodedJSONData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

// MARK: - CmdBaseHead Framing (รองรับเสียบ encoder เดิมของแอปได้ทันที)

struct PXCCmdBaseHeadCodec {
    /// โครงสร้างเริ่มต้น: [cmd: UInt32 LE][payloadLen: UInt32 LE][payload]
    /// หากในแอปของคุณ CmdBaseHead มีฟิลด์หัวเพิ่ม (เช่น magic/seq/flags) ให้แทนที่ closure นี้ใน PXCSession.cmdBaseHeadEncoder
    public static func defaultEncode(cmd: UInt32, payload: Data) -> Data {
        var frame = Data(capacity: 8 + payload.count)
        var cmdLE = cmd.littleEndian
        var lenLE = UInt32(payload.count).littleEndian
        withUnsafeBytes(of: &cmdLE) { frame.append(contentsOf: $0) }
        withUnsafeBytes(of: &lenLE) { frame.append(contentsOf: $0) }
        frame.append(payload)
        return frame
    }
}

// MARK: - Bluetooth Gate Status

struct PXCBluetoothGateStatus: Equatable {
    public var isClassicBTConnected: Bool = false
    public var classicBTDeviceName: String? = nil
    public var isBLEConnected: Bool = false
    public var bleDeviceName: String? = nil

    public var isAnyBluetoothConnected: Bool {
        isClassicBTConnected || isBLEConnected
    }

    public var summaryTH: String {
        if isClassicBTConnected && isBLEConnected {
            return "BT Classic (\(classicBTDeviceName ?? "รถ")) + BLE พร้อม"
        } else if isClassicBTConnected {
            return "BT Classic เชื่อมแล้ว (\(classicBTDeviceName ?? "รถ"))"
        } else if isBLEConnected {
            return "BLE เชื่อมแล้ว (\(bleDeviceName ?? "รถ"))"
        } else {
            return "ยังไม่เชื่อม Bluetooth (แนะนำเชื่อมก่อนส่งภาพ)"
        }
    }
}

// MARK: - Canvas Sizing Strategy

enum PXCCanvasSizingStrategy: String, CaseIterable {
    case fixed1280x528
    case floorMultiple16
    case exactRequested

    public func resolve(requestedWidth: Int, requestedHeight: Int) -> (width: Int, height: Int) {
        switch self {
        case .fixed1280x528:
            return (1280, 528)
        case .floorMultiple16:
            return (max(16, (requestedWidth / 16) * 16), max(16, (requestedHeight / 16) * 16))
        case .exactRequested:
            return (max(16, (requestedWidth / 2) * 2), max(16, (requestedHeight / 2) * 2))
        }
    }
}

// MARK: - Thread-Safe IDR-Protected Frame Queue

final class PXCProtectedFrameQueue {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var pendingAU: H264AccessUnit?
    private var lastKeyFrameAU: H264AccessUnit?
    private var droppedP: Int = 0
    private var droppedIDR: Int = 0

    public init() {}

    public func enqueue(_ au: H264AccessUnit) {
        lock.lock()
        let wasEmpty = (pendingAU == nil)
        if au.isKeyFrame {
            lastKeyFrameAU = au
            if let old = pendingAU {
                if old.isKeyFrame { droppedIDR += 1 } else { droppedP += 1 }
            }
            pendingAU = au
        } else {
            if let old = pendingAU, old.isKeyFrame {
                droppedP += 1
            } else {
                if pendingAU != nil { droppedP += 1 }
                pendingAU = au
            }
        }
        lock.unlock()
        if wasEmpty { semaphore.signal() }
    }

    public func dequeueForPoll(waitTimeout: TimeInterval = 0.25) -> (au: H264AccessUnit, isFallback: Bool)? {
        if let fresh = takePending() { return (fresh, false) }
        _ = semaphore.wait(timeout: .now() + waitTimeout)
        if let fresh = takePending() { return (fresh, false) }
        lock.lock()
        let fb = lastKeyFrameAU
        lock.unlock()
        return fb.map { ($0, true) }
    }

    public func reset() {
        lock.lock()
        pendingAU = nil
        lastKeyFrameAU = nil
        droppedP = 0
        droppedIDR = 0
        lock.unlock()
    }

    public func stats() -> (droppedP: Int, droppedIDR: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (droppedP, droppedIDR)
    }

    private func takePending() -> H264AccessUnit? {
        lock.lock()
        defer { lock.unlock() }
        let item = pendingAU
        pendingAU = nil
        return item
    }
}

// MARK: - PXCSession

final class PXCSession: ObservableObject {
    @Published public var clientPackageName: String = PXCIdentity.packageName
    @Published public var channelID: Int = PXCIdentity.zontes368Channel

    // สเปกภาพ: Baseline 3.1, 1280x528, 20fps, 3000kbps, everyIDR
    @Published public var sizingStrategy: PXCCanvasSizingStrategy = .fixed1280x528
    @Published public var targetFPS: Int32 = 20
    @Published public var bitrateBps: Int = 3_000_000
    @Published public var spsPpsMode: H264SPSPPSMode = .everyIDR
    @Published public var stripSEI: Bool = false
    @Published public var audMode: H264AUDMode = .none
    @Published public var normalizeNALRefIDC3: Bool = false
    @Published public var tagVUIBT709: Bool = false
    @Published public var useColorBarsTestPattern: Bool = true
    @Published public var enableH264Dump: Bool = false

    // สถานะ CAR_DATA (0x20000) & APPSTATUS (0x20020 / 0x20021)
    @Published public private(set) var isCarDataOpen: Bool = false
    @Published public private(set) var appStatusSentCount: Int = 0
    @Published public private(set) var appStatusAckCount: Int = 0
    @Published public private(set) var checkSNResultSentOnCarData: Bool = false
    @Published public private(set) var shouldRenderFrames: Bool = false
    @Published public private(set) var bluetoothGate = PXCBluetoothGateStatus()

    /// ปรับ payload ของ APPSTATUS ได้หากต้องการทดสอบขนาด/โหมดอื่น
    public var appStatusPayload: PXCAppStatusPayload = .zontes368Default

    /// ผูกฟังก์ชันประกอบ CmdBaseHead ของแอปคุณ (หากไม่กำหนดจะใช้ PXCCmdBaseHeadCodec.defaultEncode)
    public var cmdBaseHeadEncoder: ((_ cmd: UInt32, _ payload: Data) -> Data) = PXCCmdBaseHeadCodec.defaultEncode

    /// ช่องส่งไบต์ลงสาย CAR_DATA (0x20000) — ผูกได้ทั้งผ่าน closure นี้ หรือผ่าน attachCarDataConnection(_:)
    public var onSendCarDataFrame: ((Data) -> Void)?

    public var onCanvasNegotiated: ((Int, Int) -> Void)?
    public var onStreamStateChanged: ((_ isStreaming: Bool, _ framesSent: Int) -> Void)?
    public var onRenderLoopControl: ((Bool) -> Void)?
    public var onLog: ((String) -> Void)?

    public let encoder: H264StreamEncoder
    private let frameQueue = PXCProtectedFrameQueue()
    private let mediaQueue = DispatchQueue(label: "com.zontesdash.pxc.media", qos: .userInteractive)
    private let stateLock = NSLock()

    private var streamListener: NWListener?
    private var activeConnection: NWConnection?
    private var carDataConnection: NWConnection?
    private var pollWatchdog: DispatchSourceTimer?
    private var appStatusTimer: DispatchSourceTimer?

    private var negotiatedWidth: Int = 1280
    private var negotiatedHeight: Int = 528
    private var sentPollCount: Int = 0
    private var testFrameCounter: Int = 0
    private var lastPollTime: CFAbsoluteTime = 0
    private var isAcceptingFrames: Bool = false
    private var lastDeduplicatedErrorKey: String? = nil

    public init() {
        self.encoder = H264StreamEncoder()
        self.encoder.onDiagnosticLog = { [weak self] msg in self?.log(msg) }
        self.encoder.onEncodedAU = { [weak self] au in self?.frameQueue.enqueue(au) }
        self.encoder.onFatalError = { [weak self] status in
            self?.haltRenderingAndEncoding(reason: "encoder fatal status=\(status)")
        }
        refreshClassicBluetoothStatus()
    }

    deinit {
        stopMediaStream()
    }

    public func resolvedPackageName() -> String {
        let trimmed = clientPackageName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? PXCIdentity.packageName : trimmed
    }

    // MARK: - 1) CAR_DATA (0x20000) Lifecycle, APPSTATUS (0x20020) Loop, ACK (0x20021) & CHECK_SN_RESULT (0x201C0)

    /// เรียกทันทีเมื่อสาย CAR_DATA (0x20000) เปิดสำเร็จ
    /// - หากมี NWConnection ของสาย CAR_DATA ให้ส่งเข้ามา หรือส่ง nil แล้วผูก onSendCarDataFrame แทน
    public func handleCarDataOpened(connection: NWConnection? = nil) {
        mediaQueue.async { [weak self] in
            guard let self = self else { return }
            self.carDataConnection = connection
            self.stopAppStatusLoop()

            DispatchQueue.main.async {
                self.isCarDataOpen = true
                self.appStatusSentCount = 0
                self.appStatusAckCount = 0
                self.checkSNResultSentOnCarData = false
            }

            self.log("CAR_DATA (0x20000) opened [ch=\(self.channelID)] -> scheduling APPSTATUS (0x20020) in 130ms, then every 1.0s")
            self.startAppStatusLoop(initialDelayMs: 130, intervalSec: 1.0)
        }
    }

    /// เรียกเมื่อสาย CAR_DATA (0x20000) ปิดหรือหลุด
    public func handleCarDataClosed(reason: String = "closed") {
        mediaQueue.async { [weak self] in
            guard let self = self else { return }
            self.stopAppStatusLoop()
            self.carDataConnection = nil
            DispatchQueue.main.async {
                self.isCarDataOpen = false
            }
            self.log("CAR_DATA (0x20000) closed (\(reason)) -> stopped APPSTATUS loop")
        }
    }

    /// เรียกเมื่อได้รับเฟรมบนสาย CAR_DATA — กลืน ACK 0x20021 โดยไม่ตอบซ้ำ
    /// - Returns: true หาก PXCSession จัดการเฟรมนี้แล้ว (เช่น 0x20021), false เพื่อให้ caller จัดการต่อ
    @discardableResult
    public func handleIncomingCarDataCommand(cmd: UInt32, payload: Data) -> Bool {
        if cmd == PXCCommandID.appStatusAck {
            // จอตอบ ACK 0x20021: กลืนเงียบ ห้ามตอบซ้ำ
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.appStatusAckCount += 1
                let count = self.appStatusAckCount
                if count == 1 || count % 30 == 0 {
                    self.log("CAR_DATA RX APPSTATUS_ACK (0x20021) #\(count) swallowed (\(payload.count)B)")
                }
            }
            return true
        }
        return false
    }

    /// ส่ง CHECK_SN_RESULT (0x201C0) บนสาย CAR_DATA เท่านั้น (ห้ามส่งบน CAR_CTRL)
    public func sendCheckSNResultOnCarData(payload: Data) {
        mediaQueue.async { [weak self] in
            guard let self = self else { return }
            let frame = self.cmdBaseHeadEncoder(PXCCommandID.checkSNResult, payload)
            self.sendRawOnCarData(frame, label: "CHECK_SN_RESULT (0x201C0)")
            DispatchQueue.main.async {
                self.checkSNResultSentOnCarData = true
            }
        }
    }

    private func startAppStatusLoop(initialDelayMs: Int, intervalSec: Double) {
        stopAppStatusLoop()
        let timer = DispatchSource.makeTimerSource(queue: mediaQueue)
        timer.schedule(
            deadline: .now() + .milliseconds(initialDelayMs),
            repeating: intervalSec,
            leeway: .milliseconds(20)
        )
        timer.setEventHandler { [weak self] in
            self?.sendAppStatusTick()
        }
        timer.resume()
        self.appStatusTimer = timer
    }

    private func stopAppStatusLoop() {
        appStatusTimer?.cancel()
        appStatusTimer = nil
    }

    private func sendAppStatusTick() {
        do {
            let jsonData = try appStatusPayload.encodedJSONData()
            let frame = cmdBaseHeadEncoder(PXCCommandID.appStatus, jsonData)
            sendRawOnCarData(frame, label: "APPSTATUS (0x20020)")

            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.appStatusSentCount += 1
                let n = self.appStatusSentCount
                if n == 1 || n % 30 == 0 {
                    self.log("CAR_DATA TX APPSTATUS (0x20020) #\(n) json=\(jsonData.count)B frame=\(frame.count)B")
                }
            }
        } catch {
            logOnce(key: "appstatus_enc", message: "APPSTATUS JSON encode failed: \(error.localizedDescription)")
        }
    }

    private func sendRawOnCarData(_ frame: Data, label: String) {
        if let conn = carDataConnection {
            conn.send(content: frame, completion: .contentProcessed { [weak self] err in
                if let err = err {
                    self?.logOnce(key: "cardata_tx_err", message: "CAR_DATA TX \(label) failed: \(err.localizedDescription)")
                }
            })
        } else if let sender = onSendCarDataFrame {
            sender(frame)
        } else {
            logOnce(key: "cardata_no_transport", message: "CAR_DATA WARN: \(label) queued but no CAR_DATA transport attached")
        }
    }

    // MARK: - 2) Bluetooth Gate Hooks

    public func updateBLEConnection(connected: Bool, deviceName: String? = nil) {
        DispatchQueue.main.async { [weak self] in
            self?.bluetoothGate.isBLEConnected = connected
            self?.bluetoothGate.bleDeviceName = connected ? deviceName : nil
        }
    }

    public func refreshClassicBluetoothStatus() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        let btPort = outputs.first {
            $0.portType == .bluetoothHFP || $0.portType == .bluetoothA2DP || $0.portType == .bluetoothLE
        }
        DispatchQueue.main.async { [weak self] in
            self?.bluetoothGate.isClassicBTConnected = (btPort != nil)
            self?.bluetoothGate.classicBTDeviceName = btPort?.portName
        }
    }

    // MARK: - 3) Media Control 10921 & Heartbeat Hooks

    public func handleConfigCapture(requestedWidth: Int, requestedHeight: Int) -> (canvasWidth: Int, canvasHeight: Int) {
        refreshClassicBluetoothStatus()
        let resolved = sizingStrategy.resolve(requestedWidth: requestedWidth, requestedHeight: requestedHeight)
        negotiatedWidth = resolved.width
        negotiatedHeight = resolved.height
        testFrameCounter = 0

        resetErrorDeduplication()
        log("APP \(Bundle.main.zontesVersionDisplay) | pkg=\(resolvedPackageName()) | ch=\(channelID) | BT: \(bluetoothGate.summaryTH)")
        log("10921 cmd16 req=\(requestedWidth)x\(requestedHeight) -> cmd17 canvas=\(resolved.width)x\(resolved.height) @\(targetFPS)fps \(bitrateBps/1000)kbps")

        let cfg = H264StreamConfig(
            width: Int32(resolved.width),
            height: Int32(resolved.height),
            fps: targetFPS,
            bitrateBps: bitrateBps,
            keyframeIntervalFrames: Int(targetFPS),
            stripSEI: stripSEI,
            spsPpsMode: spsPpsMode,
            audMode: audMode,
            tagVUIBT709: tagVUIBT709,
            normalizeNALRefIDC3: normalizeNALRefIDC3,
            enableFileDump: enableH264Dump
        )

        frameQueue.reset()
        do {
            try encoder.reconfigureAndStart(cfg)
            setRenderActive(true)
        } catch {
            setRenderActive(false)
            logOnce(key: "enc_start", message: "ENC start failed: \(error.localizedDescription)")
        }

        onCanvasNegotiated?(resolved.width, resolved.height)
        return resolved
    }

    public func handleHeartbeatDisconnected(reason: String = "heartbeat socket not connected") {
        logOnce(key: "hb_disc", message: "Control/Heartbeat lost (\(reason)) -> stopping render/encode, APPSTATUS & 10920")
        mediaQueue.async { [weak self] in
            self?.stopAppStatusLoop()
            self?.carDataConnection = nil
            DispatchQueue.main.async { self?.isCarDataOpen = false }
            self?.teardownActiveConnectionAndEncoder(keepListener: true)
        }
    }

    public func pushVideoFrame(_ pixelBuffer: CVPixelBuffer) {
        stateLock.lock()
        let allowed = isAcceptingFrames
        stateLock.unlock()
        guard allowed, encoder.isEncodingActive else { return }

        if useColorBarsTestPattern {
            testFrameCounter += 1
            if let testBuf = H264TestPatternGenerator.makeColorBarsPixelBuffer(
                width: negotiatedWidth,
                height: negotiatedHeight,
                frameIndex: testFrameCounter
            ) {
                encoder.encode(pixelBuffer: testBuf)
                return
            }
        }
        encoder.encode(pixelBuffer: pixelBuffer)
    }

    // MARK: - 4) Media Stream Listener (Port 10920)

    public func startMediaStreamListener(port: UInt16 = 10920) throws {
        stopMediaStream()
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw NSError(domain: "PXCSession", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid port \(port)"])
        }

        let params = NWParameters.tcp
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
            tcp.enableKeepalive = true
        }

        let listener = try NWListener(using: params, on: nwPort)
        listener.stateUpdateHandler = { [weak self] st in self?.log("10920 listener: \(st)") }
        listener.newConnectionHandler = { [weak self] conn in self?.acceptConnection(conn) }
        listener.start(queue: mediaQueue)
        self.streamListener = listener
    }

    public func stopMediaStream() {
        setRenderActive(false)
        mediaQueue.async { [weak self] in
            guard let self = self else { return }
            self.stopAppStatusLoop()
            self.carDataConnection = nil
            DispatchQueue.main.async { self.isCarDataOpen = false }
            self.stopPollWatchdog()
            self.activeConnection?.cancel()
            self.activeConnection = nil
            self.streamListener?.cancel()
            self.streamListener = nil
            self.encoder.stop()
            self.frameQueue.reset()
            self.notifyStreamState(isStreaming: false, framesSent: self.sentPollCount)
        }
    }

    private func haltRenderingAndEncoding(reason: String) {
        logOnce(key: "halt_\(reason)", message: "Halting render/encode: \(reason)")
        setRenderActive(false)
        encoder.stop()
        frameQueue.reset()
    }

    private func teardownActiveConnectionAndEncoder(keepListener: Bool) {
        stopPollWatchdog()
        setRenderActive(false)
        activeConnection?.cancel()
        activeConnection = nil
        if !keepListener {
            streamListener?.cancel()
            streamListener = nil
        }
        encoder.stop()
        frameQueue.reset()
        notifyStreamState(isStreaming: false, framesSent: sentPollCount)
    }

    private func acceptConnection(_ connection: NWConnection) {
        stopPollWatchdog()
        activeConnection?.cancel()
        activeConnection = connection
        sentPollCount = 0
        lastPollTime = CFAbsoluteTimeGetCurrent()
        resetErrorDeduplication()

        connection.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            self.log("10920 conn: \(state)")
            switch state {
            case .ready:
                if !self.encoder.isEncodingActive { try? self.encoder.start() }
                self.setRenderActive(true)
                self.startPollWatchdog()
                self.notifyStreamState(isStreaming: true, framesSent: 0)
                self.readNextPoll(on: connection)
            case .failed(let err):
                let st = self.frameQueue.stats()
                self.logOnce(key: "10920_fail", message: "10920 failed at #\(self.sentPollCount) (dropP=\(st.droppedP), dropIDR=\(st.droppedIDR)): \(err)")
                self.teardownActiveConnectionAndEncoder(keepListener: true)
            case .cancelled:
                self.stopPollWatchdog()
                self.setRenderActive(false)
                self.encoder.stop()
                self.notifyStreamState(isStreaming: false, framesSent: self.sentPollCount)
            default:
                break
            }
        }
        connection.start(queue: mediaQueue)
    }

    private func readNextPoll(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 512) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            if let error = error {
                self.logOnce(key: "10920_recv", message: "10920 recv err at #\(self.sentPollCount): \(error.localizedDescription)")
                self.teardownActiveConnectionAndEncoder(keepListener: true)
                return
            }
            if isComplete && (data == nil || data?.isEmpty == true) {
                self.logOnce(key: "10920_eof", message: "10920 EOF at #\(self.sentPollCount) -> stopping render/encode")
                self.teardownActiveConnectionAndEncoder(keepListener: true)
                return
            }

            let now = CFAbsoluteTimeGetCurrent()
            let gapMs = Int((now - self.lastPollTime) * 1000.0)
            self.lastPollTime = now

            guard let item = self.frameQueue.dequeueForPoll(waitTimeout: 0.25) else {
                self.logOnce(key: "10920_empty", message: "10920 WARN: queue empty at poll #\(self.sentPollCount + 1)")
                self.readNextPoll(on: connection)
                return
            }

            let packet = item.au.buildPXC10920Packet()
            self.sentPollCount += 1
            let n = self.sentPollCount

            if item.au.isKeyFrame || n <= 3 || n % 20 == 0 {
                let fb = item.isFallback ? " [FB]" : ""
                self.log("10920 TX #\(n) encIdx=\(item.au.frameIndex) NAL=\(item.au.nalTypes) size=\(item.au.annexBData.count)B gap=\(gapMs)ms\(fb)")
            }

            connection.send(content: packet, completion: .contentProcessed { [weak self] sendErr in
                guard let self = self else { return }
                if let sendErr = sendErr {
                    self.logOnce(key: "10920_send", message: "10920 send err at #\(n): \(sendErr.localizedDescription)")
                    self.teardownActiveConnectionAndEncoder(keepListener: true)
                    return
                }
                if n % 20 == 0 { self.notifyStreamState(isStreaming: true, framesSent: n) }
                self.readNextPoll(on: connection)
            })
        }
    }

    private func startPollWatchdog() {
        stopPollWatchdog()
        let timer = DispatchSource.makeTimerSource(queue: mediaQueue)
        timer.schedule(deadline: .now() + 1.0, repeating: 1.0)
        timer.setEventHandler { [weak self] in
            guard let self = self else { return }
            let elapsed = CFAbsoluteTimeGetCurrent() - self.lastPollTime
            if elapsed >= 5.0 && self.sentPollCount > 0 {
                self.logOnce(key: "poll_stall", message: "10920 poll stalled \(Int(elapsed))s at #\(self.sentPollCount) -> pausing render/encode")
                self.setRenderActive(false)
                self.encoder.stop()
                self.stopPollWatchdog()
            }
        }
        timer.resume()
        self.pollWatchdog = timer
    }

    private func stopPollWatchdog() {
        pollWatchdog?.cancel()
        pollWatchdog = nil
    }

    private func setRenderActive(_ active: Bool) {
        stateLock.lock()
        let changed = (isAcceptingFrames != active)
        isAcceptingFrames = active
        stateLock.unlock()
        if changed {
            DispatchQueue.main.async { [weak self] in
                self?.shouldRenderFrames = active
                self?.onRenderLoopControl?(active)
            }
        }
    }

    private func notifyStreamState(isStreaming: Bool, framesSent: Int) {
        DispatchQueue.main.async { [weak self] in
            self?.onStreamStateChanged?(isStreaming, framesSent)
        }
    }

    private func resetErrorDeduplication() {
        stateLock.lock()
        lastDeduplicatedErrorKey = nil
        stateLock.unlock()
    }

    private func logOnce(key: String, message: String) {
        stateLock.lock()
        let isSame = (lastDeduplicatedErrorKey == key)
        if !isSame { lastDeduplicatedErrorKey = key }
        stateLock.unlock()
        if !isSame { log(message) }
    }

    private func log(_ msg: String) {
        onLog?("[PXC] \(msg)")
    }
}

// MARK: - Screen Explorer Debug Panel (ฟอนต์ Sarabun + ป้ายเวอร์ชันจาก Bundle + สถานะ APPSTATUS)

struct PXCScreenExplorerDebugPanel: View {
    @ObservedObject var session: PXCSession

    public init(session: PXCSession) {
        self.session = session
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("PXC Screen Explorer")
                    .font(.sarabun(16, weight: .bold))
                Circle()
                    .fill(session.shouldRenderFrames ? Color.green : Color.gray)
                    .frame(width: 8, height: 8)
                Spacer()
                AppVersionBadge()
            }

            // สถานะ CAR_DATA (0x20000) + APPSTATUS (0x20020 / 0x20021) + CHECK_SN_RESULT (0x201C0)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("CAR_DATA (0x20000) • ch=\(session.channelID)")
                        .font(.sarabun(13, weight: .semibold))
                        .foregroundColor(.white)
                    Spacer()
                    Text(session.isCarDataOpen ? "เปิดแล้ว" : "รอเปิด")
                        .font(.sarabun(12, weight: .bold))
                        .foregroundColor(session.isCarDataOpen ? .green : .orange)
                }
                Text("APPSTATUS 0x20020 TX: \(session.appStatusSentCount)  •  ACK 0x20021: \(session.appStatusAckCount)  •  CHECK_SN 0x201C0: \(session.checkSNResultSentOnCarData ? "ส่งแล้ว" : "รอส่ง")")
                    .font(.sarabun(12, weight: .regular))
                    .foregroundColor(.secondary)
            }
            .padding(8)
            .background(Color.white.opacity(0.06))
            .cornerRadius(8)

            Text("pkg: \(session.resolvedPackageName())")
                .font(.sarabun(12, weight: .regular))
                .foregroundColor(.secondary)

            HStack(spacing: 8) {
                Image(systemName: session.bluetoothGate.isAnyBluetoothConnected ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundColor(session.bluetoothGate.isAnyBluetoothConnected ? .green : .orange)
                Text(session.bluetoothGate.summaryTH)
                    .font(.sarabun(13, weight: .medium))
                Spacer()
                Button("เช็ก BT") { session.refreshClassicBluetoothStatus() }
                    .font(.sarabun(12, weight: .semibold))
                    .buttonStyle(.bordered)
            }
            .padding(8)
            .background((session.bluetoothGate.isAnyBluetoothConnected ? Color.green : Color.orange).opacity(0.12))
            .cornerRadius(8)

            Picker("Canvas", selection: $session.sizingStrategy) {
                Text("1280×528").tag(PXCCanvasSizingStrategy.fixed1280x528)
                Text("1088×448").tag(PXCCanvasSizingStrategy.floorMultiple16)
                Text("1092×456").tag(PXCCanvasSizingStrategy.exactRequested)
            }
            .pickerStyle(.segmented)

            Toggle("ส่งภาพแถบสี Test Pattern", isOn: $session.useColorBarsTestPattern)
                .font(.sarabun(14, weight: .regular))

            Toggle("แปลงหัว NAL 27/28/25 → 67/68/65 (ref_idc=3)", isOn: $session.normalizeNALRefIDC3)
                .font(.sarabun(14, weight: .regular))

            Toggle("แนบ VUI สี BT.709 ใน SPS", isOn: $session.tagVUIBT709)
                .font(.sarabun(14, weight: .regular))
        }
        .padding(14)
        .background(Color(red: 0.11, green: 0.11, blue: 0.12))
        .cornerRadius(16)
    }
}
