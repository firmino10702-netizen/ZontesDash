//
//  H264StreamEncoder.swift
//  ZontesDash — VideoToolbox H.264 Annex-B Encoder (Zontes 368G ETC 2026)
//  สเปกเริ่มต้นตามแอปเก่าที่ภาพขึ้นจริง: Baseline 3.1, 1280x528, 20fps, 3000kbps, everyIDR
//

import Foundation
import SwiftUI
import VideoToolbox
import CoreMedia
import CoreVideo
import CoreGraphics
import UIKit

// MARK: - Bundle Version Helper & Shared Badge (อ่านจาก Info.plist อัตโนมัติ ไม่เขียนเลขตายตัว)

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

/// ป้ายแสดงเลขเวอร์ชันจาก Bundle.main สำหรับแปะหน้าแรก หน้าสำรวจจอ และหน้า PKE
public struct AppVersionBadge: View {
    public init() {}
    public var body: some View {
        Text(Bundle.main.zontesVersionDisplay)
            .font(.system(.caption2, design: .monospaced).bold())
            .foregroundColor(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(.tertiarySystemFill))
            .clipShape(Capsule())
    }
}

// MARK: - Encoder Modes & Config

public enum H264AUDMode: String, CaseIterable {
    case none
    case universal09F0
    case fixed0910
}

public enum H264SPSPPSMode: String, CaseIterable {
    case everyIDR
    case firstFrameOnly
}

public struct H264StreamConfig: Equatable {
    public var width: Int32
    public var height: Int32
    public var fps: Int32
    public var bitrateBps: Int
    public var keyframeIntervalFrames: Int
    public var stripSEI: Bool
    public var spsPpsMode: H264SPSPPSMode
    public var audMode: H264AUDMode
    public var tagVUIBT709: Bool
    public var normalizeNALRefIDC3: Bool
    public var enableFileDump: Bool

    public init(
        width: Int32 = 1280,
        height: Int32 = 528,
        fps: Int32 = 20,
        bitrateBps: Int = 3_000_000,       // 3000 kbps ตามแอปเก่าที่ภาพขึ้นจริง
        keyframeIntervalFrames: Int = 20,  // IDR ทุก 1 วินาที (@20fps)
        stripSEI: Bool = false,
        spsPpsMode: H264SPSPPSMode = .everyIDR,
        audMode: H264AUDMode = .none,
        tagVUIBT709: Bool = false,
        normalizeNALRefIDC3: Bool = false,
        enableFileDump: Bool = false
    ) {
        self.width = width
        self.height = height
        self.fps = fps
        self.bitrateBps = bitrateBps
        self.keyframeIntervalFrames = keyframeIntervalFrames
        self.stripSEI = stripSEI
        self.spsPpsMode = spsPpsMode
        self.audMode = audMode
        self.tagVUIBT709 = tagVUIBT709
        self.normalizeNALRefIDC3 = normalizeNALRefIDC3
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

    /// แพ็กเป็นก้อนเดียว [size i32 LE][H.264 Annex-B AU] สำหรับตอบ cmd114 พอร์ต 10920
    public func buildPXC10920Packet() -> Data {
        var packet = Data(capacity: 4 + annexBData.count)
        var sizeLE = Int32(annexBData.count).littleEndian
        withUnsafeBytes(of: &sizeLE) { packet.append(contentsOf: $0) }
        packet.append(annexBData)
        return packet
    }
}

// MARK: - Color Bars Test Pattern (แสดงขนาดจริงและเลขเวอร์ชันจาก Bundle)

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
            x: CGFloat(width) * 0.16,
            y: CGFloat(height) * 0.28,
            width: CGFloat(width) * 0.68,
            height: CGFloat(height) * 0.44
        )
        ctx.setFillColor(UIColor.black.withAlphaComponent(0.84).cgColor)
        ctx.fill(box)

        UIGraphicsPushContext(ctx)
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)

        let title = "ZONTES \(Bundle.main.zontesVersionDisplay)"
        let sub = "FRAME #\(frameIndex)  •  \(width)x\(height) @20fps"
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedSystemFont(ofSize: 38, weight: .bold),
            .foregroundColor: UIColor.systemYellow
        ]
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedSystemFont(ofSize: 30, weight: .semibold),
            .foregroundColor: UIColor.white
        ]
        (title as NSString).draw(at: CGPoint(x: box.minX + 30, y: box.minY + 38), withAttributes: titleAttrs)
        (sub as NSString).draw(at: CGPoint(x: box.minX + 30, y: box.minY + 104), withAttributes: subAttrs)
        UIGraphicsPopContext()

        return buffer
    }
}

