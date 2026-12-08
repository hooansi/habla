import SwiftUI
import AppKit

/// Scene identifiers for the two SwiftUI windows. The welcome window root and
/// ContentView open and dismiss each other by these ids.
enum HablaWindow {
    static let main = "main"
    static let welcome = "welcome"
}

@main
struct HablaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup(id: HablaWindow.main) {
            ContentView()
                .environment(appDelegate.state)
                // The floor a laptop can actually use: sidebar at its 190 pt minimum plus a
                // detail pane whose rows stack (AdaptiveRow), and a height the welcome
                // steps scroll within. The old 820x660 floor nearly filled a 13" screen
                // and stopped diagonal drags long before the content needed it.
                .frame(minWidth: 680, minHeight: 480)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1020, height: 720)
        .commands { AppCommands(state: appDelegate.state) }

        // Onboarding in its own window, sized for the flow instead of for the app behind it.
        // It used to be a full-window overlay, so first run inherited the main window's
        // large default size and could never be smaller than the app itself.
        Window("Welcome to Habla", id: HablaWindow.welcome) {
            WelcomeWindowRoot()
                .environment(appDelegate.state)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 760, height: 600)

        // The menu bar item is a MANUAL NSStatusItem owned by AppDelegate, NOT a MenuBarExtra:
        // a MenuBarExtra label is a SwiftUI graph living inside the system's glass menu bar, and
        // its re-renders (recording blink at ~1.6Hz, processing spinner at ~14fps) ran macOS
        // 26.5's crash-prone DesignLibrary glass renderer on every frame of every dictation.
        // Setting an NSImage on an AppKit status button creates zero SwiftUI transactions.
    }
}

/// Renders the menu bar mark as a fixed-size NSImage. The Habla dot-waveform mark is drawn in
/// the menu bar's own color; its tint reflects the live dictation stage:
///  - idle: the normal (adaptive) mark
///  - recording: the mark turns red and breathes (a recording light)
///  - processing (transcribing / AI cleanup): a small loader spins at the mark's top-right
///  - inserting: a green mark; error: orange
/// Idle is a TEMPLATE image so it adapts to a light/dark menu bar; active stages are colored. All
/// motion is driven by low-rate timers on the controller (menuPulse / menuSpin) so the icon costs
/// almost nothing - a display-linked animation would re-set the status image every frame and peg CPU.
enum MenuBarIcon {
    // 18pt tall is the standard status-item glyph height - taller overflows the item and clips.
    // The square art has big transparent margins (content is ~94% wide x ~73% tall), so instead of
    // aspect-fitting the whole canvas (which made the visible mark tiny), `fitted` maps the art's
    // CONTENT box to fill this frame. The box is wider than tall to match the content's aspect,
    // which is still a normal menu-bar footprint.
    // INTEGRAL canvas only: a fractional image size (27.1x20.9) made AppKit place the whole
    // bitmap between pixels, resampling every edge - that read as a permanently blurry mark.
    private static let box = NSSize(width: 27, height: 23)
    // Where the visible content sits inside the square art canvas (fractions, top-down),
    // measured from the simplified 1024 glyph art: x 0.144-0.856, y 0.162-0.874.
    private static let contentW = 0.7119, contentH = 0.7119
    private static let contentCX = 0.5, contentCY = 0.5183
    // Spinner placement inside a small badge rect (fractions of that rect), kept from the
    // original art so the symbol, dot, and microphone styles keep their corner spinner.
    private static let spinnerFX = 0.8165   // centroid x, fraction from the left
    private static let spinnerFY = 0.2541   // centroid y, fraction from the top
    private static let spinnerFR = 0.1328   // radius, fraction of the width

    /// Diagnostics kill switch (debug builds, toggled via the yap.debug.freezeMenuIcon
    /// notification): when true the label always returns ONE cached static image, so the status
    /// item never re-renders. Used to bisect whether the menu-bar label's re-renders (pulse at
    /// ~1.6Hz while recording, spinner at ~14fps while processing, inside the system's glass menu
    /// bar) are what trips the macOS 26.5 DesignLibrary crash.
    nonisolated(unsafe) static var frozenForDiagnostics = false
    nonisolated(unsafe) private static var frozenImage: NSImage?

