//
//  H264StreamEncoder.swift
//  ZontesDash v2.2 — VideoToolbox H.264 Annex-B Encoder for PXC (Zontes 368G ETC 2026)
//

import Foundation
import VideoToolbox
import CoreMedia
import CoreVideo

// MARK: - AUD Mode

public enum H264AUDMode: String, CaseIterable {
    case none              // ไม่ใส่ AUD (OpenCfMoto default)
    case universal09F0     // 00 00 00 01 09 F0 (ปลอดภัยกับทั้ง IDR และ P-frame)
    case picTypeSpecific   // IDR -> 09 10, P-frame -> 09 30
    case fixed0910         // 00 00 00 01 09 10 ตายตัวตามแผน v2.2
}

// MARK: - Encoder Config

public struct H264StreamConfig: Equatable {
    public var width: Int32
    public var height: Int32
    public var fps: Int32
    public var bitrateBps: Int
    public var keyframeIntervalFrames: Int
    public var stripSEI: Bool
    public var audMode: H264AUDMode
    public var enableFileDump: Bool

    public init(
        width: Int32 = 1088,
        height: Int32 = 448,
        fps: Int32 = 30,
        bitrateBps: Int = 2_500_000,
        keyframeIntervalFrames: Int = 30,
        stripSEI: Bool = true,
        audMode: H264AUDMode = .universal09F0,
        enableFileDump: Bool = false
    ) {
        self.width = width
        self.height = height
        self.fps = fps
        self.bitrateBps = bitrateBps
        self.keyframeIntervalFrames = keyframeIntervalFrames
        self.stripSEI = stripSEI
        self.audMode = audMode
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

    /// แพ็กเป็นก้อนเดียว [size i32 LE][Annex-B AU] สำหรับส่งตอบ cmd114 บนพอร์ต 10920
    public func buildPXC10920Packet() -> Data {
        var packet = Data(capacity: 4 + annexBData.count)
        var sizeLE = Int32(annexBData.count).littleEndian
        withUnsafeBytes(of: &sizeLE) { packet.append(contentsOf: $0) }
        packet.append(annexBData)
        return packet
    }
}

// MARK: - SPS / PPS Diagnostic Parser (ISO/IEC 14496-10)

public struct H264SPSInfo {
    public let rawHex: String
    public let profileIDC: UInt8
    public let constraintFlags: UInt8
    public let levelIDC: UInt8
    public let maxNumRefFrames: UInt32
    public let codedWidth: Int
    public let codedHeight: Int
    public let frameMbsOnly: Bool
    public let frameCroppingFlag: Bool
    public let cropLeft: UInt32
    public let cropRight: UInt32
    public let cropTop: UInt32
    public let cropBottom: UInt32
    public let displayWidth: Int
    public let displayHeight: Int

