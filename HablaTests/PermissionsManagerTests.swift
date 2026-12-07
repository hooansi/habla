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
        let pm = PermissionsManager()
        let granted = await pm.requestMicrophone()
        XCTAssertEqual(granted, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)
    }
}
