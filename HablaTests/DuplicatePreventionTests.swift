import XCTest
@testable import Habla

/// Duplicates must not be stored silently: a second mode/action/dictionary name,
/// vocabulary heard-phrase, or command trigger (case/whitespace-insensitive) is
/// rejected or given a distinct visible name. Regression tests for the QA pass
/// that created two "Clean Up" modes, duplicate vocabulary rows, duplicate
/// "shrug face" triggers, and repeated "New Action" names.
final class DuplicatePreventionTests: XCTestCase {
    override func setUp() {
        super.setUp()
        Persistence.overrideDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        if let dir = Persistence.overrideDirectory { try? FileManager.default.removeItem(at: dir) }
        Persistence.overrideDirectory = nil
        super.tearDown()
    }

    private func normalized(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
    }

    // MARK: Modes

    func testAddCustomModeWithBuiltInNameDoesNotStoreDuplicate() {
        let store = ModeStore()
        store.addCustomMode(Mode(name: "  clean UP "))
        let names = store.modes.map { normalized($0.name) }
        XCTAssertEqual(Set(names).count, names.count, "mode names must stay unique")
    }

    func testModeRenameToExistingNameIsRejected() {
        let store = ModeStore()
        let custom = Mode(name: "Scratch")
        store.addCustomMode(custom)
        var renamed = store.mode(withID: custom.id)!
        renamed.name = "Clean Up"
        store.update(renamed)
        XCTAssertEqual(store.mode(withID: custom.id)?.name, "Scratch")
    }

    func testModeRenameToOwnNameIsAllowed() {
        let store = ModeStore()
        var note = store.mode(withID: BuiltInModes.note.id)!
        note.summary = "changed summary"
        store.update(note)
        XCTAssertEqual(store.mode(withID: note.id)?.summary, "changed summary")
    }

    func testDuplicateModeTwiceGivesUniqueNames() {
        let store = ModeStore()
        _ = store.duplicate(BuiltInModes.email)
        _ = store.duplicate(BuiltInModes.email)
        let names = store.modes.map { normalized($0.name) }
        XCTAssertEqual(Set(names).count, names.count, "mode names must stay unique")
    }

    // MARK: AI actions

    func testNewActionTwiceGivesUniqueNames() {
        let store = AIActionStore()
        _ = store.add()
        _ = store.add()
        let names = store.actions.map { normalized($0.name) }
        XCTAssertEqual(Set(names).count, names.count, "action names must stay unique")
    }

    func testActionRenameToExistingNameIsRejected() {
        let store = AIActionStore()
        let added = store.add()
        var renamed = added
        renamed.name = " improve WRITING "
        store.update(renamed)
        XCTAssertEqual(store.action(withID: added.id)?.name, added.name)
    }

    // MARK: Vocabulary

    func testDuplicateReplacementInSameDictionaryIsRejected() {
        let store = VocabularyStore()
        let dict = store.dictionaries[0]
        let before = dict.replacements.count
        store.addReplacement(Replacement(from: "  IPHONE ", to: "iPhone"), to: dict.id)
        XCTAssertEqual(store.dictionaries[0].replacements.count, before)
    }

    func testReplacementEditToExistingHeardPhraseIsRejected() {
        let store = VocabularyStore()
        let dict = store.dictionaries[0]
        guard var first = store.dictionaries[0].replacements.first else {
            return XCTFail("starter replacements expected")
        }
        first.from = "ipad"
        store.updateReplacement(first, in: dict.id)
        XCTAssertNotEqual(store.dictionaries[0].replacements.first?.from, "ipad")
    }

    func testDictionaryRenameToExistingNameIsRejected() {
        let store = VocabularyStore()
        let second = store.addDictionary(name: "Work")
        store.rename(second, to: " general ")
        XCTAssertEqual(store.dictionaries.first { $0.id == second.id }?.name, "Work")
    }

    func testNewDictionaryTwiceGivesUniqueNames() {
        let store = VocabularyStore()
        _ = store.addDictionary(name: "New Dictionary")
        _ = store.addDictionary(name: "New Dictionary")
        let names = store.dictionaries.map { normalized($0.name) }
        XCTAssertEqual(Set(names).count, names.count, "dictionary names must stay unique")
    }

    // MARK: Voice commands

