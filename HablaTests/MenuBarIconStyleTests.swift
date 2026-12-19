import XCTest
import AppKit
@testable import Habla

final class MenuBarIconStyleTests: XCTestCase {
    /// Settings saved before the rebrand store the default style as "capybara",
    /// and the disabled mini waveform stored "waveform". Both must decode as
    /// .habla, not fail the whole settings snapshot.
    func testLegacyCapybaraValueDecodesAsHabla() throws {
        for legacy in ["capybara", "waveform"] {
            let decoded = try JSONDecoder().decode(MenuBarIconStyle.self, from: Data("\"\(legacy)\"".utf8))
            XCTAssertEqual(decoded, .habla)
        }
        XCTAssertEqual(MenuBarIconStyle.selectableCases, [.habla, .microphone, .bubble, .dot])
    }

    func testUnknownValueFallsBackToHabla() throws {
        let decoded = try JSONDecoder().decode(MenuBarIconStyle.self, from: Data("\"gone\"".utf8))
        XCTAssertEqual(decoded, .habla)
    }

    func testCurrentValuesRoundTrip() throws {
        for style in MenuBarIconStyle.allCases where style != .waveform {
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

    // MARK: Dot waveform easing

    /// Easing: attack lands part-way then climbs over frames, release
    /// keeps height then settles at exact zero, a stall cannot snap,
    /// and split steps match one step (motion is wall-time based).
    func testDotWaveEasing() {
        func step(_ current: [Float], _ target: [Float], _ elapsed: Double) -> [Float] {
            MenuBarIcon.easedDotWaveLevels(current: current, target: target, elapsed: elapsed)
        }
        let columns = MenuBarIcon.dotWaveColumns
        let full = [Float](repeating: 1, count: columns)
        let flat = [Float](repeating: 0, count: columns)
        let frame = 1.0 / 30.0
        var amps = step([], full, frame)
        XCTAssertEqual(amps.count, columns)
        XCTAssertTrue(amps.allSatisfy { $0 > 0 && $0 < 0.5 }, "attack must land part-way, got \(amps)")
        XCTAssertEqual(MenuBarIcon.dotHalfHeights(amps), [Int](repeating: 1, count: 13))
        XCTAssertTrue(step([], full, 5).allSatisfy { $0 > 0 && $0 < 0.5 }, "stall must not snap to full")
        for _ in 0..<10 { amps = step(amps, full, frame) }
        XCTAssertEqual(MenuBarIcon.dotHalfHeights(amps), [Int](repeating: 3, count: 13))
        var released = step(full, flat, frame)
        XCTAssertTrue(released.allSatisfy { $0 > 0 && $0 < 1 }, "release must not go flat at once, got \(released)")
        XCTAssertEqual(MenuBarIcon.dotHalfHeights(released), [Int](repeating: 2, count: 13))
        for _ in 0..<30 { released = step(released, flat, frame) }
        XCTAssertEqual(released, flat)
        let eighty = [Float](repeating: 0.8, count: columns)
        let single = step([], eighty, frame)
        let split = step(step([], eighty, frame / 2), eighty, frame / 2)
        for (first, second) in zip(single, split) {
            XCTAssertEqual(Double(first), Double(second), accuracy: 0.0001)
        }
    }

    /// Render: the shape comes from the levels in every live phase (the
    /// caller eases levels toward zero after recording stops, so the
    /// decay to flat stays visible), loud carries more ink than flat,
    /// processing shows the heartbeat line moving with the spin clock,
    /// and the icon stays a template (never a baked-in tint).
    func testDotWaveRenderStates() {
        func frame(_ phase: DictationController.Phase, _ level: Float, spin: Double = 0) -> NSImage {
            MenuBarIcon.image(phase: phase, pulse: 0, spin: spin, style: .waveform, colored: true,
                              levels: [Float](repeating: level, count: MenuBarIcon.dotWaveColumns))
        }
        XCTAssertEqual(frame(.recording, 0).size, NSSize(width: 34, height: 18))
        XCTAssertGreaterThan(Self.opaquePixels(frame(.recording, 0)), 0)
        XCTAssertGreaterThan(Self.opaquePixels(frame(.recording, 1)), Self.opaquePixels(frame(.recording, 0)))
        XCTAssertEqual(Self.opaquePixels(frame(.idle, 0)), Self.opaquePixels(frame(.recording, 0)))
        XCTAssertEqual(Self.opaquePixels(frame(.idle, 1)), Self.opaquePixels(frame(.recording, 1)))
        // Spin 0.11 lands on the tall beat (0.14 s at the spin rate):
        // five dots per column at full pulse strength.
        let beatSpin = 0.14 * SpectrumDotWave.spinPerSecond
        XCTAssertGreaterThan(Self.opaquePixels(frame(.transcribing, 0, spin: beatSpin)), Self.opaquePixels(frame(.idle, 0)),
                             "processing must show the heartbeat line at zero voice levels")
        XCTAssertLessThan(Self.opaquePixels(frame(.transcribing, 0, spin: beatSpin)), Self.opaquePixels(frame(.idle, 0)) * 6,
                          "heartbeat line must stay low (five dots per column at most)")
        // The voice shape stays out of the loading line: levels do not
        // change the processing frame at the same spin.
        XCTAssertEqual(frame(.transcribing, 0.5, spin: beatSpin).tiffRepresentation,
                       frame(.transcribing, 0, spin: beatSpin).tiffRepresentation,
                       "loading line must not carry the voice shape")
        XCTAssertNotEqual(frame(.transcribing, 0, spin: 0).tiffRepresentation,
                          frame(.transcribing, 0, spin: beatSpin).tiffRepresentation,
                          "heartbeat must move with the spin clock")
        for phase in [DictationController.Phase.idle, .recording, .inserting, .transcribing, .transforming] {
            XCTAssertTrue(frame(phase, 1).isTemplate, "phase \(phase) must stay a template image")
        }
    }

    /// The Habla mark never carries dictation state (no tint, pulse, or
    /// spinner in any phase) and sits smaller in its box with padding
    /// on all sides, about the size of the neighbouring Spotlight icon.
    func testHablaMarkIsStaticAndPadded() throws {
        let idle = MenuBarIcon.image(phase: .idle, pulse: 0, spin: 0, style: .habla, colored: true)
        XCTAssertTrue(idle.isTemplate)
        for phase in [DictationController.Phase.idle, .recording, .inserting, .error("boom"), .transcribing, .transforming] {
            let frame = MenuBarIcon.image(phase: phase, pulse: 1, spin: 0.5, style: .habla, colored: true)
            XCTAssertEqual(frame.tiffRepresentation, idle.tiffRepresentation,
                           "phase \(phase) must render the static idle Habla mark")
            XCTAssertTrue(frame.isTemplate, "phase \(phase) must stay a template image")
        }
        // Measure on a fixed 4x raster. The fine 16x15 dots are
        // sub-pixel in the 1x TIFF rep. No 1x pixel passes the 0.5
        // alpha check there, and the TIFF scale follows the host display.
        let scale = 4
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(idle.size.width) * scale, pixelsHigh: Int(idle.size.height) * scale,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = idle.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        idle.draw(in: NSRect(origin: .zero, size: idle.size), from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        // Bounds of the glyph only. The Debug badge (systemOrange dot in
        // the padding) is part of the Debug menu icon by design, so its
        // pixels stay out of the glyph measurement below.
        func isBadgePixel(_ color: NSColor?) -> Bool {
            guard let rgb = color?.usingColorSpace(.deviceRGB) else { return false }
            return rgb.redComponent > 0.8 && rgb.blueComponent < 0.4
                && rgb.greenComponent > 0.3 && rgb.greenComponent < 0.75
        }
        var minX = rep.pixelsWide, maxX = 0, minY = rep.pixelsHigh, maxY = 0
        for yCoord in 0..<rep.pixelsHigh {
            for xCoord in 0..<rep.pixelsWide {
                let color = rep.colorAt(x: xCoord, y: yCoord)
                guard (color?.alphaComponent ?? 0) > 0.5, !isBadgePixel(color) else { continue }
                minX = min(minX, xCoord); maxX = max(maxX, xCoord); minY = min(minY, yCoord); maxY = max(maxY, yCoord)
            }
        }
        let width = Double(maxX - minX + 1) / Double(rep.pixelsWide)
        let height = Double(maxY - minY + 1) / Double(rep.pixelsHigh)
        XCTAssertTrue((0.55..<0.82).contains(height) && width < 0.72,
                      "mark must sit padded in its box, got \(width)x\(height) of the box")
        // Pin the 16x15 redraw: wider than tall, near 0.65 x 0.72 of
        // the box. The old square glyph fails the wider-than-tall check.
        XCTAssertGreaterThan(maxX - minX, maxY - minY,
                             "mark must be wider than tall, got \(width)x\(height) of the box")
        XCTAssertEqual(width, 0.65, accuracy: 0.03,
                       "mark width must stay near 0.65 of the box, got \(width)")
        XCTAssertEqual(height, 0.72, accuracy: 0.03,
                       "mark height must stay near 0.72 of the box, got \(height)")
    }

    /// Settings > General > System keeps the show/hide toggle and
    /// the Dock toggle. It does not expose the icon style or the
    /// colored flag. Keep both stored values in the backend.
    func testSystemCardDoesNotExposeIconStyleOrColoredStatus() {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = (try? String(contentsOf: root.appendingPathComponent("Habla/Settings/GeneralSettingsView.swift"),
                                  encoding: .utf8)) ?? ""
        XCTAssertFalse(source.contains("menuBarIconStyle"),
                       "the System card must not expose the menu bar icon style")
        XCTAssertFalse(source.contains("menuBarColoredStatus"),
                       "the System card must not expose colored status in the menu bar")
        XCTAssertFalse(source.contains("Colored status in the menu bar"),
                       "the System card must not show the colored status toggle")
        XCTAssertEqual(source.components(separatedBy: "showMenuBarIcon").count - 1, 2,
                       "the System card must keep the menu bar icon show/hide toggle")
        XCTAssertTrue(source.contains("showDockIcon"),
                      "the System card must keep the Dock icon toggle")
        XCTAssertEqual(MenuBarIconStyle.selectableCases, [.habla, .microphone, .bubble, .dot],
                       "the backend icon styles must stay available")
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
