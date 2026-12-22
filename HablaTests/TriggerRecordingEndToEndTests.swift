import XCTest
@testable import Habla

/// One recording session, from the keys the user presses to the value settings keep.
/// The legacy resolver is the old recorder: the first key wins, and modifiers on a
/// later key are dropped. It stays in this test so a regression back to that rule fails.
final class TriggerRecordingEndToEndTests: XCTestCase {
    private struct Press {
        enum Kind { case flags, keyDown }
        var kind: Kind
        var keyCode: UInt16
        var modifierDown = false
        var carbonModifiers: UInt32 = 0
    }

    /// The recorder before chords. A modifier press commits at once. A normal key
    /// commits as that key alone.
    private func legacyCommit(_ presses: [Press]) -> PrimaryTriggerKey? {
        for press in presses {
            if press.kind == .flags {
                if let picked = PrimaryTriggerKey.allCases.first(where: { $0.keyCode == press.keyCode }),
                   picked.keyCode == 57 || press.modifierDown {
                    return picked
                }
            } else {
                if press.keyCode == 53 { return nil }
                return .custom(press.keyCode)
            }
        }
        return nil
    }

    private func record(_ presses: [Press]) -> PrimaryTriggerKey? {
        var capture = TriggerChordCapture()
        for press in presses {
            let effect: TriggerChordCapture.Effect
            switch press.kind {
            case .flags:
                effect = capture.handleFlags(keyCode: press.keyCode,
                                              modifierDown: press.modifierDown,
                                              carbonModifiers: press.carbonModifiers)
            case .keyDown:
                effect = capture.handleKeyDown(keyCode: press.keyCode,
                                                carbonModifiers: press.carbonModifiers)
            }
            if case .commit(let key) = effect { return key }
            if case .cancel = effect { return nil }
        }
        return nil
    }

    func testOptionSpaceBeforeAndAfter() throws {
        let optionThenSpace = [
            Press(kind: .flags, keyCode: 61, modifierDown: true, carbonModifiers: KeyCombo.option),
            Press(kind: .keyDown, keyCode: 49, carbonModifiers: KeyCombo.option),
        ]
        let before = try XCTUnwrap(legacyCommit(optionThenSpace))
        let after = try XCTUnwrap(record(optionThenSpace))

        XCTAssertEqual(before, .rightOption)
        XCTAssertEqual(before.label, "Right \u{2325}")
        XCTAssertEqual(after, .chord(keyCode: 49, modifiers: KeyCombo.option))
        XCTAssertEqual(after.label, "\u{2325} + Space")
        XCTAssertNotEqual(before, after)

        let suite = "com.whoansi.habla.tests.chord.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        settings.primaryTriggerKey = after
        let reloaded = AppSettings(defaults: defaults)
        XCTAssertEqual(reloaded.primaryTriggerKey, after)
        XCTAssertEqual(reloaded.primaryTriggerKey.label, "\u{2325} + Space")
        XCTAssertEqual(reloaded.primaryTriggerKey.hotkeyCombo,
                       KeyCombo(keyCode: 49, modifiers: KeyCombo.option))
    }

    func testFourModifiersBeforeAndAfter() throws {
        let all = KeyCombo.control | KeyCombo.option | KeyCombo.shift | KeyCombo.cmd
        let presses = [
            Press(kind: .keyDown, keyCode: 0, carbonModifiers: all),
        ]
        let before = try XCTUnwrap(legacyCommit(presses))
        let after = try XCTUnwrap(record(presses))

        XCTAssertEqual(before, .custom(0))
        XCTAssertEqual(before.label, "A")
        XCTAssertEqual(after, .chord(keyCode: 0, modifiers: all))
        XCTAssertEqual(after.label, "\u{2303} + \u{2325} + \u{21E7} + \u{2318} + A")
        XCTAssertNotEqual(before, after)
    }

    func testBareRightCommandStillSaves() throws {
        let tap = [
            Press(kind: .flags, keyCode: 54, modifierDown: true, carbonModifiers: KeyCombo.cmd),
            Press(kind: .flags, keyCode: 54, modifierDown: false, carbonModifiers: 0),
        ]
        XCTAssertEqual(legacyCommit(tap), .rightCommand)
        XCTAssertEqual(record(tap), .rightCommand)
    }

    func testBareLeftCommandSaves() throws {
        let tap = [
            Press(kind: .flags, keyCode: 55, modifierDown: true, carbonModifiers: KeyCombo.cmd),
            Press(kind: .flags, keyCode: 55, modifierDown: false, carbonModifiers: 0),
        ]
        XCTAssertEqual(record(tap), .leftCommand)
        XCTAssertEqual(PrimaryTriggerKey.leftCommand.label, "Left \u{2318}")
        XCTAssertNil(PrimaryTriggerKey.leftCommand.hotkeyCombo)
    }

    func testChordRegistersBesideAnotherShortcut() {
        let optionSpace = KeyCombo(keyCode: 49, modifiers: KeyCombo.option)
        let longer = KeyCombo(keyCode: 80,
                              modifiers: KeyCombo.control | KeyCombo.option | KeyCombo.shift | KeyCombo.cmd)
        let first = HotkeyManager()
        let second = HotkeyManager()
        defer {
            first.unregister()
            second.unregister()
        }
        XCTAssertTrue(first.register(optionSpace), "Option-Space did not register")
        XCTAssertTrue(second.register(longer), "A second chord did not register beside Option-Space")
    }
}
