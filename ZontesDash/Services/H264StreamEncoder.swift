import CoreVideo
import Foundation
import VideoToolbox

/// เข้ารหัส CVPixelBuffer เป็น H.264 Annex-B ผ่าน Hardware VideoToolbox
/// ใช้ได้ทั้งจากหน้าจอนำทางในแอป และจาก ReplayKit Broadcast Extension
final class H264StreamEncoder {
    private var session: VTCompressionSession?
    private let queue = DispatchQueue(label: "local.zontesdash.h264", qos: .userInteractive)
    private let startCode = Data([0x00, 0x00, 0x00, 0x01])

    var onEncodedNALUnit: ((Data, Bool) -> Void)?
    private var frameCounter = 0
    private var fpsValue = 30

    func configure(width: Int32, height: Int32, fps: Int, bitrateMbps: Double) {
        queue.async { [weak self] in
            self?.fpsValue = fps
            self?.frameCounter = 0
            self?.teardownLocked()

            var newSession: VTCompressionSession?
            let status = VTCompressionSessionCreate(
                allocator: kCFAllocatorDefault,
                width: width,
                height: height,
                codecType: kCMVideoCodecType_H264,
                encoderSpecification: nil,
                imageBufferAttributes: nil,
                compressedDataAllocator: nil,
                outputCallback: Self.compressionOutputCallback,
                refcon: Unmanaged.passUnretained(self!).toOpaque(),
                compressionSessionOut: &newSession
            )

            guard status == noErr, let session = newSession else { return }

            let bps = Int(bitrateMbps * 1_000_000)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Baseline_3_1)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bps as CFNumber)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: fps as CFNumber)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: fps as CFNumber)

            VTCompressionSessionPrepareToEncodeFrames(session)
            self?.session = session
        }
    }

    func encode(pixelBuffer: CVPixelBuffer, presentationTimeStamp: CMTime) {
        queue.async { [weak self] in
            guard let self, let session = self.session else { return }
            self.frameCounter += 1
            // บังคับ keyframe ทุก 1 วินาทีเอง เพราะ MaxKeyFrameInterval อย่างเดียว
            // ไม่ทำให้ VideoToolbox ออก IDR ซ้ำบนเครื่องจริง (พิสูจน์ 28 ธ.ค. 2026)
            let forceKey = self.frameCounter <= 60 ? (self.frameCounter % 5 == 1) : (self.frameCounter % max(1, self.fpsValue) == 1)
            let props: CFDictionary? = forceKey
                ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue!] as CFDictionary
                : nil
            VTCompressionSessionEncodeFrame(
                session,
                imageBuffer: pixelBuffer,
                presentationTimeStamp: presentationTimeStamp,
                duration: .invalid,
                frameProperties: props,
                sourceFrameRefcon: nil,
                infoFlagsOut: nil
            )
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.teardownLocked()
        }
    }

    private func teardownLocked() {
        if let session {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
            self.session = nil
        }
    }

    private static let compressionOutputCallback: VTCompressionOutputCallback = { refcon, _, status, _, sampleBuffer in
        guard status == noErr,
              let refcon,
              let sampleBuffer,
              CMSampleBufferDataIsReady(sampleBuffer) else {
            return
        }

        let encoder = Unmanaged<H264StreamEncoder>.fromOpaque(refcon).takeUnretainedValue()
        encoder.handleEncodedSampleBuffer(sampleBuffer)
    }

    private func handleEncodedSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        var isKeyFrame = false
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
           let first = attachments.first {
            let notSync = (first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
            isKeyFrame = !notSync
        }

        var output = Data()

        // แนบ SPS / PPS ก่อน Keyframe เพื่อให้หน้าปัด TFT ถอดรหัสได้ทันที
        if isKeyFrame, let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) {
            var parameterSetCount = 0
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                formatDesc,
                parameterSetIndex: 0,
                parameterSetPointerOut: nil,
                parameterSetSizeOut: nil,
                parameterSetCountOut: &parameterSetCount,
                nalUnitHeaderLengthOut: nil
            )

            for index in 0..<parameterSetCount {
                var ptr: UnsafePointer<UInt8>?
                var size = 0
                let res = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    formatDesc,
                    parameterSetIndex: index,
                    parameterSetPointerOut: &ptr,
                    parameterSetSizeOut: &size,
                    parameterSetCountOut: nil,
                    nalUnitHeaderLengthOut: nil
                )
                if res == noErr, let ptr {
                    output.append(startCode)
                    output.append(ptr, count: size)
                }
            }
        }

        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var totalLength = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(
            dataBuffer,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &totalLength,
            dataPointerOut: &dataPointer
        ) == noErr, let basePtr = dataPointer else {
            return
        }

        var offset = 0
        let avccHeaderLength = 4
        while offset + avccHeaderLength <= totalLength {
            var nalLength: UInt32 = 0
            memcpy(&nalLength, basePtr + offset, avccHeaderLength)
            nalLength = CFSwapInt32BigToHost(nalLength)
            offset += avccHeaderLength

            guard offset + Int(nalLength) <= totalLength else { break }
            if nalLength > 0, (basePtr[offset] & 0x1F) == 6 { offset += Int(nalLength); continue }
            output.append(startCode)
            output.append(UnsafeBufferPointer(
                start: UnsafeRawPointer(basePtr + offset).assumingMemoryBound(to: UInt8.self),
                count: Int(nalLength)
            ))
            offset += Int(nalLength)
        }

        if !output.isEmpty {
            onEncodedNALUnit?(output, isKeyFrame)
        }
    }
}
