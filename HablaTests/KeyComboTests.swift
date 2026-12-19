import XCTest
import AppKit
@testable import Habla

final class KeyComboTests: XCTestCase {
    func testDefaultDisplayString() {
        XCTAssertEqual(KeyCombo.default.displayString, "⌃ + ⌥ + Space")
    }

    func testGlyphOrderIsStableRegardlessOfOrValueOrder() {
        let combo = KeyCombo(keyCode: 0,
                             modifiers: KeyCombo.cmd | KeyCombo.shift | KeyCombo.option | KeyCombo.control)
        XCTAssertEqual(combo.displayString, "⌃ + ⌥ + ⇧ + ⌘ + A")
    }

    func testBareModifierAndBareKey() {
        XCTAssertEqual(KeyCombo(keyCode: 63, modifiers: KeyCombo.fn).displayString, "🌐")
        XCTAssertEqual(KeyCombo(keyCode: 49, modifiers: 0).displayString, "Space")
        XCTAssertEqual(KeyCombo(keyCode: 49, modifiers: KeyCombo.option).displayString, "⌥ + Space")
    }

    func testKeyNames() {
        XCTAssertEqual(KeyCombo.keyName(for: 0), "A")
        XCTAssertEqual(KeyCombo.keyName(for: 36), "Return")
        XCTAssertEqual(KeyCombo.keyName(for: 49), "Space")
        XCTAssertEqual(KeyCombo.keyName(for: 999), "Key 999")
    }

    func testJSONRoundTrip() throws {
        let combo = KeyCombo(keyCode: 49, modifiers: KeyCombo.control | KeyCombo.option)
        let data = try JSONEncoder().encode(combo)
        let decoded = try JSONDecoder().decode(KeyCombo.self, from: data)
        XCTAssertEqual(decoded, combo)
    }
}

final class TriggerChordCaptureTests: XCTestCase {
    private let optionSpace = PrimaryTriggerKey.chord(keyCode: 49, modifiers: KeyCombo.option)
    private let fourModifiers = KeyCombo.control | KeyCombo.option | KeyCombo.shift | KeyCombo.cmd

    func testOptionThenSpaceCommitsTheChord() {
        var capture = TriggerChordCapture()
        let preview = capture.handleFlags(keyCode: 61, modifierDown: true, carbonModifiers: KeyCombo.option)
        XCTAssertEqual(preview, .preview("Right \u{2325}\u{2026}"))
        let committed = capture.handleKeyDown(keyCode: 49, carbonModifiers: KeyCombo.option)
        XCTAssertEqual(committed, .commit(optionSpace))
    }

    func testBareRightCommandCommitsOnRelease() {
        var capture = TriggerChordCapture()
        _ = capture.handleFlags(keyCode: 54, modifierDown: true, carbonModifiers: KeyCombo.cmd)
        let released = capture.handleFlags(keyCode: 54, modifierDown: false, carbonModifiers: 0)
        XCTAssertEqual(released, .commit(.rightCommand))
    }

    func testEveryModifierIsKept() {
        var capture = TriggerChordCapture()
        let committed = capture.handleKeyDown(keyCode: 0, carbonModifiers: fourModifiers)
        XCTAssertEqual(committed, .commit(.chord(keyCode: 0, modifiers: fourModifiers)))
        if case .commit(let key) = committed {
            XCTAssertEqual(key.label, "\u{2303} + \u{2325} + \u{21E7} + \u{2318} + A")
        }
    }

    func testBareKeyStillCommits() {
        var capture = TriggerChordCapture()
        XCTAssertEqual(capture.handleKeyDown(keyCode: 49, carbonModifiers: 0), .commit(.custom(49)))
    }

    func testEscapeCancels() {
        var capture = TriggerChordCapture()
        XCTAssertEqual(capture.handleKeyDown(keyCode: 53, carbonModifiers: KeyCombo.option), .cancel)
    }

    func testBareLeftCommandCommitsOnRelease() {
        var capture = TriggerChordCapture()
        _ = capture.handleFlags(keyCode: 55, modifierDown: true, carbonModifiers: KeyCombo.cmd)
        let released = capture.handleFlags(keyCode: 55, modifierDown: false, carbonModifiers: 0)
        XCTAssertEqual(released, .commit(.leftCommand))
    }

    func testBareLeftShiftCommitsOnRelease() {
        var capture = TriggerChordCapture()
        _ = capture.handleFlags(keyCode: 56, modifierDown: true, carbonModifiers: KeyCombo.shift)
        let released = capture.handleFlags(keyCode: 56, modifierDown: false, carbonModifiers: 0)
        XCTAssertEqual(released, .commit(.leftShift))
    }

