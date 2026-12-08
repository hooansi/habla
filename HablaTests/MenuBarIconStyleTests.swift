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

    // MARK: Dot waveform field

    private func cell(_ field: [Float], _ col: Int, _ row: Int) -> Float {
        field[col * MenuBarIcon.dotWaveRows + row + MenuBarIcon.dotWaveMaxHalf]
    }

    private func field(amps: [Float], _ phase: DictationController.Phase, spin: Double = 0) -> [Float] {
        MenuBarIcon.dotWaveField(amps: amps, phase: phase, spin: spin)
    }

    /// Target field: silence is the centre row, loud speech fills the
    /// grid, mid levels fade at the bar edge, and processing draws the
    /// low loading ribbon over (or instead of) the voice bars.
    func testDotWaveFieldTargets() {
        let cols = MenuBarIcon.dotWaveColumns, rows = MenuBarIcon.dotWaveRows
        let zeros = [Float](repeating: 0, count: cols), ones = [Float](repeating: 1, count: cols)
        let flat = field(amps: zeros, .idle)
        XCTAssertEqual(flat.count, cols * rows)
        for col in 0..<cols {
            XCTAssertEqual(cell(flat, col, 0), 1, "centre row lit at column \(col)")
            for row in -3...3 where row != 0 { XCTAssertEqual(cell(flat, col, row), 0) }
        }
        XCTAssertTrue(field(amps: ones, .recording).allSatisfy { $0 == 1 },
                      "loud speech must fill every row and column")
        let mid = field(amps: [Float](repeating: 0.5, count: cols), .recording)
        XCTAssertEqual(cell(mid, 6, 1), 1)
        XCTAssertEqual(cell(mid, 6, 2), 0.5, accuracy: 0.001)
        XCTAssertEqual(cell(mid, 6, 3), 0)
        // Corrupt amplitudes clamp: NaN reads as silence, 2 reads as full.
        var wild = ones
        wild[0] = .nan; wild[1] = .infinity; wild[2] = -1; wild[3] = 2
        let wildField = field(amps: wild, .recording)
        XCTAssertEqual(cell(wildField, 0, 0), 1)
        XCTAssertEqual(cell(wildField, 0, 3), 0)
        XCTAssertEqual(cell(wildField, 3, 3), 1)

        // Loading ribbon at spin 0: column 0 sits on the centre (sin 0 = 0).
        let loading = field(amps: zeros, .transcribing, spin: 0)
        XCTAssertEqual(cell(loading, 0, 0), 1)
        XCTAssertEqual(cell(loading, 0, 1), 0.5, accuracy: 0.001)
        XCTAssertEqual(cell(loading, 0, -1), 0.5, accuracy: 0.001)
        XCTAssertEqual(cell(loading, 0, 2), 0)
        for col in 0..<cols {
            let column = (0..<rows).map { loading[col * rows + $0] }
            XCTAssertEqual(column.max(), 1, "every column carries the ribbon at column \(col)")
        }
        XCTAssertTrue(field(amps: ones, .transcribing).allSatisfy { $0 == 1 },
                      "voice bars under the ribbon stay lit")
    }

    /// Field easing: attack lands part-way then climbs, release keeps
    /// ink then settles at the exact target, a stall cannot snap, and
    /// split steps match one step (motion is wall-time based).
    func testDotWaveFieldEasing() {
        func step(_ current: [Float], _ target: [Float], _ elapsed: Double) -> [Float] {
            MenuBarIcon.easedDotWaveField(current: current, target: target, elapsed: elapsed)
        }
        let cells = MenuBarIcon.dotWaveColumns * MenuBarIcon.dotWaveRows
        let full = [Float](repeating: 1, count: cells)
        let flat = [Float](repeating: 0, count: cells)
        let frame = 1.0 / 30.0
        var values = step([], full, frame)
        XCTAssertEqual(values.count, cells)
        XCTAssertTrue(values.allSatisfy { $0 > 0 && $0 < 0.5 }, "attack must land part-way, got \(values)")
        XCTAssertTrue(step([], full, 5).allSatisfy { $0 < 1 }, "stall must not snap to full")
        for _ in 0..<10 { values = step(values, full, frame) }
        XCTAssertTrue(values.allSatisfy { $0 > 0.99 }, "attack must climb to full, got \(values)")
        var released = step(full, flat, frame)
        XCTAssertTrue(released.allSatisfy { $0 > 0.5 && $0 < 1 },
                      "release must not go flat at once, got \(released)")
        for _ in 0..<40 { released = step(released, flat, frame) }
        XCTAssertEqual(released, flat)
        let eighty = [Float](repeating: 0.8, count: cells)
        let single = step([], eighty, frame)
        let split = step(step([], eighty, frame / 2), eighty, frame / 2)
        for (first, second) in zip(single, split) {
            XCTAssertEqual(Double(first), Double(second), accuracy: 0.0001)
        }
    }

    /// Morph: eased fields move part-way toward the new shape on every
    /// frame in both directions — voice to loading and loading to flat —
    /// with no cell cut straight to its target, then settle exactly.
    func testDotWaveFieldMorphsBetweenShapes() {
        func step(_ current: [Float], _ target: [Float]) -> [Float] {
            MenuBarIcon.easedDotWaveField(current: current, target: target, elapsed: 1.0 / 30.0)
        }
        let cols = MenuBarIcon.dotWaveColumns
        let voice = field(amps: [Float](repeating: 0.3, count: cols), .recording)
        let loading = field(amps: [Float](repeating: 0, count: cols), .transcribing, spin: 0)
        let flat = field(amps: [Float](repeating: 0, count: cols), .idle)

        let towardLoading = step(voice, loading)
        var rising = 0, falling = 0
        for index in voice.indices where voice[index] != loading[index] {
            let moved = towardLoading[index]
            XCTAssertTrue(moved > min(voice[index], loading[index]) && moved < max(voice[index], loading[index]),
                          "cell \(index) must move part-way, not cut: \(voice[index]) -> \(moved) -> \(loading[index])")
            if loading[index] > voice[index] { rising += 1 } else { falling += 1 }
        }
        XCTAssertGreaterThan(rising, 0, "ribbon cells must rise out of the voice shape")
        XCTAssertGreaterThan(falling, 0, "voice cells must sink under the ribbon")
        var settled = towardLoading
        for _ in 0..<60 { settled = step(settled, loading) }
        XCTAssertEqual(settled, loading)

        let towardFlat = step(loading, flat)
        for index in loading.indices where loading[index] != flat[index] {
            let moved = towardFlat[index]
            XCTAssertTrue(moved > min(loading[index], flat[index]) && moved < max(loading[index], flat[index]),
                          "cell \(index) must fade part-way to flat, not cut")
        }
        var flattened = towardFlat
        for _ in 0..<60 { flattened = step(flattened, flat) }
        XCTAssertEqual(flattened, flat)
    }

    /// Render: the shape comes from the field in every phase, loud
    /// carries more ink than flat, processing shows the low loading
    /// ribbon moving with the spin clock, a mid-morph field draws both
    /// shapes at once, and the icon stays a template.
    func testDotWaveRenderStates() {
        func frame(_ phase: DictationController.Phase, _ level: Float, spin: Double = 0) -> NSImage {
            MenuBarIcon.image(phase: phase, pulse: 0, spin: spin, style: .waveform, colored: true,
                              field: field(amps: [Float](repeating: level, count: MenuBarIcon.dotWaveColumns),
                                           phase, spin: spin))
        }
        XCTAssertEqual(frame(.recording, 0).size, NSSize(width: 34, height: 18))
        XCTAssertGreaterThan(Self.ink(frame(.recording, 0)), 0)
        XCTAssertGreaterThan(Self.ink(frame(.recording, 1)), Self.ink(frame(.recording, 0)))
        XCTAssertEqual(Self.ink(frame(.idle, 0)), Self.ink(frame(.recording, 0)))
        XCTAssertEqual(Self.ink(frame(.idle, 1)), Self.ink(frame(.recording, 1)))
        XCTAssertGreaterThan(Self.ink(frame(.transcribing, 0.5)), Self.ink(frame(.transcribing, 0)))
        XCTAssertGreaterThan(Self.ink(frame(.transcribing, 0)), Self.ink(frame(.idle, 0)),
                             "processing must show the loading ribbon at zero voice levels")
        XCTAssertLessThan(Self.ink(frame(.transcribing, 0)), Self.ink(frame(.idle, 0)) * 4,
                          "loading ribbon must stay low (three dots per column at most)")
        XCTAssertNotEqual(frame(.transcribing, 0, spin: 0).tiffRepresentation,
                          frame(.transcribing, 0, spin: 1).tiffRepresentation,
                          "loading wave must travel with the spin clock")
        // Mid-morph: eased part-way from voice to loading, both shapes show.
        let voiceField = field(amps: [Float](repeating: 0.3, count: MenuBarIcon.dotWaveColumns), .recording)
        let loadingField = field(amps: [Float](repeating: 0, count: MenuBarIcon.dotWaveColumns), .transcribing, spin: 0)
        let midField = MenuBarIcon.easedDotWaveField(current: voiceField, target: loadingField, elapsed: 1.0 / 30.0)
        let mid = MenuBarIcon.image(phase: .transcribing, pulse: 0, spin: 0, style: .waveform, colored: true, field: midField)
        let voiceOnly = MenuBarIcon.image(phase: .recording, pulse: 0, spin: 0, style: .waveform, colored: true, field: voiceField)
        let loadingOnly = MenuBarIcon.image(phase: .transcribing, pulse: 0, spin: 0, style: .waveform, colored: true, field: loadingField)
        XCTAssertNotEqual(mid.tiffRepresentation, voiceOnly.tiffRepresentation, "morph frame must leave the voice shape")
        XCTAssertNotEqual(mid.tiffRepresentation, loadingOnly.tiffRepresentation, "morph frame must not cut to the ribbon")
        for phase in [DictationController.Phase.idle, .recording, .inserting, .transcribing, .transforming] {
            XCTAssertTrue(frame(phase, 1).isTemplate, "phase \(phase) must stay a template image")
        }
    }

    /// Total alpha over the bitmap: partial dots count part-way, so a
    /// fading cell adds less ink than a lit one.
    private static func ink(_ image: NSImage) -> Double {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return 0 }
        var sum = 0.0
        for xCoord in 0..<rep.pixelsWide {
            for yCoord in 0..<rep.pixelsHigh {
                sum += Double(rep.colorAt(x: xCoord, y: yCoord)?.alphaComponent ?? 0)
            }
        }
        return sum
    }
}
