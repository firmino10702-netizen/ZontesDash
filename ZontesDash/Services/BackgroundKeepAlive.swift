import AVFoundation
import Foundation

/// ช่วยรักษาการรันเบื้องหลังขณะล็อกหน้าจอด้วย Silent Audio Engine (เลือกเปิด/ปิดได้ใน Settings)
final class BackgroundKeepAlive {
    private let engine = AVAudioEngine()
    private var isRunning = false

    func start() {
        guard !isRunning else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, options: [.mixWithOthers])
            try session.setActive(true)

            let mainMixer = engine.mainMixerNode
            mainMixer.outputVolume = 0.0
            try engine.start()
            isRunning = true
        } catch {
            isRunning = false
        }
    }

    func stop() {
        guard isRunning else { return }
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        isRunning = false
    }
}
