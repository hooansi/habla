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
        let records = DebugHistorySeeder.makeRecords(count: 4, now: Date())
        // The debug hook inserts oldest first; add() puts each record at the front.
        for record in records.reversed() { store.add(record) }

        XCTAssertEqual(store.records.map(\.id), records.map(\.id))
        XCTAssertEqual(store.records.first?.finalText, DebugHistorySeeder.texts[0])
    }
}
