import XCTest
import AVFoundation
@testable import Habla

@MainActor
final class PermissionsManagerTests: XCTestCase {
    /// A test host must never surface a TCC dialog on the dev machine.
    /// `requestMicrophone` reports the current state without prompting.
    /// A real prompt would hang this await until a human clicks.
    func testRequestMicrophoneNeverPromptsInTestHost() async {
        XCTAssertTrue(PermissionsManager.isRunningTests)
        let manager = PermissionsManager()
        let granted = await manager.requestMicrophone()
        XCTAssertEqual(granted, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)
    }

    /// No audio hardware opens from a test host: the muffle chain never
    /// engages or prewarms, and the settings meter never starts its tap.
    /// Each of these paths can surface a TCC dialog on the dev machine.
    func testAudioEntryPointsStayOffInTestHost() {
        XCTAssertFalse(SystemMuffle.shared.engageIfNeeded())
        SystemMuffle.shared.warmWanted = true
        SystemMuffle.shared.prewarmIfNeeded()
        XCTAssertFalse(SystemMuffle.shared.isEngaged)
        SystemMuffle.shared.warmWanted = false

        let monitor = InputLevelMonitor.shared
        monitor.start()
        XCTAssertEqual(monitor.level, 0)
        XCTAssertNil(monitor.snrDB)
        monitor.stop()
    }
}