    public var summary: String {
        let levelStr = String(format: "%d.%d", levelIDC / 10, levelIDC % 10)
        return """
        SPS profile_idc=\(profileIDC) constraint=0x\(String(format: "%02X", constraintFlags)) level=\(levelStr) \
        refFrames=\(maxNumRefFrames) frameMbsOnly=\(frameMbsOnly) \
        coded=\(codedWidth)x\(codedHeight) display=\(displayWidth)x\(displayHeight) \
        crop=(\(frameCroppingFlag ? "L:\(cropLeft),R:\(cropRight),T:\(cropTop),B:\(cropBottom)" : "none"))
        """
    }
}

public enum H264SPSParser {
    public static func parse(spsNAL: Data) -> H264SPSInfo? {
        guard spsNAL.count >= 4, (spsNAL[0] & 0x1F) == 7 else { return nil }
        let rawHex = spsNAL.map { String(format: "%02X", $0) }.joined(separator: " ")

        // ลบ emulation prevention byte (00 00 03 -> 00 00) เพื่อถอด RBSP ให้ตรงสเปก
        let rbsp = removeEmulationPrevention(Data(spsNAL.dropFirst()))
        var reader = BitReader(data: rbsp)

        guard let profileIDC = reader.readBits(8).map(UInt8.init),
              let constraintFlags = reader.readBits(8).map(UInt8.init),
              let levelIDC = reader.readBits(8).map(UInt8.init),
              reader.readUE() != nil else { // seq_parameter_set_id
            return nil
        }

        // High profiles มีฟิลด์ chroma/scaling เพิ่ม (Baseline 66 จะข้ามบล็อกนี้)
        let highProfiles: Set<UInt8> = [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135]
        var chromaFormatIDC: UInt32 = 1
        if highProfiles.contains(profileIDC) {
            guard let cf = reader.readUE() else { return nil }
            chromaFormatIDC = cf
            if chromaFormatIDC == 3 { _ = reader.readBit() } // separate_colour_plane_flag
            _ = reader.readUE() // bit_depth_luma_minus8
            _ = reader.readUE() // bit_depth_chroma_minus8
            _ = reader.readBit() // qpprime_y_zero_transform_bypass_flag
            if reader.readBit() == 1 { // seq_scaling_matrix_present_flag
                let count = (chromaFormatIDC != 3) ? 8 : 12
                for i in 0..<count {
                    if reader.readBit() == 1 {
                        skipScalingList(&reader, size: i < 6 ? 16 : 64)
                    }
                }
            }
        }

        guard reader.readUE() != nil, // log2_max_frame_num_minus4
              let pocType = reader.readUE() else { return nil }

        if pocType == 0 {
            guard reader.readUE() != nil else { return nil }
        } else if pocType == 1 {
            _ = reader.readBit()
            _ = reader.readSE()
            _ = reader.readSE()
            if let cycle = reader.readUE() {
                for _ in 0..<cycle { _ = reader.readSE() }
            }
        }

        guard let maxRefFrames = reader.readUE(),
              reader.readBit() != nil, // gaps_in_frame_num_value_allowed_flag
              let picWidthInMbsMinus1 = reader.readUE(),
              let picHeightInMapUnitsMinus1 = reader.readUE(),
              let frameMbsOnlyBit = reader.readBit() else {
            return nil
        }

        let frameMbsOnly = (frameMbsOnlyBit == 1)
        if !frameMbsOnly {
            _ = reader.readBit() // mb_adaptive_frame_field_flag
        }
        _ = reader.readBit() // direct_8x8_inference_flag

        let cropFlag = (reader.readBit() == 1)
        var cropL: UInt32 = 0, cropR: UInt32 = 0, cropT: UInt32 = 0, cropB: UInt32 = 0
        if cropFlag {
            cropL = reader.readUE() ?? 0
            cropR = reader.readUE() ?? 0
            cropT = reader.readUE() ?? 0
            cropB = reader.readUE() ?? 0
        }

        let codedW = Int(picWidthInMbsMinus1 + 1) * 16
        let codedH = Int(picHeightInMapUnitsMinus1 + 1) * 16 * (frameMbsOnly ? 1 : 2)

        // สำหรับ 4:2:0 (chromaFormatIDC == 1)
        let cropUnitX: Int = (chromaFormatIDC == 0) ? 1 : 2
        let cropUnitY: Int = ((chromaFormatIDC == 0) ? 1 : 2) * (frameMbsOnly ? 1 : 2)
        let displayW = codedW - Int(cropL + cropR) * cropUnitX
        let displayH = codedH - Int(cropT + cropB) * cropUnitY

        return H264SPSInfo(
            rawHex: rawHex,
            profileIDC: profileIDC,
            constraintFlags: constraintFlags,
            levelIDC: levelIDC,
            maxNumRefFrames: maxRefFrames,
            codedWidth: codedW,
            codedHeight: codedH,
            frameMbsOnly: frameMbsOnly,
            frameCroppingFlag: cropFlag,
            cropLeft: cropL,
            cropRight: cropR,
            cropTop: cropT,
            cropBottom: cropB,
            displayWidth: displayW,
            displayHeight: displayH
        )
    }

