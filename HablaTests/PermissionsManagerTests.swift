import XCTest
import AVFoundation
@testable import Habla

@MainActor
final class PermissionsManagerTests: XCTestCase {
    /// A test host must never surface a TCC dialog on the dev machine:
    /// permission requests answer from current status (a real prompt
    /// would hang the await), and no audio entry point opens hardware.
    func testTestHostNeverPromptsOrOpensAudio() async {
        XCTAssertTrue(PermissionsManager.isRunningTests)
        let manager = PermissionsManager()
        let granted = await manager.requestMicrophone()
        XCTAssertEqual(granted, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)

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
