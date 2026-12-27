import Network
import ReplayKit
import VideoToolbox

/// ReplayKit Broadcast Upload Extension สำหรับจับภาพทั้งหน้าจอ iPhone ส่งขึ้นจอ TFT ผ่าน Wi-Fi
final class SampleHandler: RPBroadcastSampleHandler {
    private var encoderSession: VTCompressionSession?
    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "local.zontesdash.broadcast", qos: .userInteractive)
    private let suiteName = "group.local.zontesdash"
    private let startCode = Data([0x00, 0x00, 0x00, 0x01])

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        let config = loadConfig()
        guard let port = NWEndpoint.Port(rawValue: config.tftPort) else { return }

        let params: NWParameters = config.useUDP ? .udp : .tcp
        params.requiredInterfaceType = .wifi

        let conn = NWConnection(host: NWEndpoint.Host(config.tftHost), port: port, using: params)
        conn.start(queue: queue)
        connection = conn

        setupEncoder(width: config.streamWidth, height: config.streamHeight, fps: config.streamFPS, bitrateMbps: config.streamBitrateMbps)
    }

    override func broadcastFinished() {
        if let session = encoderSession {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
            encoderSession = nil
        }
        connection?.cancel()
        connection = nil
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video,
              let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let session = encoderSession else {
            return
        }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: imageBuffer,
            presentationTimeStamp: pts,
            duration: .invalid,
            frameProperties: nil,
            sourceFrameRefcon: nil,
            infoFlagsOut: nil
        )
    }

    private func setupEncoder(width: Int32, height: Int32, fps: Int, bitrateMbps: Double) {
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: width,
            height: height,
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: { refcon, _, status, _, sampleBuffer in
                guard status == noErr, let refcon, let sampleBuffer else { return }
                let handler = Unmanaged<SampleHandler>.fromOpaque(refcon).takeUnretainedValue()
                handler.sendEncoded(sampleBuffer)
            },
            refcon: Unmanaged.passUnretained(self).toOpaque(),
            compressionSessionOut: &session
        )
        guard status == noErr, let session else { return }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Baseline_AutoLevel)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: Int(bitrateMbps * 1_000_000) as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: fps as CFNumber)
        VTCompressionSessionPrepareToEncodeFrames(session)
        encoderSession = session
    }

    private func sendEncoded(_ sampleBuffer: CMSampleBuffer) {
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        var total = 0
        var ptr: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(dataBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &total, dataPointerOut: &ptr) == noErr,
              let base = ptr else { return }

        var payload = Data()
        var offset = 0
        while offset + 4 <= total {
            var len: UInt32 = 0
            memcpy(&len, base + offset, 4)
            len = CFSwapInt32BigToHost(len)
            offset += 4
            guard offset + Int(len) <= total else { break }
            payload.append(startCode)
            payload.append(UnsafeBufferPointer(start: UnsafeRawPointer(base + offset).assumingMemoryBound(to: UInt8.self), count: Int(len)))
            offset += Int(len)
        }
        guard !payload.isEmpty else { return }
        connection?.send(content: payload, completion: .idempotent)
    }

    private struct SharedConfig: Decodable {
        var tftHost: String = "192.168.43.1"
        var tftPort: UInt16 = 8080
        var useUDP: Bool = false
        var streamWidth: Int32 = 1280
        var streamHeight: Int32 = 720
        var streamFPS: Int = 25
        var streamBitrateMbps: Double = 3.0
    }

    private func loadConfig() -> SharedConfig {
        guard let defaults = UserDefaults(suiteName: suiteName),
              let data = defaults.data(forKey: "bike_config_v1"),
              let cfg = try? JSONDecoder().decode(SharedConfig.self, from: data) else {
            return SharedConfig()
        }
        return cfg
    }
}