    private static func removeEmulationPrevention(_ input: Data) -> Data {
        var out = Data()
        out.reserveCapacity(input.count)
        let bytes = [UInt8](input)
        var i = 0
        while i < bytes.count {
            if i >= 2 && bytes[i] == 0x03 && bytes[i - 1] == 0x00 && bytes[i - 2] == 0x00 {
                i += 1
                continue
            }
            out.append(bytes[i])
            i += 1
        }
        return out
    }

    private static func skipScalingList(_ reader: inout BitReader, size: Int) {
        var lastScale = 8
        var nextScale = 8
        for _ in 0..<size {
            if nextScale != 0 {
                let delta = reader.readSE() ?? 0
                nextScale = (lastScale + delta + 256) % 256
            }
            lastScale = (nextScale == 0) ? lastScale : nextScale
        }
    }

    private struct BitReader {
        let bytes: [UInt8]
        var bitOffset: Int = 0

        init(data: Data) { self.bytes = [UInt8](data) }

        mutating func readBit() -> UInt32? {
            let byteIndex = bitOffset / 8
            guard byteIndex < bytes.count else { return nil }
            let bitInByte = 7 - (bitOffset % 8)
            bitOffset += 1
            return UInt32((bytes[byteIndex] >> bitInByte) & 1)
        }

        mutating func readBits(_ count: Int) -> UInt32? {
            var value: UInt32 = 0
            for _ in 0..<count {
                guard let b = readBit() else { return nil }
                value = (value << 1) | b
            }
            return value
        }

        mutating func readUE() -> UInt32? {
            var leadingZeros = 0
            while let bit = readBit(), bit == 0 {
                leadingZeros += 1
                if leadingZeros > 31 { return nil }
            }
            if leadingZeros == 0 { return 0 }
            guard let suffix = readBits(leadingZeros) else { return nil }
            return ((1 << leadingZeros) - 1) + suffix
        }

        mutating func readSE() -> Int? {
            guard let ue = readUE() else { return nil }
            let mag = Int((ue + 1) / 2)
            return (ue % 2 == 1) ? mag : -mag
        }
    }
}

// MARK: - H264StreamEncoder

public final class H264StreamEncoder {
    public private(set) var config: H264StreamConfig
    public var onEncodedAU: ((H264AccessUnit) -> Void)?
    public var onDiagnosticLog: ((String) -> Void)?

    private var session: VTCompressionSession?
    private let stateLock = NSLock()
    private var frameCounter: Int = 0
    private var loggedParameterSets: Bool = false
    private var dumpHandle: FileHandle?
    private var dumpFileURL: URL?

    private static let startCode = Data([0x00, 0x00, 0x00, 0x01])
    private static let aud09F0 = Data([0x00, 0x00, 0x00, 0x01, 0x09, 0xF0])
    private static let aud0910 = Data([0x00, 0x00, 0x00, 0x01, 0x09, 0x10])
    private static let aud0930 = Data([0x00, 0x00, 0x00, 0x01, 0x09, 0x30])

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

