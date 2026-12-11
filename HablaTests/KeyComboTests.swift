import XCTest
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

    func testLeftCommandAloneDoesNotCommit() {
        var capture = TriggerChordCapture()
        let held = capture.handleFlags(keyCode: 55, modifierDown: false, carbonModifiers: KeyCombo.cmd)
        XCTAssertEqual(held, .preview("\u{2318}\u{2026}"))
        let released = capture.handleFlags(keyCode: 55, modifierDown: false, carbonModifiers: 0)
        XCTAssertEqual(released, .flash(TriggerChordCapture.hint))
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
