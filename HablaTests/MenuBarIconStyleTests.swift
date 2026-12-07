import XCTest
import AppKit
@testable import Habla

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

    // MARK: Dot waveform mapping

    /// Silence reads as all zeros, so the icon sits at one flat centre row.
    func testDotWaveSilenceIsFlat() {
        let spectrum = [Float](repeating: 0.8, count: 26)
        let targets = MenuBarIcon.dotWaveTargets(spectrum: spectrum, level: 0, recording: true)
        XCTAssertEqual(targets.count, MenuBarIcon.dotWaveColumns)
        XCTAssertTrue(targets.allSatisfy { $0 == 0 })
        XCTAssertTrue(MenuBarIcon.dotHalfHeights(targets).allSatisfy { $0 == 0 })
    }

    /// A loud full spectrum fills every column to the maximum half-height.
    func testDotWaveLoudFullSpectrumFillsColumns() {
        let spectrum = [Float](repeating: 1, count: 26)
        let targets = MenuBarIcon.dotWaveTargets(spectrum: spectrum, level: 1, recording: true)
        XCTAssertEqual(MenuBarIcon.dotHalfHeights(targets),
                       [Int](repeating: MenuBarIcon.dotWaveMaxHalf, count: MenuBarIcon.dotWaveColumns))
    }

    /// A jagged spectrum gives jagged columns: peaks beside flat valleys.
    func testDotWaveJaggedSpectrumKeepsValleys() {
        var spectrum = [Float](repeating: 0, count: 26)
        spectrum[2] = 1; spectrum[3] = 1     // one loud pair -> one tall column
        spectrum[10] = 0.5; spectrum[11] = 0.5
        let heights = MenuBarIcon.dotHalfHeights(
            MenuBarIcon.dotWaveTargets(spectrum: spectrum, level: 0.6, recording: true))
        XCTAssertEqual(heights.count, 13)
        XCTAssertEqual(heights[1], MenuBarIcon.dotWaveMaxHalf)
        XCTAssertGreaterThan(heights[5], 0)
        XCTAssertLessThan(heights[5], heights[1])
        XCTAssertEqual(heights[0], 0)
        XCTAssertEqual(heights[12], 0)
    }

    /// A broad loud spectrum must not saturate into a solid block. Only the
    /// peak column reaches full height. Mid bands stay short. (A flat block
    /// is what a whitened spectrum gave before relative shaping.)
    func testDotWaveBroadSpectrumDoesNotSaturateToBlock() {
        var spectrum = [Float](repeating: 0.55, count: 26)
        spectrum[12] = 1; spectrum[13] = 1
        let heights = MenuBarIcon.dotHalfHeights(
            MenuBarIcon.dotWaveTargets(spectrum: spectrum, level: 0.7, recording: true))
        XCTAssertEqual(heights[6], MenuBarIcon.dotWaveMaxHalf)
        XCTAssertTrue(heights.enumerated().allSatisfy { i, h in i == 6 || h <= 1 },
                      "non-peak columns must stay short, got \(heights)")
    }

    /// No targets outside a recording, even with a stale loud spectrum.
    func testDotWaveNotRecordingIsFlat() {
        let spectrum = [Float](repeating: 1, count: 26)
        let targets = MenuBarIcon.dotWaveTargets(spectrum: spectrum, level: 1, recording: false)
        XCTAssertTrue(targets.allSatisfy { $0 == 0 })
    }

    /// Quiet speech stays short. The same spectrum at a low level lights
    /// fewer dots than at a high level.
    func testDotWaveHeightTracksLoudness() {
        let spectrum = [Float](repeating: 0.5, count: 26)
        let quiet = MenuBarIcon.dotHalfHeights(
            MenuBarIcon.dotWaveTargets(spectrum: spectrum, level: 0.08, recording: true))
        let loud = MenuBarIcon.dotHalfHeights(
            MenuBarIcon.dotWaveTargets(spectrum: spectrum, level: 0.8, recording: true))
        XCTAssertLessThan(quiet.reduce(0, +), loud.reduce(0, +))
    }

    /// Non-finite input can not leak into the drawn heights.
    func testDotWaveRejectsNonFiniteInput() {
        var spectrum = [Float](repeating: 0.5, count: 26)
        spectrum[0] = .nan; spectrum[4] = .infinity
        let heights = MenuBarIcon.dotHalfHeights(
            MenuBarIcon.dotWaveTargets(spectrum: spectrum, level: .nan, recording: true))
        XCTAssertTrue(heights.allSatisfy { $0 == 0 })
        XCTAssertEqual(MenuBarIcon.dotHalfHeights([.nan, .infinity, -1, 2]), [0, 0, 0, 3])
    }

    /// Render smoke test: the loud frame carries more ink than the flat one.
    func testDotWaveRenderLoudFrameHasMoreInkThanFlat() {
        let flat = MenuBarIcon.image(phase: .recording, pulse: 0, spin: 0, style: .waveform,
                                     colored: false,
                                     levels: [Float](repeating: 0, count: MenuBarIcon.dotWaveColumns))
        let loud = MenuBarIcon.image(phase: .recording, pulse: 0, spin: 0, style: .waveform,
                                     colored: false,
                                     levels: [Float](repeating: 1, count: MenuBarIcon.dotWaveColumns))
        XCTAssertEqual(flat.size, NSSize(width: 34, height: 18))
        XCTAssertEqual(loud.size, flat.size)
        XCTAssertGreaterThan(Self.opaquePixels(loud), Self.opaquePixels(flat))
        // The flat frame still draws the centre row, never a blank icon.
        XCTAssertGreaterThan(Self.opaquePixels(flat), 0)
    }

    /// Not dictating means a flat line. An idle frame renders flat even when
    /// loud amplitudes are passed in.
    func testDotWaveIdlePhaseRendersFlatWithLoudLevels() {
        let loudLevels = [Float](repeating: 1, count: MenuBarIcon.dotWaveColumns)
        let idle = MenuBarIcon.image(phase: .idle, pulse: 0, spin: 0, style: .waveform,
                                     colored: true, levels: loudLevels)
        let flat = MenuBarIcon.image(phase: .recording, pulse: 0, spin: 0, style: .waveform,
                                     colored: true,
                                     levels: [Float](repeating: 0, count: MenuBarIcon.dotWaveColumns))
        XCTAssertEqual(Self.opaquePixels(idle), Self.opaquePixels(flat))
    }

    /// With no user color the dots stay a monochrome template in every state.
    /// The icon takes the menu bar color. It never bakes in a state tint.
    func testDotWaveStaysTemplateWithoutUserColor() {
        for phase in [DictationController.Phase.idle, .recording, .inserting] {
            let image = MenuBarIcon.image(phase: phase, pulse: 0, spin: 0, style: .waveform,
                                          colored: true,
                                          levels: [Float](repeating: 1, count: MenuBarIcon.dotWaveColumns))
            XCTAssertTrue(image.isTemplate, "phase \(phase) must stay a template image")
        }
    }

    private static func opaquePixels(_ image: NSImage) -> Int {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return 0 }
        var count = 0
        for x in 0..<rep.pixelsWide {
            for y in 0..<rep.pixelsHigh where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 {
                count += 1
            }
        }
        return count
    }
}