        // ล็อกค่าสำหรับ embedded H.264 decoder บนจอ Zontes 368G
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

        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: config.keyframeIntervalFrames))
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: 1.0))

        VTCompressionSessionPrepareToEncodeFrames(vt)

        if config.enableFileDump {
            openDumpFile()
        }

        stateLock.lock()
        session = vt
        frameCounter = 0
        loggedParameterSets = false
        stateLock.unlock()

        onDiagnosticLog?("ENC started \(config.width)x\(config.height) @\(config.fps)fps \(config.bitrateBps/1000)kbps keyInt=\(config.keyframeIntervalFrames) aud=\(config.audMode.rawValue) stripSEI=\(config.stripSEI)")
    }

    public func stop() {
        stateLock.lock()
        let old = session
        session = nil
        let handle = dumpHandle
        dumpHandle = nil
        stateLock.unlock()

        if let s = old {
            VTCompressionSessionCompleteFrames(s, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(s)
        }
        try? handle?.close()
    }

    /// ส่ง CVPixelBuffer เข้าเข้ารหัส โดยบังคับ ForceKeyFrame ทุก keyframeIntervalFrames (ค่าเริ่มต้น 30 เฟรม = 1 วิ)
    public func encode(pixelBuffer: CVPixelBuffer, forceKeyFrame: Bool = false) {
        stateLock.lock()
        guard let vt = session else {
            stateLock.unlock()
            return
        }
        let idx = frameCounter
        frameCounter += 1
        stateLock.unlock()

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
            onDiagnosticLog?("ENC encode error status=\(status) frame=\(idx)")
        }
    }

    // MARK: Output Callback

    private static let outputCallback: VTCompressionOutputCallback = {
        refcon, sourceFrameRefCon, status, _, sampleBuffer in
        guard status == noErr,
              let refcon = refcon,
              let sampleBuffer = sampleBuffer,
              CMSampleBufferDataIsReady(sampleBuffer) else { return }

        let encoder = Unmanaged<H264StreamEncoder>.fromOpaque(refcon).takeUnretainedValue()
        let frameIndex = sourceFrameRefCon.map { Int(bitPattern: $0) } ?? 0
        encoder.processSampleBuffer(sampleBuffer, frameIndex: frameIndex)
    }

    private func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, frameIndex: Int) {
        let isKey = Self.isKeyFrame(sampleBuffer)
        var annexB = Data()
        var nalTypes: [UInt8] = []

        // 1) เติม AUD NAL ตามโหมดที่ตั้งไว้
        switch config.audMode {
        case .none:
            break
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

        // 2) แปะ SPS(7) + PPS(8) หน้าทุก IDR พร้อมลงบันทึก hex + ถอด SPS ในเฟรมแรก
        if isKey, let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) {
            var paramCount = 0
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                formatDesc,
                parameterSetIndex: 0,
                parameterSetPointerOut: nil,
                parameterSetSizeOut: nil,
                parameterSetCountOut: &paramCount,
                nalUnitHeaderLengthOut: nil
            )

            var shouldLogPS = false
            stateLock.lock()
            if !loggedParameterSets {
                loggedParameterSets = true
                shouldLogPS = true
            }
            stateLock.unlock()

            for i in 0..<paramCount {
                var ptr: UnsafePointer<UInt8>?
                var size: Int = 0
                let res = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    formatDesc,
                    parameterSetIndex: i,
                    parameterSetPointerOut: &ptr,
                    parameterSetSizeOut: &size,
                    parameterSetCountOut: nil,
                    nalUnitHeaderLengthOut: nil
                )
                if res == noErr, let ptr = ptr, size > 0 {
                    let nalData = Data(bytes: ptr, count: size)
                    let nalType = nalData[0] & 0x1F
                    annexB.append(Self.startCode)
                    annexB.append(nalData)
                    nalTypes.append(nalType)

                    if shouldLogPS {
                        let hex = nalData.map { String(format: "%02X", $0) }.joined(separator: " ")
                        if nalType == 7 {
                            onDiagnosticLog?("SPS HEX (\(size)B): \(hex)")
                            if let parsed = H264SPSParser.parse(spsNAL: nalData) {
                                onDiagnosticLog?("SPS PARSED: \(parsed.summary)")
                            }
                        } else if nalType == 8 {
                            onDiagnosticLog?("PPS HEX (\(size)B): \(hex)")
                        }
                    }
                }
            }
        }

        // 3) แปลง AVCC -> Annex-B และกรอง SEI (NAL=6)
        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var totalLength: Int = 0
        var dataPtr: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(
            blockBuffer,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &totalLength,
            dataPointerOut: &dataPtr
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

        if let handle = dumpHandle {
            try? handle.write(contentsOf: annexB)
        }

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
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        let url = docs?.appendingPathComponent("zontes_v22_dump.h264")
        guard let url = url else { return }
        FileManager.default.createFile(atPath: url.path, contents: nil)
        dumpHandle = try? FileHandle(forWritingTo: url)
        dumpFileURL = url
        onDiagnosticLog?("ENC dumping raw H.264 to \(url.lastPathComponent)")
    }

    private static func isKeyFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
              let first = attachments.first else {
            return true
        }
        let notSync = (first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
        return !notSync
    }
}
