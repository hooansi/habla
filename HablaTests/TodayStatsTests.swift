import XCTest
@testable import Habla

/// Pin the Today tile math: today's records only, mock formulas.
final class TodayStatsTests: XCTestCase {

    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal
    }
    /// 2026-12-07 15:00 UTC.
    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 15))!
    }
    private func record(daysAgo: Int, hour: Int = 10, words: Int, seconds: Double) -> DictationRecord {
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: now)!
        let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
        return DictationRecord(date: date, rawText: "", finalText: Array(repeating: "word", count: words).joined(separator: " "),
                               modeName: "Auto", durationSeconds: seconds,
                               localeIdentifier: "en", usedAI: false)
    }

    func testMockNumbers() {
        // The mock's own day: 2,847 words, 18m 24s speaking, pace 155, saved 53.
        // Split across two dictations to prove the sums.
        let stats = TodayStats(records: [record(daysAgo: 0, words: 2000, seconds: 774),
                                         record(daysAgo: 0, hour: 12, words: 847, seconds: 330)],
                               now: now, calendar: calendar)
        XCTAssertEqual(stats.words, 2847)
        XCTAssertEqual(stats.dictations, 2)
        XCTAssertEqual(stats.speakingMinutes, 18)
        XCTAssertEqual(stats.speakingSeconds, 24)
        XCTAssertEqual(stats.paceWPM, 155)
        XCTAssertEqual(stats.savedMinutes, 53)
    }

    func testOnlyTodayCounts() {
        let stats = TodayStats(records: [record(daysAgo: 1, words: 900, seconds: 600),
                                         record(daysAgo: 0, words: 100, seconds: 60)],
                               now: now, calendar: calendar)
        XCTAssertEqual(stats.words, 100)
        XCTAssertEqual(stats.dictations, 1)
    }

    func testEmptyDay() {
        let stats = TodayStats(records: [], now: now, calendar: calendar)
        XCTAssertEqual(stats, TodayStats(records: [], now: now, calendar: calendar))
        XCTAssertEqual(stats.words, 0)
        XCTAssertEqual(stats.paceWPM, 0)
        XCTAssertEqual(stats.savedMinutes, 0)
    }

    func testSavedNeverNegative() {
        // Ten words in ten minutes: slower than typing. Saved clamps to zero.
        let stats = TodayStats(records: [record(daysAgo: 0, words: 10, seconds: 600)],
                               now: now, calendar: calendar)
        XCTAssertEqual(stats.savedMinutes, 0)
        XCTAssertEqual(stats.paceWPM, 1)
    }
}
