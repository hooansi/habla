import XCTest

/// The History and Home mode pill must hug a short name such as Clean Up.
/// A fixed max width made every pill the same wide capsule.
final class ModePillWidthTests: XCTestCase {

    func testModePillHugsTheNameAndStillCapsALongName() throws {
        let row = try source("Habla/UI/DictationRow.swift")
        XCTAssertTrue(row.contains("ViewThatFits(in: .horizontal)"),
                      "the mode pill must hug a short name")
        XCTAssertTrue(row.contains("modeNamePill.frame(width: 160)"),
                      "a long mode name must still cap at 160 points")
        XCTAssertFalse(row.contains(".frame(maxWidth: 160)\n                .padding(.horizontal, 8)"),
                       "the mode pill must not stretch a short name to 160 points")
        XCTAssertTrue(row.contains("Text(record.modeName)"),
                      "the pill still shows the record mode name")
    }

    private func source(_ relative: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(relative)
        return try String(contentsOf: url, encoding: .utf8)
    }
}
