import XCTest
import SwiftUI
@testable import YapToText

final class AccentContrastTests: XCTestCase {

    func testReadableForegroundOnProminentFills() {
        XCTAssertEqual(Color.black.readableForeground.hexString, "#FFFFFF")
        XCTAssertEqual(Color.white.readableForeground.hexString, "#000000")
        XCTAssertEqual((Color(hexString: "#0A84FF")!).readableForeground.hexString, "#FFFFFF")
        XCTAssertEqual((Color(hexString: "#FFD60A")!).readableForeground.hexString, "#000000")
    }

    @MainActor
    func testCustomAccentStaysExactForConfiguredSurfaces() {
        let suite = "com.whoansi.habla.accent-tests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        settings.accentColorHex = "#000000"
        XCTAssertEqual(settings.customAccent?.hexString, "#000000")

        settings.waveColorStyle = .accent
        XCTAssertEqual(settings.waveTint?.hexString, "#000000")
        XCTAssertEqual(settings.waveStyle.tint?.hexString, "#000000")

        settings.accentColorHex = nil
        XCTAssertNil(settings.customAccent)
        XCTAssertNil(settings.waveTint)
    }
}
