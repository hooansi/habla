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
    func testFixedThemeIgnoresStoredColors() {
        let suite = "com.whoansi.habla.accent-tests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        // Write bright colors to every stored color field. The fixed theme must
        // ignore all of them.
        settings.accentColorHex = "#FF0000"
        settings.panelTintHex = "#00FF00"
        settings.waveColorHex = "#0000FF"
        settings.quickEditTintHex = "#FF00FF"
        settings.quickEditWaveColorHex = "#FFFF00"
        settings.visualizerColorHex = "#00FFFF"

        // The pop-up background is fixed near-black.
        XCTAssertEqual(settings.panelTint?.hexString, "#0F0F0F")
        XCTAssertEqual(settings.quickEditTint?.hexString, "#0F0F0F")
        // The wave is fixed grey, with no spectrum cycle.
        XCTAssertEqual(settings.waveTint?.hexString, "#9E9E9E")
        XCTAssertEqual(settings.waveStyle.tint?.hexString, "#9E9E9E")
        XCTAssertEqual(settings.quickEditWaveStyle.tint?.hexString, "#9E9E9E")
        XCTAssertFalse(settings.waveStyle.rainbow)
        XCTAssertFalse(settings.quickEditWaveStyle.rainbow)
        XCTAssertFalse(settings.waveIsRGB)
        // A fresh load forces the stored values to the fixed form.
        let reloaded = AppSettings(defaults: defaults)
        XCTAssertEqual(reloaded.panelTintHex, "#0F0F0F")
        XCTAssertEqual(reloaded.waveColorHex, "#9E9E9E")
        XCTAssertEqual(reloaded.quickEditTintHex, "#0F0F0F")
        XCTAssertEqual(reloaded.quickEditWaveColorHex, "#9E9E9E")
    }
}
