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

    private func dotHeights(_ spectrum: [Float], _ level: Float, recording: Bool = true) -> [Int] {
        MenuBarIcon.dotHalfHeights(MenuBarIcon.dotWaveTargets(spectrum: spectrum, level: level, recording: recording))
    }

    /// Silence, standby, and corrupt input all read as one flat centre row.
    func testDotWaveFlatCases() {
        let loud = [Float](repeating: 0.8, count: 26)
        var corrupt = [Float](repeating: 0.5, count: 26)
        corrupt[0] = .nan; corrupt[4] = .infinity
        for targets in [
            MenuBarIcon.dotWaveTargets(spectrum: loud, level: 0, recording: true),
            MenuBarIcon.dotWaveTargets(spectrum: loud, level: 1, recording: false),
            MenuBarIcon.dotWaveTargets(spectrum: corrupt, level: .nan, recording: true),
            MenuBarIcon.dotWaveTargets(spectrum: [1, 1, 1], level: 1, recording: true)
        ] {
            XCTAssertEqual(targets.count, MenuBarIcon.dotWaveColumns)
            XCTAssertTrue(targets.allSatisfy { $0 == 0 })
        }
        XCTAssertEqual(MenuBarIcon.dotHalfHeights([.nan, .infinity, -1, 2]), [0, 0, 0, 3])
    }

    /// Peaks sit beside valleys. A broad loud spectrum must not saturate
    /// into a solid block: only the peak column reaches full height.
    func testDotWaveShape() {
        var jagged = [Float](repeating: 0, count: 26)
        jagged[2] = 1; jagged[3] = 1
        jagged[10] = 0.5; jagged[11] = 0.5
        let heights = dotHeights(jagged, 0.6)
        XCTAssertEqual(heights.count, 13)
        XCTAssertEqual(heights[1], 3)
        XCTAssertTrue(heights[5] > 0 && heights[5] < heights[1])
        XCTAssertEqual(heights[0], 0)
        XCTAssertEqual(heights[12], 0)

        var broad = [Float](repeating: 0.55, count: 26)
        broad[12] = 1; broad[13] = 1
        let broadHeights = dotHeights(broad, 0.7)
        XCTAssertEqual(broadHeights[6], 3)
        XCTAssertTrue(broadHeights.enumerated().allSatisfy { $0.offset == 6 || $0.element <= 1 },
                      "non-peak columns must stay short, got \(broadHeights)")
    }

    /// Loud fills every column. The same spectrum stays shorter when quiet.
    func testDotWaveHeightTracksLoudness() {
        let full = [Float](repeating: 1, count: 26)
        XCTAssertEqual(dotHeights(full, 1), [Int](repeating: 3, count: 13))
        let half = [Float](repeating: 0.5, count: 26)
        XCTAssertLessThan(dotHeights(half, 0.08).reduce(0, +), dotHeights(half, 0.8).reduce(0, +))
    }

    /// Render: idle is flat even with loud levels, loud carries more ink
    /// than flat, and the icon stays a template (never a baked-in tint).
    func testDotWaveRenderStates() {
        func frame(_ phase: DictationController.Phase, _ level: Float) -> NSImage {
            MenuBarIcon.image(phase: phase, pulse: 0, spin: 0, style: .waveform, colored: true,
                              levels: [Float](repeating: level, count: MenuBarIcon.dotWaveColumns))
        }
        XCTAssertEqual(frame(.recording, 0).size, NSSize(width: 34, height: 18))
        XCTAssertGreaterThan(Self.opaquePixels(frame(.recording, 0)), 0)
        XCTAssertGreaterThan(Self.opaquePixels(frame(.recording, 1)), Self.opaquePixels(frame(.recording, 0)))
        XCTAssertEqual(Self.opaquePixels(frame(.idle, 1)), Self.opaquePixels(frame(.recording, 0)))
        for phase in [DictationController.Phase.idle, .recording, .inserting] {
            XCTAssertTrue(frame(phase, 1).isTemplate, "phase \(phase) must stay a template image")
        }
    }

    private static func opaquePixels(_ image: NSImage) -> Int {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return 0 }
        var count = 0
        for xCoord in 0..<rep.pixelsWide {
            for yCoord in 0..<rep.pixelsHigh where (rep.colorAt(x: xCoord, y: yCoord)?.alphaComponent ?? 0) > 0.5 {
                count += 1
            }
        }
        return count
    }
}
