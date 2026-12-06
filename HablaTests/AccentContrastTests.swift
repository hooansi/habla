import XCTest
import SwiftUI
import AppKit
@testable import Habla

final class AccentContrastTests: XCTestCase {

    func testReadableForegroundOnProminentFills() {
        XCTAssertEqual(Color.black.readableForeground.hexString, "#FFFFFF")
        XCTAssertEqual(Color.white.readableForeground.hexString, "#000000")
        XCTAssertEqual((Color(hexString: "#0A84FF")!).readableForeground.hexString, "#FFFFFF")
        XCTAssertEqual((Color(hexString: "#FFD60A")!).readableForeground.hexString, "#000000")
    }

    private func resolvedLuminance(_ name: String, dark: Bool) throws -> Double {
        let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
        var luminance: Double?
        appearance.performAsCurrentDrawingAppearance {
            guard let ns = NSColor(named: name)?.usingColorSpace(.sRGB) else { return }
            luminance = Color(red: Double(ns.redComponent), green: Double(ns.greenComponent),
                              blue: Double(ns.blueComponent)).relativeLuminance
        }
        return try XCTUnwrap(luminance)
    }

    func testProminentPairKeepsContrastInBothModes() throws {
        for dark in [false, true] {
            let fill = try resolvedLuminance("ProminentFill", dark: dark)
            let onFill = try resolvedLuminance("OnProminentFill", dark: dark)
            XCTAssertGreaterThanOrEqual(Color.contrastRatio(luminance: fill, luminance: onFill), 4.5)
        }
        // The fill flips with the mode. The label color flips against it.
        XCTAssertLessThan(try resolvedLuminance("ProminentFill", dark: false), 0.05)
        XCTAssertGreaterThan(try resolvedLuminance("ProminentFill", dark: true), 0.95)
        XCTAssertGreaterThan(try resolvedLuminance("OnProminentFill", dark: false), 0.95)
        XCTAssertLessThan(try resolvedLuminance("OnProminentFill", dark: true), 0.05)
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
