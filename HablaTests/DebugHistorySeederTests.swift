import XCTest
@testable import Habla

@MainActor
final class DebugHistorySeederTests: XCTestCase {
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

    func testMakeRecordsReturnsNewestFirstWithUniqueIDs() {
        let now = Date()
        let records = DebugHistorySeeder.makeRecords(count: 5, now: now)

        XCTAssertEqual(records.count, 5)
        XCTAssertEqual(Set(records.map(\.id)).count, 5)
        XCTAssertTrue(records.allSatisfy { !$0.finalText.isEmpty })
        // Newest first: each date is later than the next one.
        for pair in zip(records, records.dropFirst()) {
            XCTAssertGreaterThan(pair.0.date, pair.1.date)
        }
        XCTAssertEqual(records.first?.date, now)
    }

    func testMakeRecordsClampsCount() {
        XCTAssertTrue(DebugHistorySeeder.makeRecords(count: 0).isEmpty)
        XCTAssertTrue(DebugHistorySeeder.makeRecords(count: -3).isEmpty)
        XCTAssertEqual(DebugHistorySeeder.makeRecords(count: 500).count, 50)
    }

    func testSeededRecordsLandNewestFirstInStore() {
        let store = HistoryStore()
        let now = Date()
        let inserted = DebugHistorySeeder.seed(count: 4, into: store, now: now)

        XCTAssertEqual(inserted, 4)
        XCTAssertEqual(store.records.map(\.finalText),
                       DebugHistorySeeder.makeRecords(count: 4, now: now).map(\.finalText))
        XCTAssertEqual(store.records.first?.finalText, DebugHistorySeeder.texts[0])
    }

    func testMakeRecordsRepeatsTextsWithSuffixAfterFirstCycle() {
        let records = DebugHistorySeeder.makeRecords(count: 10, now: Date())

        XCTAssertEqual(records[8].finalText, DebugHistorySeeder.texts[0] + " (2)")
        XCTAssertEqual(records[9].finalText, DebugHistorySeeder.texts[1] + " (2)")
        XCTAssertEqual(Set(records.map(\.finalText)).count, 10)
    }

    func testMakeRecordsClampsAtUpperBoundary() {
        XCTAssertEqual(DebugHistorySeeder.makeRecords(count: 50).count, 50)
        XCTAssertEqual(DebugHistorySeeder.makeRecords(count: 51).count, 50)
    }

    func testCountFallsBackToDefaultForNonNumericText() {
        XCTAssertEqual(DebugHistorySeeder.count(from: nil), DebugHistorySeeder.defaultCount)
        XCTAssertEqual(DebugHistorySeeder.count(from: ""), DebugHistorySeeder.defaultCount)
        XCTAssertEqual(DebugHistorySeeder.count(from: "abc"), DebugHistorySeeder.defaultCount)
        XCTAssertEqual(DebugHistorySeeder.count(from: "0"), 0)
        XCTAssertEqual(DebugHistorySeeder.count(from: "12"), 12)
    }

    func testSeededRecordsAreDroppedWhenRetentionOff() {
        let store = HistoryStore()
        store.applyRetention(.off)

        XCTAssertEqual(DebugHistorySeeder.seed(count: 4, into: store), 0)
        XCTAssertTrue(store.records.isEmpty)
    }

    func testSeededRecordsStayInMemoryWhenSessionOnly() {
        let store = HistoryStore()
        store.applyRetention(.sessionOnly)

        XCTAssertEqual(DebugHistorySeeder.seed(count: 3, into: store), 3)
        XCTAssertEqual(store.records.count, 3)
        XCTAssertTrue((Persistence.load([DictationRecord].self, from: "history.json") ?? []).isEmpty)
    }
}
