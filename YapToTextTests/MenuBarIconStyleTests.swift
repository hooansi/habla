import XCTest
@testable import YapToText

final class MenuBarIconStyleTests: XCTestCase {
    /// Settings saved before the rebrand store the default style as "capybara".
    /// That value must decode as .habla, not fail the whole settings snapshot.
    func testLegacyCapybaraValueDecodesAsHabla() throws {
        let decoded = try JSONDecoder().decode(MenuBarIconStyle.self, from: Data("\"capybara\"".utf8))
        XCTAssertEqual(decoded, .habla)
    }

    func testUnknownValueFallsBackToHabla() throws {
        let decoded = try JSONDecoder().decode(MenuBarIconStyle.self, from: Data("\"gone\"".utf8))
        XCTAssertEqual(decoded, .habla)
    }

    func testCurrentValuesRoundTrip() throws {
        for style in MenuBarIconStyle.allCases {
            let data = try JSONEncoder().encode(style)
            XCTAssertEqual(try JSONDecoder().decode(MenuBarIconStyle.self, from: data), style)
        }
        let habla = try JSONEncoder().encode(MenuBarIconStyle.habla)
        XCTAssertEqual(String(data: habla, encoding: .utf8), "\"habla\"")
    }
}
