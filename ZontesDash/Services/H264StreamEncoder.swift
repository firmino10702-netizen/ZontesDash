//
//  H264StreamEncoder.swift
//  ZontesDash — VideoToolbox H.264 Annex-B Encoder for PXC (Zontes 368G ETC 2026)
//  รองรับ: คุมขนาด IDR < 16KB, กัน error -12903 (kVTInvalidSessionErr) ไม่ log ซ้ำรัว,
//         Pixel Check, ColorBars Test Pattern และอ่านเลขเวอร์ชันจาก Bundle.main อัตโนมัติ
//

import Foundation
import VideoToolbox
import CoreMedia
import CoreVideo
import CoreGraphics
import UIKit

// MARK: - Bundle Version Helper (อ่านจาก Info.plist อัตโนมัติ ห้ามเขียนเลขตายตัว)

public extension Bundle {
    var zontesShortVersion: String {
        infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0"
    }

    var zontesBuildNumber: String {
        infoDictionary?["CFBundleVersion"] as? String ?? "0"
    }

    var zontesVersionDisplay: String {
        "v\(zontesShortVersion) (\(zontesBuildNumber))"
    }
}

// MARK: - Encoder Modes & Config

public enum H264AUDMode: String, CaseIterable {
    case none              // ไม่ใส่ AUD (OpenCfMoto default)
    case universal09F0     // 00 00 00 01 09 F0
    case picTypeSpecific   // IDR -> 09 10, P-frame -> 09 30
    case fixed0910         // 00 00 00 01 09 10
}

public enum H264SPSPPSMode: String, CaseIterable {
    case firstFrameOnly    // ส่ง SPS+PPS เฉพาะ IDR แรก เพื่อกันดีโคดเดอร์จอบางรุ่นค้างเมื่อเจอ SPS+PPS ซ้ำที่เฟรม 31
    case everyIDR          // แปะ SPS+PPS หน้าทุก IDR
}

public struct H264StreamConfig: Equatable {
    public var width: Int32
    public var height: Int32
    public var fps: Int32
    public var bitrateBps: Int
    public var quality: Float
    public var keyframeIntervalFrames: Int
    public var stripSEI: Bool
    public var audMode: H264AUDMode
    public var spsPpsMode: H264SPSPPSMode
    public var maxWarningAUBytes: Int
    public var enableFileDump: Bool

    public init(
        width: Int32 = 1088,
        height: Int32 = 448,
        fps: Int32 = 30,
        bitrateBps: Int = 1_000_000,       // 1.0 Mbps เพื่อคุม IDR ให้อยู่ราว 8-14KB
        quality: Float = 0.55,
        keyframeIntervalFrames: Int = 30,
        stripSEI: Bool = true,
        audMode: H264AUDMode = .none,
        spsPpsMode: H264SPSPPSMode = .firstFrameOnly,
        maxWarningAUBytes: Int = 16_384,
        enableFileDump: Bool = false
    ) {
        self.width = width
        self.height = height
        self.fps = fps
        self.bitrateBps = bitrateBps
        self.quality = quality
        self.keyframeIntervalFrames = keyframeIntervalFrames
        self.stripSEI = stripSEI
        self.audMode = audMode
        self.spsPpsMode = spsPpsMode
        self.maxWarningAUBytes = maxWarningAUBytes
        self.enableFileDump = enableFileDump
    }
}

// MARK: - Encoded Access Unit

public struct H264AccessUnit {
    public let frameIndex: Int
    public let isKeyFrame: Bool
    public let nalTypes: [UInt8]
    public let annexBData: Data
    public let timestamp: CFAbsoluteTime

    /// แพ็กเป็นก้อนเดียว [size i32 LE][Annex-B AU] สำหรับตอบ cmd114 บนพอร์ต 10920
    public func buildPXC10920Packet() -> Data {
        var packet = Data(capacity: 4 + annexBData.count)
        var sizeLE = Int32(annexBData.count).littleEndian
        withUnsafeBytes(of: &sizeLE) { packet.append(contentsOf: $0) }
        packet.append(annexBData)
        return packet
    }
}

// MARK: - Built-in Color Bars Test Pattern

