import XCTest
@testable import Habla

/// QA19 M1: one undecodable history record wiped all history. The strict
/// whole-array decode failed, the store started empty, and the next
/// retention save overwrote the file with an empty array. Load must now
/// salvage valid records element-wise, quarantine-copy the original file
/// before any save overwrites it, and leave valid files untouched.
/// The same salvage pattern covers the sibling stores that shared the
/// identical all-or-nothing load-then-save wipe.
@MainActor
final class QA19HistorySalvageTests: XCTestCase {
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

    // MARK: Helpers

    private func record(_ text: String, modeID: UUID? = nil) -> DictationRecord {
        var record = DictationRecord(
            date: Date(timeIntervalSince1970: 1_700_000_000),
            rawText: "raw \(text)", finalText: text, modeName: "Raw",
            durationSeconds: 2.5, appName: "App", appBundleID: "com.example.app",
            localeIdentifier: "en_US", usedAI: true)
        record.modeID = modeID
        return record
    }

    /// Encode a value the way Persistence.save does, mutate the JSON, and
    /// write it as the seeded store file. Returns the seeded bytes.
    private func seedMutated<T: Encodable>(_ value: T, to name: String,
                                           mutate: (inout [Any]) -> Void) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(value)
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [Any])
        mutate(&object)
        let seeded = try JSONSerialization.data(
            withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try seeded.write(to: Persistence.url(name))
        return seeded
    }

    private func backupData(_ name: String) -> Data? {
        try? Data(contentsOf: Persistence.url(name + ".bak"))
    }

    // MARK: History

    func testMixedHistoryInvalidUUIDSalvagesValidRecords() throws {
        let modeID = UUID()
        let first = record("first", modeID: modeID)
        let bad = record("bad")
        let third = record("third")
        let seeded = try seedMutated([first, bad, third], to: "history.json") { array in
            var element = array[1] as! [String: Any]
            element["modeID"] = "not-a-uuid"
            array[1] = element
        }

        let store = HistoryStore()
        XCTAssertEqual(store.records.map(\.finalText), ["first", "third"],
                       "valid records survive in order; the invalid one is skipped")
        XCTAssertEqual(store.records.first?.id, first.id)
        XCTAssertEqual(store.records.first?.modeID, modeID)
        XCTAssertEqual(store.records.first?.rawText, "raw first")
        XCTAssertEqual(store.records.first?.appBundleID, "com.example.app")
        XCTAssertEqual(store.records.last?.id, third.id)
        XCTAssertEqual(backupData("history.json"), seeded,
                       "the original file is quarantine-copied before any save")

        // The retention save that used to wipe the file now writes survivors.
        store.applyRetention(.all)
        let onDisk = Persistence.load([DictationRecord].self, from: "history.json")
        XCTAssertEqual(onDisk?.map(\.finalText), ["first", "third"],
                       "the next save persists survivors, not an empty array")
        XCTAssertEqual(backupData("history.json"), seeded,
                       "the backup still holds the seeded original")
    }

    func testFullyCorruptHistoryQuarantinedAndStartsEmpty() throws {
        let seeded = Data("this is not json {".utf8)
        try seeded.write(to: Persistence.url("history.json"))

        let store = HistoryStore()
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertEqual(backupData("history.json"), seeded,
                       "a fully corrupt file is preserved before the empty start")

        store.applyRetention(.all)
        XCTAssertEqual(backupData("history.json"), seeded,
                       "the save after a corrupt load does not erase the backup")
        XCTAssertTrue((Persistence.load([DictationRecord].self, from: "history.json") ?? []).isEmpty)
    }

    func testNonArrayHistoryQuarantinedAndStartsEmpty() throws {
        let seeded = Data("{}".utf8)
        try seeded.write(to: Persistence.url("history.json"))

        let store = HistoryStore()
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertEqual(backupData("history.json"), seeded)
    }

    func testValidHistoryRoundTripsUnchangedWithNoBackup() {
        let store = HistoryStore()
        store.applyRetention(.all)
        store.add(record("keep me"))
        XCTAssertNil(backupData("history.json"),
                     "a valid file creates no quarantine backup")

        let reloaded = HistoryStore()
        XCTAssertEqual(reloaded.records.map(\.finalText), ["keep me"])
        XCTAssertNil(backupData("history.json"))
    }

    // MARK: Modes (top-level array, init saves at once)

    func testMixedModesInvalidUUIDSalvagesCustomAndEdits() throws {
        var edited = BuiltInModes.clean
        edited.name = "My Clean"
        let custom = Mode(name: "Custom A")
        let bad = Mode(name: "Bad Mode")
        let seeded = try seedMutated([custom, bad, edited], to: "modes.json") { array in
            var element = array[1] as! [String: Any]
            element["id"] = "not-a-uuid"
            array[1] = element
        }

        let store = ModeStore()
        XCTAssertEqual(store.mode(withID: BuiltInModes.clean.id)?.name, "My Clean",
                       "the edited built-in survives")
        XCTAssertEqual(store.customModes.map(\.id), [custom.id],
                       "the valid custom survives; only the invalid mode drops")
        XCTAssertEqual(backupData("modes.json"), seeded)
    }

    // MARK: User models (top-level array, init saves at once)

    func testMixedUserModelsInvalidKindSalvagesValidEntries() throws {
        func info(_ id: String, _ fileName: String) -> ModelInfo {
            ModelInfo(id: id, displayName: id, provider: "You", kind: .speech,
                      summary: "", languages: "en", sizeMB: 1, quality: 3,
                      downloadURL: nil, fileName: fileName, runtime: .whisperCpp,
                      license: "User provided")
        }
        let first = info("user-first", "first.bin")
        let bad = info("user-bad", "bad.bin")
        let third = info("user-third", "third.bin")
        for fileName in ["first.bin", "third.bin"] {
            try Data("x".utf8).write(to: Persistence.modelsDirectory
                .appendingPathComponent(fileName))
        }
        let seeded = try seedMutated([first, bad, third], to: "user-models.json") { array in
            var element = array[1] as! [String: Any]
            element["kind"] = "bogus-kind"
            array[1] = element
        }

        let store = UserModelStore()
        XCTAssertEqual(store.models.map(\.id), ["user-first", "user-third"],
                       "valid user models survive; only the invalid entry drops")
        XCTAssertEqual(backupData("user-models.json"), seeded)
    }

    // MARK: Commands (snapshot wrapper with a nested array)

    func testMixedCommandsInvalidUUIDSalvagesSnapshot() throws {
        let good1 = SpokenCommand(trigger: "alpha", output: "A", category: .snippet)
        let bad = SpokenCommand(trigger: "bravo", output: "B", category: .snippet)
        let good2 = SpokenCommand(trigger: "charlie", output: "C", category: .snippet)
        let snapshot = CommandStore.Snapshot(isEnabled: false, requireInsertPrefix: false,
                                             commands: [good1, bad, good2])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try encoder.encode(snapshot)) as? [String: Any])
        var commands = object["commands"] as! [[String: Any]]
        commands[1]["id"] = "not-a-uuid"
        object["commands"] = commands
        let seeded = try JSONSerialization.data(
            withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try seeded.write(to: Persistence.url("commands.json"))

        let store = CommandStore()
        XCTAssertFalse(store.isEnabled, "the salvaged scalar fields survive")
        XCTAssertFalse(store.requireInsertPrefix)
        XCTAssertEqual(store.commands.map(\.output), ["A", "C"],
                       "valid commands survive; only the invalid one drops")
        XCTAssertEqual(backupData("commands.json"), seeded)

        store.flush()
        let onDisk = Persistence.load(CommandStore.Snapshot.self, from: "commands.json")
        XCTAssertEqual(onDisk?.commands.map(\.output), ["A", "C"])
    }

    // MARK: Vocabulary (snapshot wrapper, dictionaries of replacements)

    func testMixedVocabularyBadReplacementSalvagesDictionary() throws {
        let dictID = UUID()
        let replacementID = UUID()
        let otherDictID = UUID()
        let json = """
        {
          "dictionaries": [
            {
              "id": "\(dictID.uuidString)", "name": "Work", "enabled": true,
              "replacements": [
                {"id": "\(replacementID.uuidString)", "from": "gm", "to": "General Motors",
                 "caseSensitive": false, "wholeWord": true},
                {"id": "not-a-uuid", "from": "bad", "to": "Bad",
                 "caseSensitive": false, "wholeWord": true}
              ]
            },
            {
              "id": "\(otherDictID.uuidString)", "name": "Medical", "enabled": true,
              "replacements": [
                {"id": "\(UUID().uuidString)", "from": "otc", "to": "over-the-counter",
                 "caseSensitive": false, "wholeWord": true}
              ]
            }
          ],
          "migratedMacOSFix": true,
          "learned": []
        }
        """
        let seeded = Data(json.utf8)
        // The directory exists because Persistence.url creates it.
        try seeded.write(to: Persistence.url("vocabulary.json"))

        let store = VocabularyStore()
        XCTAssertEqual(store.dictionaries.map(\.name), ["Work", "Medical"])
        XCTAssertEqual(store.dictionaries.first?.replacements.map(\.from), ["gm"],
                       "the valid replacement survives; only the invalid one drops")
        XCTAssertEqual(store.dictionaries.last?.replacements.map(\.from), ["otc"])
        XCTAssertEqual(backupData("vocabulary.json"), seeded)
    }

    // MARK: AI actions (snapshot wrapper with a nested array)

    func testMixedAIActionsInvalidUUIDSalvagesSnapshot() throws {
        let good1 = AIAction(name: "Good One", iconSystemName: "wand.and.stars",
                             instructions: "one")
        let bad = AIAction(name: "Bad One", iconSystemName: "wand.and.stars",
                           instructions: "two")
        let good2 = AIAction(name: "Good Two", iconSystemName: "wand.and.stars",
                             instructions: "three")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let snapshot = AIActionStore.Snapshot(actions: [good1, bad, good2])
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try encoder.encode(snapshot)) as? [String: Any])
        var actions = object["actions"] as! [[String: Any]]
        actions[1]["id"] = "not-a-uuid"
        object["actions"] = actions
        let corrupted = try JSONSerialization.data(
            withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try corrupted.write(to: Persistence.url("aiactions.json"))

        let store = AIActionStore()
        XCTAssertEqual(store.actions.map(\.name), ["Good One", "Good Two"],
                       "valid actions survive; only the invalid one drops")
        XCTAssertEqual(backupData("aiactions.json"), corrupted)
    }
}
