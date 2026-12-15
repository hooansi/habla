import XCTest
@testable import Habla

/// Call rule: a dictation that starts while another app captures the
/// microphone (FaceTime, Zoom, Teams, a browser call) must capture
/// with the bare HAL unit and leave playback alone. The call voice
/// unit owns the input route format. The engine arm can fail on its
/// cached format or deliver silence. The media key can land on the
/// call. The muffle tap dulls the far end.
final class CallActivityTests: XCTestCase {

    private func row(_ pid: pid_t, _ bundle: String?, input: Bool) -> CallActivity.ProcessCapture {
        CallActivity.ProcessCapture(pid: pid, bundleID: bundle, runningInput: input)
    }

    // MARK: Detection

    func testOtherAppCapturingInputIsDetected() {
        let rows = [row(100, "com.whoansi.habla", input: true),
                    row(200, "com.apple.FaceTime", input: true)]
        XCTAssertTrue(CallActivity.otherCaptureActive(processes: rows, ownPID: 100),
                      "FaceTime holds the mic: the call rule must fire")
    }

    func testOwnCaptureAloneIsNotACall() {
        let rows = [row(100, "com.whoansi.habla", input: true),
                    row(200, "com.apple.FaceTime", input: false)]
        XCTAssertFalse(CallActivity.otherCaptureActive(processes: rows, ownPID: 100),
                       "Our own warm route must not read as a call")
    }

    func testOutputOnlyProcessesAreNotACall() {
        let rows = [row(100, "com.whoansi.habla", input: false),
                    row(200, "com.spotify.client", input: false)]
        XCTAssertFalse(CallActivity.otherCaptureActive(processes: rows, ownPID: 100),
                       "Playback alone never triggers the call rule")
    }

    func testUnreadableProcessListIsNotACall() {
        XCTAssertFalse(CallActivity.otherCaptureActive(processes: [], ownPID: 100),
                       "No rows means the normal start path, never a guess")
    }

    func testOtherCapturingBundlesNamesTheCallApp() {
        let rows = [row(100, "com.whoansi.habla", input: true),
                    row(200, "com.apple.FaceTime", input: true),
                    row(300, nil, input: true),
                    row(400, "com.spotify.client", input: false)]
        XCTAssertEqual(CallActivity.otherCapturingBundles(processes: rows, ownPID: 100),
                       ["com.apple.FaceTime", "pid 300"],
                       "Name each other capturing app; fall back to the pid")
    }

    // MARK: Plan

    func testPlanDuringCallCapturesDirectAndLeavesPlaybackAlone() {
        let plan = CallActivity.plan(otherCaptureActive: true)
        XCTAssertTrue(plan.preferDirectCapture,
                      "A shared mic must bind the device with the bare HAL unit first")
        XCTAssertTrue(plan.suppressPlaybackInterference,
                      "No media key and no muffle while a call is live")
    }

    func testPlanWithoutCallKeepsNormalStart() {
        let plan = CallActivity.plan(otherCaptureActive: false)
        XCTAssertFalse(plan.preferDirectCapture)
        XCTAssertFalse(plan.suppressPlaybackInterference)
    }
}