public enum H264TestPatternGenerator {
    public static func makeColorBarsPixelBuffer(width: Int, height: Int, frameIndex: Int) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        guard CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBuffer
        ) == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        guard let ctx = CGContext(
            data: base,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else { return nil }

        let bars: [UIColor] = [.white, .yellow, .cyan, .green, .magenta, .red, .blue]
        let barW = CGFloat(width) / CGFloat(bars.count)
        for (i, color) in bars.enumerated() {
            ctx.setFillColor(color.cgColor)
            ctx.fill(CGRect(x: CGFloat(i) * barW, y: 0, width: ceil(barW), height: CGFloat(height)))
        }

        let box = CGRect(
            x: CGFloat(width) * 0.20,
            y: CGFloat(height) * 0.28,
            width: CGFloat(width) * 0.60,
            height: CGFloat(height) * 0.44
        )
        ctx.setFillColor(UIColor.black.withAlphaComponent(0.84).cgColor)
        ctx.fill(box)

        UIGraphicsPushContext(ctx)
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)

        let title = "ZONTES TEST \(Bundle.main.zontesVersionDisplay)"
        let sub = "FRAME #\(frameIndex)  •  \(width)x\(height)"
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedSystemFont(ofSize: 34, weight: .bold),
            .foregroundColor: UIColor.systemYellow
        ]
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedSystemFont(ofSize: 28, weight: .semibold),
            .foregroundColor: UIColor.white
        ]
        (title as NSString).draw(at: CGPoint(x: box.minX + 26, y: box.minY + 34), withAttributes: titleAttrs)
        (sub as NSString).draw(at: CGPoint(x: box.minX + 26, y: box.minY + 94), withAttributes: subAttrs)
        UIGraphicsPopContext()

        return buffer
    }
}

// MARK: - H264StreamEncoder

public final class H264StreamEncoder {
    public private(set) var config: H264StreamConfig
    public var onEncodedAU: ((H264AccessUnit) -> Void)?
    public var onDiagnosticLog: ((String) -> Void)?
    /// แจ้ง PXCSession เมื่อเกิด error ร้ายแรง (เช่น -12903 kVTInvalidSessionErr) เพื่อหยุดลูป render ทันที
    public var onFatalError: ((OSStatus) -> Void)?

    private var session: VTCompressionSession?
    private let stateLock = NSLock()
    private var isRunning: Bool = false
    private var frameCounter: Int = 0
    private var sentParameterSetsOnce: Bool = false
    private var checkedFirstPixelBuffer: Bool = false
    private var dumpHandle: FileHandle?

    // กัน log error ซ้ำรัว
    private var lastLoggedErrorStatus: OSStatus? = nil
    private var suppressedErrorCount: Int = 0
    private var lastSizeWarnTime: CFAbsoluteTime = 0

    private static let startCode = Data([0x00, 0x00, 0x00, 0x01])
    private static let aud09F0 = Data([0x00, 0x00, 0x00, 0x01, 0x09, 0xF0])
    private static let aud0910 = Data([0x00, 0x00, 0x00, 0x01, 0x09, 0x10])
    private static let aud0930 = Data([0x00, 0x00, 0x00, 0x01, 0x09, 0x30])