    func testCapsLockCommitsImmediately() {
        var capture = TriggerChordCapture()
        XCTAssertEqual(capture.handleFlags(keyCode: 57, modifierDown: true, carbonModifiers: 0), .commit(.capsLock))
    }

    func testChordRoundTrip() throws {
        let key = optionSpace
        let data = try JSONEncoder().encode(key)
        let decoded = try JSONDecoder().decode(PrimaryTriggerKey.self, from: data)
        XCTAssertEqual(decoded, key)
        XCTAssertEqual(decoded.label, "\u{2325} + Space")
        XCTAssertEqual(PrimaryTriggerKey.rightCommand.hotkeyCombo, nil)
        XCTAssertFalse(key.watchesThroughAccessibility)
    }

    func testSavedRightCommandStillDecodes() throws {
        let data = Data("\"rightCommand\"".utf8)
        let decoded = try JSONDecoder().decode(PrimaryTriggerKey.self, from: data)
        XCTAssertEqual(decoded, .rightCommand)
    }
}

/// QA bug: arming a HotkeyRecorderField must stand the live triggers down (the
/// KeyRecorderHub path already posts recordingBegan; RecorderNSView never did, so
/// Ctrl+Option+Space started a dictation instead of recording), and Esc must disarm
/// the field cleanly with the matching recordingEnded.
final class RecorderStandDownTests: XCTestCase {
    private func mouseEvent() throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero,
                                         modifierFlags: [], timestamp: 0, windowNumber: 0,
                                         context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    private func keyEvent(keyCode: UInt16, flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                       timestamp: 0, windowNumber: 0, context: nil,
                                       characters: "x", charactersIgnoringModifiers: "x",
                                       isARepeat: false, keyCode: keyCode))
    }

    func testArmingPostsBeganAndEscapeDisarmsWithEnded() throws {
        let view = RecorderNSView(frame: NSRect(x: 0, y: 0, width: 156, height: 24))
        let click = try mouseEvent()
        defer { if view.isRecording { view.mouseDown(with: click) } }

        let began = expectation(forNotification: KeyRecorderHub.recordingBegan, object: nil)
        view.mouseDown(with: click)
        XCTAssertTrue(view.isRecording, "click did not arm the recorder")
        wait(for: [began], timeout: 2)

        let ended = expectation(forNotification: KeyRecorderHub.recordingEnded, object: nil)
        view.keyDown(with: try keyEvent(keyCode: 53, flags: []))   // Esc
        XCTAssertFalse(view.isRecording, "Esc did not disarm the recorder")
        wait(for: [ended], timeout: 2)
    }

    func testDictationComboIsRecordedWhileArmed() throws {
        let view = RecorderNSView(frame: NSRect(x: 0, y: 0, width: 156, height: 24))
        let click = try mouseEvent()
        defer { if view.isRecording { view.mouseDown(with: click) } }
        var recorded: KeyCombo?
        view.onChange = { recorded = $0 }

        view.mouseDown(with: click)
        XCTAssertTrue(view.isRecording)
        // Ctrl+Option+Space (keyCode 49): the live backup hotkey must reach the field.
        view.keyDown(with: try keyEvent(keyCode: 49, flags: [.control, .option]))
        XCTAssertEqual(recorded, KeyCombo(keyCode: 49, modifiers: KeyCombo.control | KeyCombo.option))
        XCTAssertFalse(view.isRecording, "recording a combo must disarm the field")
    }
}

final class DigitKeyTapTests: XCTestCase {
    // Rows: keycode, flags, held trigger modifiers, selected digit. Nil goes to the
    // focused app. Keycode 49 is Space: it always passes, so hand typing always works.
    func testDigitSelection() {
        let cases: [(Int64, CGEventFlags, CGEventFlags, Int?)] = [
            (49, [], [], nil), (49, [.maskAlternate], [.maskAlternate], nil),
            (18, [], [], 1), (25, [], [], 9),
            (18, [.maskCommand], [], nil), (18, [.maskShift], [], nil),
            (19, [.maskAlternate], [.maskAlternate], 2),
            (19, [.maskAlternate, .maskShift], [.maskAlternate], nil),
            (0, [], [], nil), (36, [], [], nil), (51, [], [], nil),
        ]
        for (keyCode, flags, held, expected) in cases {
            XCTAssertEqual(DigitKeyTap.digit(forKeyCode: keyCode, flags: flags, heldModifiers: held),
                           expected, "keyCode \(keyCode)")
        }
    }
}
