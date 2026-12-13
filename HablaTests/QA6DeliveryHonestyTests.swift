import XCTest
@testable import Habla

/// QA round 6 delivery-honesty regressions:
///
/// - M1: `insertlast` pasted the text into TextEdit and Terminal (the
///   document changed, diag read `insert: paste (AXTrusted=true)`), yet
///   the History record kept outcome `copied to clipboard`. The record
///   was born clipboard-only; the re-insert paths (`insertIntoLastApp`,
///   History Insert) delivered successfully but never re-mapped the
///   outcome, so History underclaimed forever. Fix: re-insert paths map
///   the outcome from the actual delivery of THAT insert - an inserted
///   delivery records pasted/typed, a copied delivery records copied.
///   The QA4 #100 direction holds: never record delivered when the
///   delivery only copied.
///
/// - M2: a recorder start throw (`kAUStartIO` in the lane, three times)
///   left the Utility scratchpad showing a clean Ready state with no
///   error. The error phase auto-cleared after 4 s, the scratchpad card
///   never rendered it, and the raw message named no retry. Fix: start
///   failures map to an honest message that names the microphone and
///   the retry, stay visible until the next attempt, and show inline
///   in the scratchpad card.
final class QA6DeliveryHonestyTests: XCTestCase {

    // MARK: M1 re-insert outcome mapping

    func testReinsertOutcomeFollowsActualDelivery() {
        XCTAssertEqual(DictationController.reinsertOutcomeString(.inserted, method: .paste), "pasted",
                       "a re-insert that landed must stop underclaiming as copied (QA6 M1)")
        XCTAssertEqual(DictationController.reinsertOutcomeString(.inserted, method: .type), "typed")
        XCTAssertEqual(DictationController.reinsertOutcomeString(.copied, method: .paste), "copied to clipboard",
                       "a re-insert that only copied must never record as pasted (QA4 #100)")
        XCTAssertEqual(DictationController.reinsertOutcomeString(.copied, method: .clipboardOnly), "copied to clipboard")
        XCTAssertEqual(DictationController.reinsertOutcomeString(.copiedNoPasteTarget, method: .paste),
                       "failed: no paste target, copied instead")
    }

    // MARK: M2 start-failure message

    func testRecorderStartFailureNamesMicrophoneAndRetry() {
        let message = DictationController.startFailureMessage(failedAtRecorder: true,
                                                              rawMessage: "The operation couldn't be completed. (kAUStartIO)")
        XCTAssertTrue(message.lowercased().contains("microphone"),
                      "the failure must name the microphone, got: \(message)")
        XCTAssertTrue(message.lowercased().contains("try again"),
                      "the failure must name the retry path, got: \(message)")
    }

    func testSessionArmFailureKeepsItsHonestMessage() {
        // The arm-timeout message already names the permission and the
        // retry; mapping must not bury it under the recorder wording.
        let raw = "The microphone or speech engine didn't start. Check the Microphone permission in System Settings > Privacy, then try again."
        XCTAssertEqual(DictationController.startFailureMessage(failedAtRecorder: false, rawMessage: raw), raw)
    }
}