    func testCommandTriggerCollidingWithAnotherCommandIsRejected() {
        let store = CommandStore()
        guard var fire = store.commands.first(where: { $0.output == "🔥" }) else {
            return XCTFail("missing fire emoji default")
        }
        let original = fire.triggers
        fire.triggers = ["  SHRUG   FACE "]
        store.update(fire)
        XCTAssertEqual(store.commands.first { $0.id == fire.id }?.triggers, original)
    }

    func testDuplicateTriggersWithinOneCommandAreRejected() {
        let store = CommandStore()
        guard var fire = store.commands.first(where: { $0.output == "🔥" }) else {
            return XCTFail("missing fire emoji default")
        }
        let original = fire.triggers
        fire.triggers = ["flame emoji", "FLAME  EMOJI"]
        store.update(fire)
        XCTAssertEqual(store.commands.first { $0.id == fire.id }?.triggers, original)
    }

    // MARK: Feedback and return values

    func testModeRenameRejectionSetsMessageAndSuccessClearsIt() {
        let store = ModeStore()
        let custom = Mode(name: "Scratch")
        store.addCustomMode(custom)
        var renamed = store.mode(withID: custom.id)!
        renamed.name = "Clean Up"
        XCTAssertFalse(store.update(renamed))
        XCTAssertNotNil(store.validationMessage)
        renamed.name = "Tidy"
        XCTAssertTrue(store.update(renamed))
        XCTAssertNil(store.validationMessage)
    }

    func testAddCustomModeWithTakenNameReturnsDistinctStoredName() {
        let store = ModeStore()
        let stored = store.addCustomMode(Mode(name: "Clean Up"))
        XCTAssertEqual(stored.name, "Clean Up 2")
        XCTAssertEqual(store.mode(withID: stored.id)?.name, "Clean Up 2")
        XCTAssertNotNil(store.validationMessage)
    }

    func testActionAddReturnsNumberedNameOnRepeat() {
        let store = AIActionStore()
        let first = store.add()
        let second = store.add()
        XCTAssertEqual(first.name, "New Action")
        XCTAssertEqual(second.name, "New Action 2")
    }

    func testVocabularyAddReturnsFalseAndMessageOnDuplicate() {
        let store = VocabularyStore()
        let dict = store.dictionaries[0]
        XCTAssertFalse(store.addReplacement(Replacement(from: "iphone", to: "iPhone"), to: dict.id))
        XCTAssertNotNil(store.validationMessage)
        XCTAssertTrue(store.addReplacement(Replacement(from: "brand new", to: "Brand New"), to: dict.id))
        XCTAssertNil(store.validationMessage)
    }

    func testSameHeardPhraseInAnotherDictionaryIsAllowed() {
        let store = VocabularyStore()
        let work = store.addDictionary(name: "Work")
        XCTAssertTrue(store.addReplacement(Replacement(from: "iphone", to: "iPhone"), to: work.id))
    }

    func testCommandUpdateReturnsFalseAndMessageOnConflict() {
        let store = CommandStore()
        guard var fire = store.commands.first(where: { $0.output == "🔥" }) else {
            return XCTFail("missing fire emoji default")
        }
        fire.triggers = ["shrug face"]
        XCTAssertFalse(store.update(fire))
        XCTAssertNotNil(store.validationMessage)
        fire.triggers = ["flame emoji", "my flame"]
        XCTAssertTrue(store.update(fire))
        XCTAssertNil(store.validationMessage)
    }

    func testImportDropsDuplicateTriggersAndNotesCount() {
        let store = CommandStore()
        let snapshot = CommandStore.Snapshot(isEnabled: true, requireInsertPrefix: true, commands: [
            SpokenCommand(trigger: "shrug face", output: "A", category: .snippet),
            SpokenCommand(trigger: " SHRUG  FACE ", output: "B", category: .snippet),
        ])
        store.replaceAll(with: snapshot)
        let triggers = store.commands.flatMap(\.triggers)
        XCTAssertEqual(triggers.filter { normalized($0) == "shrug face" }.count, 1)
        XCTAssertNotNil(store.validationMessage)
    }

    func testDefaultCommandTriggersAreUnique() {
        var seen = Set<String>()
        for command in CommandStore.defaults {
            for trigger in command.triggers {
                let key = normalized(trigger)
                XCTAssertTrue(seen.insert(key).inserted, "duplicate default trigger: \(trigger)")
            }
        }
    }
}
