import SwiftUI
import AppKit

/// Hosts an animating subtree in its OWN NSHostingView so its per-frame invalidations
/// can never dirty the parent window's layout (the parent is a Liquid Glass window -
/// re-laying it per tick is exactly the cost this exists to avoid).
struct IsolatedAnimationHost<Content: View>: NSViewRepresentable {
    @ViewBuilder var content: () -> Content
    func makeNSView(context: Context) -> NSHostingView<Content> {
        let v = NSHostingView(rootView: content())
        v.sizingOptions = []   // parent pins the frame; no intrinsic-size feedback loop
        return v
    }
    func updateNSView(_ v: NSHostingView<Content>, context: Context) {
        v.rootView = content()
    }
}

/// The Habla dot-waveform mark, alive. The 228 dots of the app icon are drawn in a single
/// GPU `Canvas` (cheap per frame, so it stays smooth) driven by one `TimelineView(.animation)`,
/// and only while the host view is on screen:
///  - a soft emphasis wave travels left to right: dots swell and brighten as it passes
///  - with Reduce Motion the mark is static
struct AnimatedMark: View {
    var size: CGFloat = 76
    var tint: Color = .primary
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        // ISOLATED in its own nested NSHostingView: a TimelineView tick invalidates its
        // hosting view's layout, and when that hosting view is the whole glass window,
        // every tick re-ran the window's Liquid Glass layout (~20% CPU measured while
        // the Home screen was frontmost). Nested, a tick re-lays only this tiny canvas.
        // Also: 12fps (plenty for the travelling wave) and fully paused when the
        // window isn't key - decoration never costs anything in the background.
        IsolatedAnimationHost {
            TimelineView(.animation(minimumInterval: 1.0 / 12.0, paused: reduceMotion || activeState == .inactive)) { timeline in
                let t = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
                Canvas { ctx, sz in draw(ctx, sz, t: t) }
                    .frame(width: size, height: size)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func draw(_ ctxIn: GraphicsContext, _ sz: CGSize, t: Double) {
        var ctx = ctxIn
        let W = sz.width, H = sz.height
        // The art content box is wider than tall (736:699); fit it inside the square
        // frame and center it, with a small inset so swollen dots never clip.
        let inset: CGFloat = 0.04
        let artW = W * (1 - 2 * inset), artH = artW * (699.0 / 736.4)
        let ox = (W - artW) / 2, oy = (H - artH) / 2
        let baseR = Self.dotRadius * artW
        for dot in Self.dots {
            // Emphasis wave: one crest travels across the mark about every 3.2s.
            let phase = t * 1.9 - Double(dot.x) * 4.5
            let lift = 0.5 + 0.5 * sin(phase)          // 0..1
            let r = baseR * (0.78 + 0.45 * lift)
            let cx = ox + dot.x * artW, cy = oy + dot.y * artH
            ctx.opacity = 0.55 + 0.45 * lift
            ctx.fill(Path(ellipseIn: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r)),
                     with: .color(tint))
        }
        ctx.opacity = 1
    }

    // Dot centers from waveform-nothing-final.svg, normalized to the art content box.
    static let dots: [CGPoint] = [
        CGPoint(x: 0.0163, y: 0.3927),
        CGPoint(x: 0.0163, y: 0.4464),
        CGPoint(x: 0.0163, y: 0.5000),
        CGPoint(x: 0.0163, y: 0.5536),
        CGPoint(x: 0.0163, y: 0.6073),
        CGPoint(x: 0.0671, y: 0.3927),
        CGPoint(x: 0.0671, y: 0.4464),
        CGPoint(x: 0.0671, y: 0.5000),
        CGPoint(x: 0.0671, y: 0.5536),
        CGPoint(x: 0.0671, y: 0.6073),
        CGPoint(x: 0.1181, y: 0.3391),
        CGPoint(x: 0.1181, y: 0.3927),
        CGPoint(x: 0.1181, y: 0.4464),
        CGPoint(x: 0.1181, y: 0.5000),
        CGPoint(x: 0.1181, y: 0.5536),
        CGPoint(x: 0.1181, y: 0.6073),
        CGPoint(x: 0.1181, y: 0.6609),
        CGPoint(x: 0.1689, y: 0.2854),
        CGPoint(x: 0.1689, y: 0.3391),
        CGPoint(x: 0.1689, y: 0.3927),
        CGPoint(x: 0.1689, y: 0.4464),
        CGPoint(x: 0.1689, y: 0.5000),
        CGPoint(x: 0.1689, y: 0.5536),
        CGPoint(x: 0.1689, y: 0.6073),
        CGPoint(x: 0.1689, y: 0.6609),
        CGPoint(x: 0.1689, y: 0.7146),
        CGPoint(x: 0.2200, y: 0.1245),
        CGPoint(x: 0.2200, y: 0.1781),
        CGPoint(x: 0.2200, y: 0.2318),
        CGPoint(x: 0.2200, y: 0.2854),
        CGPoint(x: 0.2200, y: 0.3391),
        CGPoint(x: 0.2200, y: 0.3927),
        CGPoint(x: 0.2200, y: 0.4464),
        CGPoint(x: 0.2200, y: 0.5000),
        CGPoint(x: 0.2200, y: 0.5536),
        CGPoint(x: 0.2200, y: 0.6073),
        CGPoint(x: 0.2200, y: 0.6609),
        CGPoint(x: 0.2200, y: 0.7146),
        CGPoint(x: 0.2200, y: 0.7682),
        CGPoint(x: 0.2200, y: 0.8219),
        CGPoint(x: 0.2200, y: 0.8755),
        CGPoint(x: 0.2708, y: 0.0172),
        CGPoint(x: 0.2708, y: 0.0708),
        CGPoint(x: 0.2708, y: 0.1245),
        CGPoint(x: 0.2708, y: 0.1781),
        CGPoint(x: 0.2708, y: 0.2318),
        CGPoint(x: 0.2708, y: 0.2854),
        CGPoint(x: 0.2708, y: 0.3391),
        CGPoint(x: 0.2708, y: 0.3927),
        CGPoint(x: 0.2708, y: 0.4464),
        CGPoint(x: 0.2708, y: 0.5000),
        CGPoint(x: 0.2708, y: 0.5536),
        CGPoint(x: 0.2708, y: 0.6073),
        CGPoint(x: 0.2708, y: 0.6609),
        CGPoint(x: 0.2708, y: 0.7146),
        CGPoint(x: 0.2708, y: 0.7682),
        CGPoint(x: 0.2708, y: 0.8219),
        CGPoint(x: 0.2708, y: 0.8755),
        CGPoint(x: 0.2708, y: 0.9292),
        CGPoint(x: 0.2708, y: 0.9828),
        CGPoint(x: 0.3218, y: 0.0172),
        CGPoint(x: 0.3218, y: 0.0708),
        CGPoint(x: 0.3218, y: 0.1245),
        CGPoint(x: 0.3218, y: 0.1781),
        CGPoint(x: 0.3218, y: 0.2318),
        CGPoint(x: 0.3218, y: 0.2854),
        CGPoint(x: 0.3218, y: 0.3391),
        CGPoint(x: 0.3218, y: 0.3927),
        CGPoint(x: 0.3218, y: 0.4464),
        CGPoint(x: 0.3218, y: 0.5000),
        CGPoint(x: 0.3218, y: 0.5536),
        CGPoint(x: 0.3218, y: 0.6073),
        CGPoint(x: 0.3218, y: 0.6609),
        CGPoint(x: 0.3218, y: 0.7146),
        CGPoint(x: 0.3218, y: 0.7682),
        CGPoint(x: 0.3218, y: 0.8219),
        CGPoint(x: 0.3218, y: 0.8755),
        CGPoint(x: 0.3218, y: 0.9292),
        CGPoint(x: 0.3218, y: 0.9828),
        CGPoint(x: 0.3726, y: 0.0708),
        CGPoint(x: 0.3726, y: 0.1245),
        CGPoint(x: 0.3726, y: 0.1781),
        CGPoint(x: 0.3726, y: 0.2318),
        CGPoint(x: 0.3726, y: 0.2854),
        CGPoint(x: 0.3726, y: 0.3391),
        CGPoint(x: 0.3726, y: 0.3927),
        CGPoint(x: 0.3726, y: 0.4464),
        CGPoint(x: 0.3726, y: 0.5000),
        CGPoint(x: 0.3726, y: 0.5536),
        CGPoint(x: 0.3726, y: 0.6073),
        CGPoint(x: 0.3726, y: 0.6609),
        CGPoint(x: 0.3726, y: 0.7146),
        CGPoint(x: 0.3726, y: 0.7682),
        CGPoint(x: 0.3726, y: 0.8219),
        CGPoint(x: 0.3726, y: 0.8755),
        CGPoint(x: 0.3726, y: 0.9292),
        CGPoint(x: 0.4237, y: 0.2318),
        CGPoint(x: 0.4237, y: 0.2854),
        CGPoint(x: 0.4237, y: 0.3391),
        CGPoint(x: 0.4237, y: 0.3927),
        CGPoint(x: 0.4237, y: 0.4464),
        CGPoint(x: 0.4237, y: 0.5000),
        CGPoint(x: 0.4237, y: 0.5536),
        CGPoint(x: 0.4237, y: 0.6073),
        CGPoint(x: 0.4237, y: 0.6609),
        CGPoint(x: 0.4237, y: 0.7146),
        CGPoint(x: 0.4237, y: 0.7682),
        CGPoint(x: 0.4745, y: 0.3391),
        CGPoint(x: 0.4745, y: 0.3927),
        CGPoint(x: 0.4745, y: 0.4464),
        CGPoint(x: 0.4745, y: 0.5000),
        CGPoint(x: 0.4745, y: 0.5536),
        CGPoint(x: 0.4745, y: 0.6073),
        CGPoint(x: 0.4745, y: 0.6609),
        CGPoint(x: 0.5255, y: 0.3391),
        CGPoint(x: 0.5255, y: 0.3927),
        CGPoint(x: 0.5255, y: 0.4464),
        CGPoint(x: 0.5255, y: 0.5000),
        CGPoint(x: 0.5255, y: 0.5536),
        CGPoint(x: 0.5255, y: 0.6073),
        CGPoint(x: 0.5255, y: 0.6609),
        CGPoint(x: 0.5763, y: 0.2318),
        CGPoint(x: 0.5763, y: 0.2854),
        CGPoint(x: 0.5763, y: 0.3391),
        CGPoint(x: 0.5763, y: 0.3927),
        CGPoint(x: 0.5763, y: 0.4464),
        CGPoint(x: 0.5763, y: 0.5000),
        CGPoint(x: 0.5763, y: 0.5536),
        CGPoint(x: 0.5763, y: 0.6073),
        CGPoint(x: 0.5763, y: 0.6609),
        CGPoint(x: 0.5763, y: 0.7146),
        CGPoint(x: 0.5763, y: 0.7682),
        CGPoint(x: 0.6274, y: 0.0708),
        CGPoint(x: 0.6274, y: 0.1245),
        CGPoint(x: 0.6274, y: 0.1781),
        CGPoint(x: 0.6274, y: 0.2318),
        CGPoint(x: 0.6274, y: 0.2854),
        CGPoint(x: 0.6274, y: 0.3391),
        CGPoint(x: 0.6274, y: 0.3927),
        CGPoint(x: 0.6274, y: 0.4464),
        CGPoint(x: 0.6274, y: 0.5000),
        CGPoint(x: 0.6274, y: 0.5536),
        CGPoint(x: 0.6274, y: 0.6073),
        CGPoint(x: 0.6274, y: 0.6609),
        CGPoint(x: 0.6274, y: 0.7146),
        CGPoint(x: 0.6274, y: 0.7682),
        CGPoint(x: 0.6274, y: 0.8219),
        CGPoint(x: 0.6274, y: 0.8755),
        CGPoint(x: 0.6274, y: 0.9292),
        CGPoint(x: 0.6782, y: 0.0172),
        CGPoint(x: 0.6782, y: 0.0708),
        CGPoint(x: 0.6782, y: 0.1245),
        CGPoint(x: 0.6782, y: 0.1781),
        CGPoint(x: 0.6782, y: 0.2318),
        CGPoint(x: 0.6782, y: 0.2854),
        CGPoint(x: 0.6782, y: 0.3391),
        CGPoint(x: 0.6782, y: 0.3927),
        CGPoint(x: 0.6782, y: 0.4464),
        CGPoint(x: 0.6782, y: 0.5000),
        CGPoint(x: 0.6782, y: 0.5536),
        CGPoint(x: 0.6782, y: 0.6073),
        CGPoint(x: 0.6782, y: 0.6609),
        CGPoint(x: 0.6782, y: 0.7146),
        CGPoint(x: 0.6782, y: 0.7682),
        CGPoint(x: 0.6782, y: 0.8219),
        CGPoint(x: 0.6782, y: 0.8755),
        CGPoint(x: 0.6782, y: 0.9292),
        CGPoint(x: 0.6782, y: 0.9828),
        CGPoint(x: 0.7292, y: 0.0172),
        CGPoint(x: 0.7292, y: 0.0708),
        CGPoint(x: 0.7292, y: 0.1245),
        CGPoint(x: 0.7292, y: 0.1781),
        CGPoint(x: 0.7292, y: 0.2318),
        CGPoint(x: 0.7292, y: 0.2854),
        CGPoint(x: 0.7292, y: 0.3391),
        CGPoint(x: 0.7292, y: 0.3927),
        CGPoint(x: 0.7292, y: 0.4464),
        CGPoint(x: 0.7292, y: 0.5000),
        CGPoint(x: 0.7292, y: 0.5536),
        CGPoint(x: 0.7292, y: 0.6073),
        CGPoint(x: 0.7292, y: 0.6609),
        CGPoint(x: 0.7292, y: 0.7146),
        CGPoint(x: 0.7292, y: 0.7682),
        CGPoint(x: 0.7292, y: 0.8219),
        CGPoint(x: 0.7292, y: 0.8755),
        CGPoint(x: 0.7292, y: 0.9292),
        CGPoint(x: 0.7292, y: 0.9828),
        CGPoint(x: 0.7800, y: 0.1245),
        CGPoint(x: 0.7800, y: 0.1781),
        CGPoint(x: 0.7800, y: 0.2318),
        CGPoint(x: 0.7800, y: 0.2854),
        CGPoint(x: 0.7800, y: 0.3391),
        CGPoint(x: 0.7800, y: 0.3927),
        CGPoint(x: 0.7800, y: 0.4464),
        CGPoint(x: 0.7800, y: 0.5000),
        CGPoint(x: 0.7800, y: 0.5536),
        CGPoint(x: 0.7800, y: 0.6073),
        CGPoint(x: 0.7800, y: 0.6609),
        CGPoint(x: 0.7800, y: 0.7146),
        CGPoint(x: 0.7800, y: 0.7682),
        CGPoint(x: 0.7800, y: 0.8219),
        CGPoint(x: 0.7800, y: 0.8755),
        CGPoint(x: 0.8311, y: 0.2854),
        CGPoint(x: 0.8311, y: 0.3391),
        CGPoint(x: 0.8311, y: 0.3927),
        CGPoint(x: 0.8311, y: 0.4464),
        CGPoint(x: 0.8311, y: 0.5000),
        CGPoint(x: 0.8311, y: 0.5536),
        CGPoint(x: 0.8311, y: 0.6073),
        CGPoint(x: 0.8311, y: 0.6609),
        CGPoint(x: 0.8311, y: 0.7146),
        CGPoint(x: 0.8819, y: 0.3391),
        CGPoint(x: 0.8819, y: 0.3927),
        CGPoint(x: 0.8819, y: 0.4464),
        CGPoint(x: 0.8819, y: 0.5000),
        CGPoint(x: 0.8819, y: 0.5536),
        CGPoint(x: 0.8819, y: 0.6073),
        CGPoint(x: 0.8819, y: 0.6609),
        CGPoint(x: 0.9329, y: 0.3927),
        CGPoint(x: 0.9329, y: 0.4464),
        CGPoint(x: 0.9329, y: 0.5000),
        CGPoint(x: 0.9329, y: 0.5536),
        CGPoint(x: 0.9329, y: 0.6073),
        CGPoint(x: 0.9837, y: 0.3927),
        CGPoint(x: 0.9837, y: 0.4464),
        CGPoint(x: 0.9837, y: 0.5000),
        CGPoint(x: 0.9837, y: 0.5536),
        CGPoint(x: 0.9837, y: 0.6073),
    ]
    static let dotRadius: CGFloat = 0.01630 // fraction of width
}

/// The mark at rest: no timeline, no swell. Dots keep the fixed
/// left-to-right falloff of the artwork at one tint, so a logo
/// never pulses behind its wordmark.
struct StaticMark: View {
    var size: CGFloat = 30
    var tint: Color = .primary

    var body: some View {
        Canvas { ctx, canvasSize in
            let artW = canvasSize.width * 0.92, artH = artW * (699.0 / 736.4)
            let originX = (canvasSize.width - artW) / 2, originY = (canvasSize.height - artH) / 2
            let radius = AnimatedMark.dotRadius * artW
            for dot in AnimatedMark.dots {
                ctx.opacity = 1 - 0.55 * dot.x
                let center = CGPoint(x: originX + dot.x * artW, y: originY + dot.y * artH)
                ctx.fill(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)),
                         with: .color(tint))
            }
            ctx.opacity = 1
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
