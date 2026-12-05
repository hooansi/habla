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
    func testPinnedThemeThroughTintMechanism() {
        let suite = "com.whoansi.habla.accent-tests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        // Load pins each style to Custom and each hex to the fixed picks.
        XCTAssertEqual(settings.panelTintStyle, .custom)
        XCTAssertEqual(settings.waveColorStyle, .custom)
        XCTAssertEqual(settings.panelTint?.hexString, "#0F0F0F")
        XCTAssertEqual(settings.quickEditTint?.hexString, "#0F0F0F")
        XCTAssertEqual(settings.waveTint?.hexString, "#9E9E9E")
        XCTAssertEqual(settings.waveStyle.tint?.hexString, "#9E9E9E")
        XCTAssertEqual(settings.quickEditWaveStyle.tint?.hexString, "#9E9E9E")
        XCTAssertFalse(settings.waveStyle.rainbow)
        XCTAssertFalse(settings.quickEditWaveStyle.rainbow)
        XCTAssertFalse(settings.waveIsRGB)

        // The tint mechanism still reads storage. No user control writes it.
        settings.waveColorHex = "#0000FF"
        XCTAssertEqual(settings.waveTint?.hexString, "#0000FF")

        // A fresh load pins the stored values again.
        let reloaded = AppSettings(defaults: defaults)
        XCTAssertEqual(reloaded.panelTintHex, "#0F0F0F")
        XCTAssertEqual(reloaded.waveColorHex, "#9E9E9E")
        XCTAssertEqual(reloaded.quickEditTintHex, "#0F0F0F")
        XCTAssertEqual(reloaded.quickEditWaveColorHex, "#9E9E9E")
        XCTAssertEqual(reloaded.panelTint?.hexString, "#0F0F0F")
        XCTAssertEqual(reloaded.waveTint?.hexString, "#9E9E9E")
    }
}