// MARK: - H264StreamEncoder

public final class H264StreamEncoder {
    public private(set) var config: H264StreamConfig
    public var onEncodedAU: ((H264AccessUnit) -> Void)?
    public var onDiagnosticLog: ((String) -> Void)?
    public var onFatalError: ((OSStatus) -> Void)?

    private var session: VTCompressionSession?
    private let stateLock = NSLock()
    private var isRunning: Bool = false
    private var frameCounter: Int = 0
    private var sentParameterSetsOnce: Bool = false
    private var checkedFirstPixelBuffer: Bool = false
    private var dumpHandle: FileHandle?

    private var lastLoggedErrorStatus: OSStatus? = nil
    private var suppressedErrorCount: Int = 0

    private static let startCode = Data([0x00, 0x00, 0x00, 0x01])
    private static let aud09F0 = Data([0x00, 0x00, 0x00, 0x01, 0x09, 0xF0])
    private static let aud0910 = Data([0x00, 0x00, 0x00, 0x01, 0x09, 0x10])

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

        // Baseline Level 3.1 + 1280x528 @20fps 3000kbps (2640 MB <= 3600 MB limit ของ Level 3.1)
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Baseline_3_1)
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_H264EntropyMode, value: kVTH264EntropyMode_CAVLC)
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: NSNumber(value: 1))
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: config.fps))
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: config.bitrateBps))

        let bytesPerSec = config.bitrateBps / 8
        let rateLimits: [NSNumber] = [NSNumber(value: bytesPerSec), NSNumber(value: 1)]
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_DataRateLimits, value: rateLimits as CFArray)

        if config.tagVUIBT709 {
            VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_ColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
            VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_TransferFunction, value: kCVImageBufferTransferFunction_ITU_R_709_2)
            VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_YCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        }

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
        stateLock.unlock()

        onDiagnosticLog?("ENC [\(Bundle.main.zontesVersionDisplay)] \(config.width)x\(config.height) @\(config.fps)fps \(config.bitrateBps/1000)kbps keyInt=\(config.keyframeIntervalFrames) spsPps=\(config.spsPpsMode.rawValue) stripSEI=\(config.stripSEI) refIDC3=\(config.normalizeNALRefIDC3) vui709=\(config.tagVUIBT709)")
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
        if isFatal { isRunning = false }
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
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let bpr = CVPixelBufferGetBytesPerRow(buffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        var nonDark = 0, samples = 0, sumLuma = 0
        let stepY = max(1, h / 16), stepX = max(1, w / 32)
        for y in stride(from: 0, to: h, by: stepY) {
            for x in stride(from: 0, to: w, by: stepX) {
                let off = y * bpr + x * 4
                let luma = (Int(ptr[off + 2]) * 3 + Int(ptr[off + 1]) * 6 + Int(ptr[off])) / 10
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
        case .universal09F0: annexB.append(Self.aud09F0); nalTypes.append(9)
        case .fixed0910: annexB.append(Self.aud0910); nalTypes.append(9)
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
            includeParamSets = (config.spsPpsMode == .everyIDR) || firstTime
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
                    var nal = Data(bytes: ptr, count: size)
                    let nalType = nal[0] & 0x1F
                    if config.normalizeNALRefIDC3 && (nalType == 7 || nalType == 8) {
                        nal[0] = 0x60 | nalType
                    }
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
            let firstByte = UInt8(bitPattern: nalStart.pointee)
            let nalType = firstByte & 0x1F

            if !(config.stripSEI && nalType == 6) {
                annexB.append(Self.startCode)
                if config.normalizeNALRefIDC3 && nalType == 5 {
                    var patched: UInt8 = 0x65
                    annexB.append(&patched, count: 1)
                    if nalLen > 1 {
                        annexB.append(UnsafeBufferPointer(
                            start: UnsafeRawPointer(nalStart.advanced(by: 1)).assumingMemoryBound(to: UInt8.self),
                            count: nalLen - 1
                        ))
                    }
                } else {
                    annexB.append(UnsafeBufferPointer(
                        start: UnsafeRawPointer(nalStart).assumingMemoryBound(to: UInt8.self),
                        count: nalLen
                    ))
                }
                nalTypes.append(nalType)
            }
            offset += nalLen
        }

        guard !annexB.isEmpty else { return }
        if let handle = dumpHandle { try? handle.write(contentsOf: annexB) }

        let au = H264AccessUnit(
            frameIndex: frameIndex,
            isKeyFrame: isKey,
            nalTypes: nalTypes,
            annexBData: annexB,
            timestamp: CFAbsoluteTimeGetCurrent()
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
