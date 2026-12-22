import XCTest
@testable import Habla

@MainActor
final class PendingDeleteTests: XCTestCase {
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

    /// Fixed clock: record dates are seconds from a shared base.
    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    private func record(_ text: String, at offset: TimeInterval = 0, audio: String? = nil) -> DictationRecord {
        var rec = DictationRecord(date: base.addingTimeInterval(offset), rawText: text, finalText: text,
                                  modeName: "Raw", durationSeconds: 1, appName: "App",
                                  appBundleID: nil, localeIdentifier: "en_US", usedAI: false)
        rec.audioFileName = audio
        return rec
    }

    private func storeWithRecords(_ records: [DictationRecord], window: Duration = .seconds(60)) -> HistoryStore {
        let store = HistoryStore()
        store.undoWindow = window
        // store.add puts each record at the front; add oldest first.
        for record in records.reversed() { store.add(record) }
        return store
    }

    private func writeAudio(_ fileName: String) throws {
        let url = AudioStore.url(for: fileName)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
    }

    func testDeleteWithUndoRemovesRecordKeepsAudioAndUndoRestores() throws {
        let rec = record("with tone", audio: "pending-tone.caf")
        let store = storeWithRecords([rec])
        try writeAudio("pending-tone.caf")

        XCTAssertTrue(store.deleteWithUndo(rec))
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertEqual(store.pendingDelete?.id, rec.id)
        XCTAssertTrue(AudioStore.exists("pending-tone.caf"))

        XCTAssertEqual(store.undoPendingDelete(), rec.id)
        XCTAssertEqual(store.records.map(\.id), [rec.id])
        XCTAssertNil(store.pendingDelete)
        XCTAssertTrue(AudioStore.exists("pending-tone.caf"))
    }

    func testUndoWindowExpiryCommitsAndDeletesAudio() async throws {
        let rec = record("expiring", audio: "pending-expiry.caf")
        let store = storeWithRecords([rec], window: .milliseconds(50))
        try writeAudio("pending-expiry.caf")

        XCTAssertTrue(store.deleteWithUndo(rec))
        try await Task.sleep(for: .milliseconds(300))

        XCTAssertNil(store.pendingDelete)
        XCTAssertFalse(AudioStore.exists("pending-expiry.caf"))
        XCTAssertNil(store.undoPendingDelete())
    }

    func testSecondDeleteSettlesFirst() throws {
        let first = record("first", at: 20, audio: "pending-first.caf")
        let second = record("second", at: 10, audio: "pending-second.caf")
        let store = storeWithRecords([first, second])
        try writeAudio("pending-first.caf")
        try writeAudio("pending-second.caf")

        XCTAssertTrue(store.deleteWithUndo(first))
        XCTAssertTrue(store.deleteWithUndo(second))

        XCTAssertFalse(AudioStore.exists("pending-first.caf"))
        XCTAssertTrue(AudioStore.exists("pending-second.caf"))
        XCTAssertEqual(store.pendingDelete?.id, second.id)
        XCTAssertTrue(store.records.isEmpty)

        // Only the newest delete can still be undone.
        XCTAssertEqual(store.undoPendingDelete(), second.id)
        XCTAssertEqual(store.records.map(\.id), [second.id])
    }

    func testCommitPendingDeleteEndsWindowImmediately() throws {
        let rec = record("dismissed", audio: "pending-dismiss.caf")
        let store = storeWithRecords([rec])
        try writeAudio("pending-dismiss.caf")

        XCTAssertTrue(store.deleteWithUndo(rec))
        store.commitPendingDelete()

        XCTAssertNil(store.pendingDelete)
        XCTAssertFalse(AudioStore.exists("pending-dismiss.caf"))
        XCTAssertNil(store.undoPendingDelete())
    }

    func testUndoAfterCommitIsANoOp() {
        let rec = record("gone")
        let store = storeWithRecords([rec])

        XCTAssertTrue(store.deleteWithUndo(rec))
        store.commitPendingDelete()

        XCTAssertNil(store.undoPendingDelete())
        XCTAssertTrue(store.records.isEmpty)
    }

    func testDeleteMissingRecordKeepsEarlierUndo() throws {
        let rec = record("kept", audio: "pending-kept.caf")
        let store = storeWithRecords([rec])
        try writeAudio("pending-kept.caf")
        XCTAssertTrue(store.deleteWithUndo(rec))

        // A delete for a record that is not in the store changes nothing:
        // the earlier pending delete and its audio survive.
        XCTAssertFalse(store.deleteWithUndo(record("ghost", at: 30)))
        XCTAssertEqual(store.pendingDelete?.id, rec.id)
        XCTAssertTrue(AudioStore.exists("pending-kept.caf"))

        XCTAssertEqual(store.undoPendingDelete(), rec.id)
        XCTAssertEqual(store.records.map(\.id), [rec.id])
    }

    func testClearAllCommitsPendingDelete() throws {
        let rec = record("cleared", audio: "pending-clear.caf")
        let store = storeWithRecords([rec, record("other", at: 10)])
        try writeAudio("pending-clear.caf")

        XCTAssertTrue(store.deleteWithUndo(rec))
        store.clear()

        XCTAssertNil(store.pendingDelete)
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertFalse(AudioStore.exists("pending-clear.caf"))
        XCTAssertNil(store.undoPendingDelete())
    }

    func testRestoreReturnsRecordToDateOrder() {
        let newest = record("newest", at: 30)
        let middle = record("middle", at: 20)
        let oldest = record("oldest", at: 10)
        let store = storeWithRecords([newest, middle, oldest])

        XCTAssertTrue(store.deleteWithUndo(middle))
        XCTAssertEqual(store.undoPendingDelete(), middle.id)
        XCTAssertEqual(store.records.map(\.id), [newest.id, middle.id, oldest.id])
    }

    func testRestorePlacesEqualDateRecordAfterPeers() {
        let peer = record("peer", at: 20)
        let sameDate = record("same date", at: 20)
        let store = storeWithRecords([sameDate, peer])

        XCTAssertTrue(store.deleteWithUndo(sameDate))
        XCTAssertEqual(store.undoPendingDelete(), sameDate.id)
        // restore inserts at the first strictly older record, so an
        // equal-date record lands after its same-date peers.
        XCTAssertEqual(store.records.map(\.id), [peer.id, sameDate.id])
    }

    func testNewDictationDuringUndoWindowStaysNewestAfterUndo() {
        let first = record("first", at: 30)
        let second = record("second", at: 20)
        let store = storeWithRecords([first, second])

        XCTAssertTrue(store.deleteWithUndo(first))
        let fresh = record("fresh", at: 40)
        store.add(fresh)

        XCTAssertEqual(store.undoPendingDelete(), first.id)
        XCTAssertEqual(store.records.map(\.id), [fresh.id, first.id, second.id])
    }
}
