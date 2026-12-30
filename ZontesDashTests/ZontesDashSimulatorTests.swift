import XCTest
@testable import ZontesDash

final class ZontesDashSimulatorTests: XCTestCase {

    func testCmdBaseHeadFieldOrderMatchesProvenSession() {
        let payload = Data("hello".utf8)
        let frame = PXCCmdBaseHead.encode(cmd: 0x20020, payload: payload)
        XCTAssertEqual(frame.count, 21)
        func u32(_ offset: Int) -> UInt32 {
            frame.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }.littleEndian
        }
        XCTAssertEqual(u32(0), 0x20020)          // cmd
        XCTAssertEqual(u32(4), 21)               // totalLen
        XCTAssertEqual(u32(8), 0x20020 ^ 21)     // magic
        XCTAssertEqual(u32(12), 0)               // reserved
        XCTAssertEqual(Data(frame.dropFirst(16)), payload)
    }

    func testCmdBaseHeadRoundTrip() {
        var buffer = PXCCmdBaseHead.encode(cmd: 0x201C0, payload: Data("{\"result\":0}".utf8))
        let frames = PXCCmdBaseHead.popFrames(from: &buffer)
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames.first?.cmd, 0x201C0)
        XCTAssertTrue(frames.first?.isMagicValid == true)
        XCTAssertTrue(buffer.isEmpty)
    }

    @MainActor
    func testAppStatusPayloadUsesRealPortraitSizeAndMode2() throws {
        let payload = PXCAppStatusPayload.currentPortraitDevice()
        XCTAssertEqual(payload.mode, 2)
        XCTAssertEqual(payload.displayRotation, 0)
        XCTAssertTrue(payload.enableAOAHid)
        XCTAssertFalse(payload.enableAccessibility)
        XCTAssertGreaterThan(payload.width, 0)
        XCTAssertGreaterThan(payload.height, payload.width)
        let json = try JSONSerialization.jsonObject(with: payload.encodedJSONData()) as? [String: Any]
        XCTAssertEqual(json?["mode"] as? Int, 2)
    }

    func testOEMTimePayloadHasAllKeys() throws {
        let payload = PXCSystemTimeOEMPayload.now()
        XCTAssertGreaterThan(payload.time, 0)
        XCTAssertFalse(payload.currentTimeZone.isEmpty)
        XCTAssertFalse(payload.dateTime.isEmpty)
    }

    func testSessionSharedAPIAndStatus() {
        let session = PXCSession.shared
        XCTAssertEqual(session.canvasWidth, 1280)
        XCTAssertEqual(session.canvasHeight, 528)
        XCTAssertEqual(session.targetFPS, 20)
        XCTAssertEqual(session.bitrateBps, 3_000_000)
        XCTAssertFalse(session.statusTitle.isEmpty)
        XCTAssertFalse(session.exportText.isEmpty)
    }

    func testVersionDisplayFormat() {
        let display = Bundle.main.zontesVersionDisplay
        XCTAssertTrue(display.hasPrefix("v"), display)
        XCTAssertTrue(display.contains("("), display)
    }
}
