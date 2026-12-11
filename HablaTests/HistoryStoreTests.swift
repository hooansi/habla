import XCTest
@testable import Habla

@MainActor
final class HistoryStoreTests: XCTestCase {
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

    private func record(_ text: String) -> DictationRecord {
        DictationRecord(date: Date(), rawText: text, finalText: text, modeName: "Raw",
                        durationSeconds: 1, appName: "App", appBundleID: nil,
                        localeIdentifier: "en_US", usedAI: false)
    }

    func testRetentionLast100KeepsNewest() {
        let store = HistoryStore()
        store.applyRetention(.last100)
        for i in 0..<150 { store.add(record("t\(i)")) }
        XCTAssertEqual(store.records.count, 100)
        XCTAssertEqual(store.records.first?.finalText, "t149")
    }

    func testRetentionOffDropsAdds() {
        let store = HistoryStore()
        store.applyRetention(.off)
        store.add(record("x"))
        XCTAssertTrue(store.records.isEmpty)
    }

    func testSessionOnlyKeepsInMemoryButNotOnDisk() {
        let store = HistoryStore()
        store.applyRetention(.sessionOnly)
        store.add(record("x"))
        XCTAssertEqual(store.records.count, 1)
        // sessionOnly leaves nothing meaningful on disk (an empty array) for the next launch.
        XCTAssertTrue((Persistence.load([DictationRecord].self, from: "history.json") ?? []).isEmpty)
    }

    func testSearch() {
        let store = HistoryStore()
        store.add(record("Hello world"))
        store.add(record("Goodbye"))
        XCTAssertEqual(store.search("hello").count, 1)
        XCTAssertEqual(store.search("").count, 2)
    }

    func testRemoveKeepingAudioAndRestore() {
        let store = HistoryStore()
        let older = record("older")
        var newer = record("newer")
        newer.date = older.date.addingTimeInterval(60)
        store.add(older)
        store.add(newer)
        // Records sit newest first.
        XCTAssertEqual(store.records.map(\.finalText), ["newer", "older"])

        let removed = store.removeKeepingAudio(older)
        XCTAssertEqual(removed?.id, older.id)
        XCTAssertEqual(store.records.map(\.finalText), ["newer"])

        // Undo puts it back after the newer record, by date.
        store.restore(older)
        XCTAssertEqual(store.records.map(\.finalText), ["newer", "older"])

        // A second restore and a remove of an unknown record are no-ops.
        store.restore(older)
        XCTAssertEqual(store.records.count, 2)
        XCTAssertNil(store.removeKeepingAudio(record("ghost")))
        XCTAssertEqual(store.records.count, 2)
    }

    func testCommitDeleteRemovesAudioKeptForUndo() throws {
        let store = HistoryStore()
        var rec = record("with tone")
        rec.audioFileName = "tone-test.caf"
        store.add(rec)
        let url = AudioStore.url(for: "tone-test.caf")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)

        // Undoable delete: the record goes, the audio stays.
        let removed = try XCTUnwrap(store.removeKeepingAudio(rec))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

        // Commit: now the audio goes too.
        store.commitDelete(removed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testTotalWords() {
        let store = HistoryStore()
        store.add(record("a b c"))
        store.add(record("one two"))
        XCTAssertEqual(store.totalWords, 5)
    }
}