    static func image(phase: DictationController.Phase, pulse: Double, spin: Double,
                      style: MenuBarIconStyle = .habla, colored: Bool = true,
                      levels: [Float] = []) -> NSImage {
        if frozenForDiagnostics {
            if let frozenImage { return frozenImage }
            let still = renderMark(phase: .idle, pulse: 0, spin: 0, colored: colored)
            frozenImage = still
            return still
        }
        switch style {
        case .habla:
            return renderMark(phase: phase, pulse: pulse, spin: spin, colored: colored)
        case .microphone:
            return renderMicrophone(phase: phase, pulse: pulse, spin: spin, colored: colored)
        case .waveform:
            return renderWaveform(phase: phase, levels: levels, spin: spin)
        case .bubble:
            return renderSymbol(filled: "bubble.left.fill", outline: "bubble.left",
                                phase: phase, pulse: pulse, spin: spin, colored: colored)
        case .dot:
            return renderDot(phase: phase, pulse: pulse, spin: spin, colored: colored)
        }
    }

    /// Generic SF-Symbol style (speech bubble, and any future symbol icon): outline when idle,
    /// filled while recording, tinted by state when colored, spinner while processing.
    private static func renderSymbol(filled: String, outline: String,
                                     phase: DictationController.Phase, pulse: Double, spin: Double,
                                     colored: Bool) -> NSImage {
        let size = NSSize(width: 20, height: 18)
        let processing: Bool
        switch phase { case .transcribing, .transforming: processing = true; default: processing = false }
        let tint: NSColor? = colored ? stateTint(phase, pulse: pulse) : nil
        let symbolName = phase == .recording ? filled : outline
        let image = NSImage(size: size, flipped: false) { rect in
            let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            if let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(config) {
                let tinted = NSImage(size: symbol.size, flipped: false) { r in
                    symbol.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1)
                    (tint ?? .labelColor).set()
                    r.fill(using: .sourceAtop)
                    return true
                }
                let mr = NSRect(x: (rect.width - symbol.size.width) / 2,
                                y: (rect.height - symbol.size.height) / 2,
                                width: symbol.size.width, height: symbol.size.height)
                tinted.draw(in: mr, from: .zero, operation: .sourceOver, fraction: 1)
            }
            if processing {
                drawSpinner(in: NSRect(x: rect.width - 13, y: rect.height - 13, width: 16, height: 16), spin: spin)
            }
            return true
        }
        image.isTemplate = (tint == nil && !processing)
        image.accessibilityDescription = "Habla"
        return image
    }

    /// The quietest possible presence: one small dot. Breathes with the recording pulse,
    /// tinted by state when colored, spinner while processing.
    private static func renderDot(phase: DictationController.Phase, pulse: Double, spin: Double,
                                  colored: Bool) -> NSImage {
        let size = NSSize(width: 16, height: 18)
        let processing: Bool
        switch phase { case .transcribing, .transforming: processing = true; default: processing = false }
        let tint: NSColor? = colored ? stateTint(phase, pulse: pulse) : nil
        let image = NSImage(size: size, flipped: false) { rect in
            let base: CGFloat = phase == .recording ? 7 + 2 * CGFloat(pulse) : 7
            let dot = NSRect(x: rect.midX - base / 2, y: rect.midY - base / 2, width: base, height: base)
            (tint ?? .labelColor).setFill()
            NSBezierPath(ovalIn: dot).fill()
            if processing {
                drawSpinner(in: NSRect(x: rect.width - 13, y: rect.height - 13, width: 16, height: 16), spin: spin)
            }
            return true
        }
        image.isTemplate = (tint == nil && !processing)
        image.accessibilityDescription = "Habla"
        return image
    }

    /// Microphone style: the standard SF Symbols mic, tinted by dictation state (red while
    /// recording, green on insert, orange on error) and paired with the processing spinner.
    /// With colored status off, it stays a monochrome template in every state.
    private static func renderMicrophone(phase: DictationController.Phase, pulse: Double, spin: Double, colored: Bool) -> NSImage {
        let size = NSSize(width: 20, height: 18)
        let processing: Bool
        switch phase { case .transcribing, .transforming: processing = true; default: processing = false }
        let tint: NSColor? = colored ? stateTint(phase, pulse: pulse) : nil
        let symbolName = phase == .recording ? "mic.fill" : "mic"
        let image = NSImage(size: size, flipped: false) { rect in
            let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
            if let mic = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(config) {
                let tinted = NSImage(size: mic.size, flipped: false) { r in
                    mic.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1)
                    (tint ?? .labelColor).set()
                    r.fill(using: .sourceAtop)
                    return true
                }
                let mr = NSRect(x: (rect.width - mic.size.width) / 2,
                                y: (rect.height - mic.size.height) / 2,
                                width: mic.size.width, height: mic.size.height)
                tinted.draw(in: mr, from: .zero, operation: .sourceOver, fraction: 1)
            }
            if processing {
                // the same clock-spoke spinner, shrunk to sit over the mic's top-right corner
                drawSpinner(in: NSRect(x: rect.width - 13, y: rect.height - 13, width: 16, height: 16), spin: spin)
            }
            return true
        }
        // Template whenever nothing needs color: adapts to menu bar appearance.
        image.isTemplate = (tint == nil && !processing)
        image.accessibilityDescription = "Habla"
        return image
    }

    // MARK: Dot waveform (menu bar)

    /// 13 columns fold the 26 spectrum bands into pairs. Each column lights
    /// up to 3 dots each way from a centre dot.
    static let dotWaveColumns = 13
    static let dotWaveMaxHalf = 3

    /// One target amplitude (0...1) per column. Loudness sets the height.
    /// Each column reads relative to the frame peak: absolute mapping
    /// saturated every column into a solid block, not a waveform.
    static func dotWaveTargets(spectrum: [Float], level: Float, recording: Bool) -> [Float] {
        let zeros = [Float](repeating: 0, count: dotWaveColumns)
        guard recording, spectrum.count == dotWaveColumns * 2, level.isFinite, level > 0 else { return zeros }
        let loud = min(1, pow(min(max(level, 0), 1), 0.6) * 1.15)
        guard loud > 0.03 else { return zeros }
        func finite(_ value: Float) -> Float { value.isFinite ? value : 0 }
        let columns = (0..<dotWaveColumns).map { (finite(spectrum[$0 * 2]) + finite(spectrum[$0 * 2 + 1])) / 2 }
        guard let peak = columns.max(), peak > 0.08 else { return zeros }
        let height = 0.15 + 0.95 * loud
        return columns.map { $0 > 0.04 ? Float(min(1, pow(Double($0 / peak), 1.35) * Double(height))) : 0 }
    }

    /// Quantize amplitudes to lit half-heights. Zero = centre dot only.
    static func dotHalfHeights(_ amps: [Float]) -> [Int] {
        amps.map { min(dotWaveMaxHalf, Int((($0.isFinite ? min(max($0, 0), 1) : 0) * Float(dotWaveMaxHalf)).rounded())) }
    }

    /// Time constants for the eased amplitudes, in seconds. Attack reaches
    /// full height in a few frames. Release takes longer, so the wave
    /// settles to flat instead of snapping there when recording stops.
    static let dotWaveAttackTau: Double = 0.065
    static let dotWaveReleaseTau: Double = 0.16

    /// Move each amplitude toward its target for `dt` seconds of wall
    /// time. Time-based steps keep the motion the same at any refresh
    /// rate. The step clamps to one frame, so a stall or the first frame
    /// after idle cannot jump to the target in one step. A column that
    /// targets zero snaps to zero once it renders flat (zero already
    /// shows the centre dot only), so the decay ends cleanly.
    static func easedDotWaveLevels(current: [Float], target: [Float], dt: Double) -> [Float] {
        func sanitized(_ value: Float) -> Float {
            value.isFinite ? min(max(value, 0), 1) : 0
        }
        let step = dt.isFinite ? min(max(dt, 0), 1.0 / 30.0) : 0
        let flatBelow = 0.5 / Float(dotWaveMaxHalf)
        return target.indices.map { index in
            let goal = sanitized(target[index])
            let start = index < current.count ? sanitized(current[index]) : 0
            let tau = goal > start ? dotWaveAttackTau : dotWaveReleaseTau
            let next = start + (goal - start) * Float(1 - exp(-step / tau))
            if goal == 0, next < flatBelow { return 0 }
            return sanitized(next)
        }
    }

    /// Loading curve for the processing phases: fractional dot row
    /// offsets along a horizontal sine. One and three-quarter periods
    /// span the columns, tight enough to read as stitched S humps
    /// instead of one diagonal climb. The phase advances fast with
    /// the controller spin, so the wave travels right briskly. Offsets
    /// stay within one row of centre and keep their fractions: the
    /// renderer snaps dot origins to the half-point grid, so
    /// intermediate heights keep the curve smooth instead of zigzag.
    /// The renderer draws three dots centred on the curve, so
    /// neighbouring columns overlap into one low ribbon hugging the
    /// centre line: peaks round off and no dot stands alone at the edges.
    /// `phase` is the controller spin value; it advances only while
    /// transcribing or transforming.
    static func dotWaveLoadingOffsets(phase: Double, count: Int = dotWaveColumns) -> [Double] {
        guard count > 1 else { return [Double](repeating: 0, count: max(count, 0)) }
        let head = phase.isFinite ? phase : 0
        let steps = 2 * Double.pi * 1.75 / Double(count) // one and three-quarter periods across the columns
        return (0..<count).map { column in
            sin(Double(column) * steps - head * 3.75)
        }
    }

    /// Dot matrix from eased column amplitudes. Flat rows are zero
    /// amplitudes. The caller decays amplitudes to zero after recording
    /// stops, so the wave settles to flat over several frames. During
    /// processing the columns also trace a horizontal loading sine
    /// instead of a spinner: the three-dot curve emerges as the voice
    /// levels decay under it. A template image, so the dots take the
    /// menu bar label color at full strength in every state: never red,
    /// never grey.
    private static func renderWaveform(phase: DictationController.Phase, levels: [Float], spin: Double = 0) -> NSImage {
        let processing = phase == .transcribing || phase == .transforming
        let image = NSImage(size: NSSize(width: 34, height: 18), flipped: false) { rect in
            NSColor.labelColor.setFill()
            // Draw the values as given, so the eased start and end
            // transitions stay visible.
            let base = levels.isEmpty ? [Float](repeating: 0, count: dotWaveColumns) : levels
            let heights = dotHalfHeights(base)
            let offsets = processing ? dotWaveLoadingOffsets(phase: spin, count: base.count) : []
            // Snap origins to the retina grid: fractional edges blur at this size.
            let pitch: CGFloat = 2.5, side: CGFloat = 1.7
            let path = NSBezierPath()
            func dot(centerX: CGFloat, row: Double) {
                let centerY = rect.midY + pitch * CGFloat(row)
                path.append(NSBezierPath(ovalIn: NSRect(x: ((centerX - side / 2) * 2).rounded() / 2,
                                                        y: ((centerY - side / 2) * 2).rounded() / 2,
                                                        width: side, height: side)))
            }
            for (col, half) in heights.enumerated() {
                let centerX = rect.midX + pitch * (CGFloat(col) - CGFloat(heights.count - 1) / 2)
                let curveRow = col < offsets.count ? offsets[col] : nil
                // At zero voice height the curve dots replace the centre
                // dot, so the wave stands alone off the flat row. The
                // curve emerges per column as voice levels decay under it.
                let replacesCentre = half == 0 && curveRow != nil
                if !replacesCentre {
                    for row in -half...half { dot(centerX: centerX, row: Double(row)) }
                }
                if let curveRow {
                    // Three dots thick, centred on the curve. Neighbouring
                    // columns overlap, so peaks round off gradually and
                    // no dot stands alone, at the edges or anywhere else.
                    for delta in [-1.0, 0.0, 1.0] { dot(centerX: centerX, row: curveRow + delta) }
                }
            }
            path.fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Habla"
        return image
    }

    /// The Habla dot-waveform mark: one template glyph tinted by dictation state. Idle is the
    /// adaptive template; recording breathes red, insert is green, error is orange, and
    /// processing adds a small spinner at the mark's top-right corner.
    private static func renderMark(phase: DictationController.Phase, pulse: Double, spin: Double, colored: Bool = true) -> NSImage {
        let processing: Bool
        switch phase { case .transcribing, .transforming: processing = true; default: processing = false }
        // colored=false (the "no color changes" setting): every state renders as the adaptive
        // monochrome template, matching the idle look.
        let tint = colored ? stateTint(phase, pulse: pulse) : nil   // nil = adaptive template
        let image = NSImage(size: box, flipped: false) { rect in
            let dst = fitted(rect)   // where the square art is drawn
            drawLayer("HablaGlyph", in: dst, color: tint ?? .labelColor)
            if processing {
                // Small spinner just outside the mark's top-right corner.
                drawSpinner(center: NSPoint(x: dst.minX + dst.width * 0.90, y: dst.minY + dst.height * 0.90),
                            outerRadius: 3.0, spin: spin)
            }
            return true
        }
        image.isTemplate = (tint == nil && !processing)
        image.accessibilityDescription = "Habla"
        return image
    }

    /// The square art canvas positioned so its CONTENT box fills `rect`. The canvas extends
    /// past `rect` on all sides; only transparent margin gets cropped.
    private static func fitted(_ rect: NSRect) -> NSRect {
        // Art size is pinned to a 21pt reference, NOT the canvas height: the canvas is taller
        // (23pt) purely as headroom so the mark can't crop against its own image edge.
        let side = min(rect.width / contentW, 21.0 / contentH)
        // Content center in bottom-up canvas coordinates is (contentCX, 1 - contentCY).
        // Snap to the retina pixel grid (0.5pt) - fractional offsets resample every edge and
        // made the whole mark blurry.
        func snap(_ v: CGFloat) -> CGFloat { (v * 2).rounded() / 2 }
        // The mark is symmetric left-to-right, so there is no optical bias; the
        // measured content center does the vertical placement.
        return NSRect(x: snap(rect.midX - side * contentCX),
                      y: snap(rect.midY - side * (1 - contentCY)),
                      width: snap(side), height: snap(side))
    }

    /// Draw a glyph layer into `dst`, tinted `color`. The tint is baked in an ISOLATED image so its
    /// fill can't recolor other layers already on the canvas.
    private static func drawLayer(_ name: String, in dst: NSRect, color: NSColor) {
        guard let glyph = NSImage(named: name) else { return }
        let tinted = NSImage(size: glyph.size, flipped: false) { r in
            glyph.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1)
            color.set()
            r.fill(using: .sourceAtop)
            return true
        }
        tinted.isTemplate = false
        tinted.draw(in: dst, from: .zero, operation: .sourceOver, fraction: 1)
    }

    /// An activity spinner inside a badge rect: eight clock-position spokes, each fading
    /// behind the one leading the rotation (not a cohesive arc). Drawn in the label color of
    /// the menu bar it sits in, so it is white over a dark bar and black over a light one -
    /// it used to be hard-coded white and vanished on light wallpapers.
    private static func drawSpinner(in dst: NSRect, spin: Double) {
        drawSpinner(center: NSPoint(x: dst.minX + spinnerFX * dst.width,
                                    y: dst.minY + (1 - spinnerFY) * dst.height),
                    outerRadius: spinnerFR * dst.width, spin: spin)
    }

    private static func drawSpinner(center: NSPoint, outerRadius: CGFloat, spin: Double) {
        let cx = center.x, cy = center.y
        let rOuter = outerRadius
        let rInner = rOuter * 0.42
        let count = 8
        var head = spin.truncatingRemainder(dividingBy: 1.0)
        if head < 0 { head += 1 }
        for i in 0..<count {
            let frac = Double(i) / Double(count)
            var age = (head - frac).truncatingRemainder(dividingBy: 1.0)
            if age < 0 { age += 1 }
            let opacity = 0.12 + 0.88 * (1.0 - age)
            // Start at 12 o'clock and go CLOCKWISE. The canvas is y-UP, so an angle that
            // merely increases sweeps counter-clockwise - the spinner ran backwards, and
            // began at 6 o'clock rather than 12 (frac 0 mapped to (0,-1)). Measuring the
            // angle DOWN from +y fixes both: frac 0 -> 12 o'clock, frac 0.25 -> 3 o'clock.
            let angle = .pi / 2 - frac * 2 * .pi
            let ci = cos(angle), si = sin(angle)
            let path = NSBezierPath()
            path.move(to: NSPoint(x: cx + ci * rInner, y: cy + si * rInner))
            path.line(to: NSPoint(x: cx + ci * rOuter, y: cy + si * rOuter))
            path.lineWidth = max(0.9, rOuter * 0.34)
            path.lineCapStyle = .round
            NSColor.labelColor.withAlphaComponent(opacity).setStroke()
            path.stroke()
        }
    }

    private static func stateTint(_ phase: DictationController.Phase, pulse: Double) -> NSColor? {
        switch phase {
        case .idle: return nil
        case .recording:
            // Blink bright red <-> dark red (a recording light), fully opaque so it reads clearly.
            // Continuous breathing gradient between bright and deep red (pulse 0..1), not a flash.
            return NSColor.systemRed.blended(withFraction: 0.55 * (1 - pulse), of: .black) ?? .systemRed
        case .inserting: return .systemGreen
        case .error: return .systemOrange
        case .transcribing, .transforming: return nil   // unused: the spinner is drawn instead
        }
    }
}