    public var isEncodingActive: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return isRunning && session != nil
    }

    public init(config: H264StreamConfig = H264StreamConfig()) {
        self.config = config
    }

    deinit {
        stop()
    }

    public func reconfigureAndStart(_ newConfig: H264StreamConfig) throws {
        stop()
        self.config = newConfig
        try start()
    }

    public func start() throws {
        stop()

        var newSession: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: config.width,
            height: config.height,
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: Self.outputCallback,
            refcon: UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque()),
            compressionSessionOut: &newSession
        )

        guard status == noErr, let vt = newSession else {
            throw NSError(domain: "H264StreamEncoder", code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "VTCompressionSessionCreate failed (\(status))"
            ])
        }

        // ตั้งค่า Baseline 3.1 + คุมขนาด IDR ไม่ให้พุ่งเกิน 16KB
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Baseline_3_1)
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_H264EntropyMode, value: kVTH264EntropyMode_CAVLC)
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: NSNumber(value: 1))
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: config.fps))
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: config.bitrateBps))
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_Quality, value: NSNumber(value: config.quality))

        // บีบหน้าต่าง DataRateLimits เป็น 0.25 วิ เพื่อไม่ให้โควตาสะสมจน IDR เฟรม 31 บวมเป็น 25KB
        let quarterSecBytes = max(12_000, config.bitrateBps / 8 / 4)
        let rateLimits: [NSNumber] = [NSNumber(value: quarterSecBytes), NSNumber(value: 0.25)]
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_DataRateLimits, value: rateLimits as CFArray)

        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: config.keyframeIntervalFrames))
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: 1.0))

        VTCompressionSessionPrepareToEncodeFrames(vt)

        if config.enableFileDump {
            openDumpFile()
        }

        stateLock.lock()
        session = vt
        isRunning = true
        frameCounter = 0
        sentParameterSetsOnce = false
        checkedFirstPixelBuffer = false
        lastLoggedErrorStatus = nil
        suppressedErrorCount = 0
        lastSizeWarnTime = 0
        stateLock.unlock()

        onDiagnosticLog?("ENC [\(Bundle.main.zontesVersionDisplay)] \(config.width)x\(config.height) @\(config.fps)fps \(config.bitrateBps/1000)kbps q=\(config.quality) aud=\(config.audMode.rawValue) spsPps=\(config.spsPpsMode.rawValue)")
    }

    public func stop() {
        stateLock.lock()
        let old = session
        let suppressed = suppressedErrorCount
        let lastErr = lastLoggedErrorStatus
        session = nil
        isRunning = false
        lastLoggedErrorStatus = nil
        suppressedErrorCount = 0
        let handle = dumpHandle
        dumpHandle = nil
        stateLock.unlock()

        if suppressed > 0, let err = lastErr {
            onDiagnosticLog?("ENC stopped (suppressed \(suppressed) repeated errors of status=\(err))")
        }

        if let s = old {
            VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(s)
        }
        try? handle?.close()
    }

    /// ส่ง CVPixelBuffer เข้าเข้ารหัส (ไม่ทำงานหาก encoder หยุดแล้ว และหยุดทันทีหากเจอ -12903)
    public func encode(pixelBuffer: CVPixelBuffer, forceKeyFrame: Bool = false) {
        stateLock.lock()
        guard isRunning, let vt = session else {
            stateLock.unlock()
            return
        }
        let idx = frameCounter
        frameCounter += 1
        let needPixelCheck = !checkedFirstPixelBuffer
        if needPixelCheck { checkedFirstPixelBuffer = true }
        stateLock.unlock()

        if needPixelCheck {
            inspectFirstPixelBuffer(pixelBuffer)
        }

        let shouldForceIDR = forceKeyFrame ||
            idx == 0 ||
            (config.keyframeIntervalFrames > 0 && idx % config.keyframeIntervalFrames == 0)

        let pts = CMTime(value: CMTimeValue(idx), timescale: config.fps)
        let dur = CMTime(value: 1, timescale: config.fps)
        let props: CFDictionary? = shouldForceIDR
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary
            : nil

        let status = VTCompressionSessionEncodeFrame(
            vt,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: dur,
            frameProperties: props,
            sourceFrameRefcon: UnsafeMutableRawPointer(bitPattern: idx),
            infoFlagsOut: nil
        )

        if status != noErr {
            handleEncodeError(status, frameIndex: idx)
        }
    }

    private func handleEncodeError(_ status: OSStatus, frameIndex: Int) {
        let isFatal = (status == kVTInvalidSessionErr || status == kVTVideoEncoderMalfunctionErr)

        stateLock.lock()
        let isDuplicate = (lastLoggedErrorStatus == status)
        if isDuplicate {
            suppressedErrorCount += 1
        } else {
            lastLoggedErrorStatus = status
            suppressedErrorCount = 0
        }
        if isFatal {
            isRunning = false
        }
        stateLock.unlock()

        if !isDuplicate {
            let tag = (status == kVTInvalidSessionErr) ? "kVTInvalidSessionErr (-12903)" : "status=\(status)"
            onDiagnosticLog?("ENC error \(tag) at frame #\(frameIndex)\(isFatal ? " -> halting encoder" : "")")
        }

        if isFatal {
            stop()
            onFatalError?(status)
        }
    }

    private func inspectFirstPixelBuffer(_ buffer: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }

        let w = CVPixelBufferGetWidth(buffer)
        let h = CVPixelBufferGetHeight(buffer)
        let fmt = CVPixelBufferGetPixelFormatType(buffer)
        guard let base = CVPixelBufferGetBaseAddress(buffer) else {
            onDiagnosticLog?("PIXEL CHECK: baseAddress=nil (\(w)x\(h))")
            return
        }
        let bpr = CVPixelBufferGetBytesPerRow(buffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        var nonDark = 0
        var samples = 0
        var sumLuma = 0
        let stepY = max(1, h / 16)
        let stepX = max(1, w / 32)
        for y in stride(from: 0, to: h, by: stepY) {
            for x in stride(from: 0, to: w, by: stepX) {
                let off = y * bpr + x * 4
                let b = Int(ptr[off])
                let g = Int(ptr[off + 1])
                let r = Int(ptr[off + 2])
                let luma = (r * 3 + g * 6 + b) / 10
                sumLuma += luma
                if luma > 12 { nonDark += 1 }
                samples += 1
            }
        }
        let avg = samples > 0 ? sumLuma / samples : 0
        onDiagnosticLog?("PIXEL CHECK: \(w)x\(h) fmt=0x\(String(format: "%08X", fmt)) nonDark=\(nonDark)/\(samples) avgLuma=\(avg)")
    }

    // MARK: Output Callback

    private static let outputCallback: VTCompressionOutputCallback = {
        refcon, sourceFrameRefCon, status, _, sampleBuffer in
        guard let refcon = refcon else { return }
        let encoder = Unmanaged<H264StreamEncoder>.fromOpaque(refcon).takeUnretainedValue()
        let frameIndex = sourceFrameRefCon.map { Int(bitPattern: $0) } ?? 0

        if status != noErr {
            encoder.handleEncodeError(status, frameIndex: frameIndex)
            return
        }
        guard let sampleBuffer = sampleBuffer, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        encoder.processSampleBuffer(sampleBuffer, frameIndex: frameIndex)
    }

    private func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, frameIndex: Int) {
        guard isEncodingActive else { return }

        let isKey = Self.isKeyFrame(sampleBuffer)
        var annexB = Data()
        var nalTypes: [UInt8] = []

        switch config.audMode {
        case .none: break
        case .universal09F0:
            annexB.append(Self.aud09F0)
            nalTypes.append(9)
        case .picTypeSpecific:
            annexB.append(isKey ? Self.aud0910 : Self.aud0930)
            nalTypes.append(9)
        case .fixed0910:
            annexB.append(Self.aud0910)
            nalTypes.append(9)
        }

        var includeParamSets = false
        var shouldLogHex = false
        if isKey {
            stateLock.lock()
            let firstTime = !sentParameterSetsOnce
            if firstTime {
                sentParameterSetsOnce = true
                shouldLogHex = true
            }
            stateLock.unlock()

            switch config.spsPpsMode {
            case .firstFrameOnly: includeParamSets = firstTime
            case .everyIDR: includeParamSets = true
            }
        }

        if includeParamSets, let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) {
            var paramCount = 0
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                formatDesc, parameterSetIndex: 0,
                parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                parameterSetCountOut: &paramCount, nalUnitHeaderLengthOut: nil
            )
            for i in 0..<paramCount {
                var ptr: UnsafePointer<UInt8>?
                var size = 0
                if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    formatDesc, parameterSetIndex: i,
                    parameterSetPointerOut: &ptr, parameterSetSizeOut: &size,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
                ) == noErr, let ptr = ptr, size > 0 {
                    let nal = Data(bytes: ptr, count: size)
                    let nalType = nal[0] & 0x1F
                    annexB.append(Self.startCode)
                    annexB.append(nal)
                    nalTypes.append(nalType)

                    if shouldLogHex {
                        let hex = nal.map { String(format: "%02X", $0) }.joined(separator: " ")
                        onDiagnosticLog?("NAL=\(nalType) HEX (\(size)B): \(hex)")
                    }
                }
            }
        }

        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var totalLength = 0
        var dataPtr: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(
            blockBuffer, atOffset: 0, lengthAtOffsetOut: nil,
            totalLengthOut: &totalLength, dataPointerOut: &dataPtr
        ) == kCMBlockBufferNoErr, let basePtr = dataPtr else { return }

        var offset = 0
        while offset + 4 <= totalLength {
            var nalLenBE: UInt32 = 0
            memcpy(&nalLenBE, basePtr.advanced(by: offset), 4)
            let nalLen = Int(CFSwapInt32BigToHost(nalLenBE))
            offset += 4

            guard nalLen > 0, offset + nalLen <= totalLength else { break }
            let nalStart = basePtr.advanced(by: offset)
            let nalType = UInt8(bitPattern: nalStart.pointee) & 0x1F

            if !(config.stripSEI && nalType == 6) {
                annexB.append(Self.startCode)
                annexB.append(UnsafeBufferPointer(
                    start: UnsafeRawPointer(nalStart).assumingMemoryBound(to: UInt8.self),
                    count: nalLen
                ))
                nalTypes.append(nalType)
            }
            offset += nalLen
        }

        guard !annexB.isEmpty else { return }

        let now = CFAbsoluteTimeGetCurrent()
        if annexB.count > config.maxWarningAUBytes && (now - lastSizeWarnTime) >= 2.0 {
            lastSizeWarnTime = now
            onDiagnosticLog?("SIZE_WARN frame=\(frameIndex) size=\(annexB.count)B > \(config.maxWarningAUBytes)B")
        }
        if let handle = dumpHandle {
            try? handle.write(contentsOf: annexB)
        }

        let au = H264AccessUnit(
            frameIndex: frameIndex,
            isKeyFrame: isKey,
            nalTypes: nalTypes,
            annexBData: annexB,
            timestamp: now
        )
        onEncodedAU?(au)
    }

    private func openDumpFile() {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let url = docs.appendingPathComponent("zontes_dump_\(Bundle.main.zontesShortVersion).h264")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        dumpHandle = try? FileHandle(forWritingTo: url)
        onDiagnosticLog?("ENC dump -> \(url.lastPathComponent)")
    }

    private static func isKeyFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
              let first = attachments.first else { return true }
        return !((first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false)
    }
}
