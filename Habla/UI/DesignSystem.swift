import SwiftUI

/// Habla's shared visual language: flat cards with hairline borders, Geist
/// type, and one spacing scale for everything. No glass, no shadows: the
/// `Nothing*` tokens (NothingTheme.swift) carry the look, and these
/// primitives apply them so every page matches.
enum Space {
    static let xs: CGFloat = 4
    static let s: CGFloat = 6
    static let m: CGFloat = 10
    static let l: CGFloat = 14
}

enum Metrics {
    static let cardRadius: CGFloat = 18
    static let sectionRadius: CGFloat = 18
    /// Floating panels (HUD, menu-bar popovers) sit one notch tighter than in-page cards.
    static let panelRadius: CGFloat = 14
    static let innerRadius: CGFloat = 10
    static let badgeRadius: CGFloat = 9
    static let cardPad: CGFloat = 14
    static let gap: CGFloat = 14
    /// Cap for page content so cards stay readable instead of stretching across wide windows.
    static let pageWidth: CGFloat = 680
}

private struct AnimatedListChanges<Value: Equatable>: ViewModifier {
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: value)
    }
}

extension View {
    /// Animate list inserts, deletes, and moves. Pass row IDs only,
    /// such as `items.map(\.id)`: whole values fire per keystroke.
    func animatedListChanges<Value: Equatable>(value: Value) -> some View {
        modifier(AnimatedListChanges(value: value))
    }
}

/// Push the pointing-hand cursor while the pointer is over a control.
/// Pop the cursor on exit, on disable, and on disappear. Keep the push
/// and pop counts equal.
private struct PointerCursorModifier: ViewModifier {
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .onHover { inside in setHovering(inside && isEnabled) }
            .onChange(of: isEnabled) { _, enabled in
                if !enabled { setHovering(false) }
            }
            .onDisappear { setHovering(false) }
    }

    private func setHovering(_ inside: Bool) {
        guard inside != hovering else { return }
        hovering = inside
        if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
    }
}

/// Show the pointing-hand cursor and a hover fill on a clickable control.
/// The fill paints behind the label. The wash paints over a fill that the
/// label already owns, such as `innerWell`. A disabled control shows
/// neither effect.
private struct ClickableHoverModifier: ViewModifier {
    var cornerRadius: CGFloat = 8
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    private var active: Bool { hovering && isEnabled }

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(active ? NothingColor.cardHover : Color.clear)
                    .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(active ? NothingColor.ink.opacity(0.07) : Color.clear)
                    .allowsHitTesting(false)
            }
            .animation(.easeOut(duration: 0.12), value: active)
            .onHover { inside in setHovering(inside) }
            .onChange(of: isEnabled) { _, enabled in
                if !enabled { setHovering(false) }
            }
            .onDisappear { setHovering(false) }
    }

    private func setHovering(_ inside: Bool) {
        let next = inside && isEnabled
        guard next != hovering else { return }
        hovering = next
        if next { NSCursor.pointingHand.push() } else { NSCursor.pop() }
    }
}

extension View {
    /// Show the pointing-hand cursor on hover. Add no fill change.
    func pointerCursor() -> some View { modifier(PointerCursorModifier()) }

    /// Show the pointing-hand cursor and the shared hover fill on hover.
    /// Use this on every plain button and custom clickable control.
    func clickableHover(cornerRadius: CGFloat = 8) -> some View {
        modifier(ClickableHoverModifier(cornerRadius: cornerRadius))
    }
}

extension LinearGradient {
    static let yapAccent = LinearGradient(colors: [.accentColor, Color(white: 0.55)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing)
    static let yapAccentWide = LinearGradient(colors: [.accentColor, Color(white: 0.55), Color(white: 0.82)],
                                              startPoint: .leading, endPoint: .trailing)
}

/// The app window ground. Use one flat colour in each scheme.
/// Set no blur here. The flat ground carries each later flat page.
struct AppWindowBackground: View {
    var body: some View {
        NothingColor.ground
            .ignoresSafeArea()
    }
}

extension View {
    /// The colored-icon treatment: a tint at reduced opacity, so icons sit
    /// a step below solid text. Pairs with the global
    /// `.symbolRenderingMode(.hierarchical)`. Use this in place of
    /// `.foregroundStyle(color)` on any colored icon.
    func iconTint(_ color: Color, opacity: Double = 0.85) -> some View {
        foregroundStyle(color.opacity(opacity))
    }
}

/// A tinted SF Symbol on a flat inner well (see `innerWell`).
struct IconBadge: View {
    let symbol: String
    var tint: Color = .accentColor
    var size: CGFloat = 32

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .semibold))
            .iconTint(tint)
            .frame(width: size, height: size)
            .innerWell(radius: Metrics.badgeRadius)
            .accessibilityHidden(true)
    }
}

/// The workhorse container: a flat card (panel fill, hairline border).
struct CardSection<Content: View>: View {
    let title: Text
    var subtitle: Text?
    @ViewBuilder var content: () -> Content

    /// A literal is a localizable key, the way SwiftUI's own Text treats one.
    init(_ title: LocalizedStringKey, subtitle: LocalizedStringKey? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = Text(title)
        self.subtitle = subtitle.map { Text($0) }
        self.content = content
    }
    /// A computed string is shown as it is.
    init<S: StringProtocol>(verbatim title: S, subtitle: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = Text(title)
        self.subtitle = subtitle.map { Text($0) }
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                title
                    .font(NothingFont.ui(13.5, weight: .semibold))
                    .foregroundStyle(NothingColor.ink)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    subtitle.font(NothingFont.ui(12))
                        .foregroundStyle(NothingColor.soft)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Metrics.cardPad)
        .flatCardSurface()
    }
}

/// Indented sub-options that hang off a parent control, with a hairline guide.
struct SubOptions<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        HStack(alignment: .top, spacing: Space.m) {
            Rectangle()
                .fill(NothingColor.line)
                .frame(width: 1)
                .padding(.vertical, 2)
            VStack(alignment: .leading, spacing: Space.s + 2) { content() }
        }
        .padding(.leading, Space.m)
    }
}

/// A label-and-control row that stays on one line while it fits and stacks into two lines
/// when the page is too narrow. Key-binding rows use it: the label, trigger picker, and
/// recorder field have a combined ideal width near 500 pt, and in a plain HStack the row
/// truncated the label and squeezed the picker long before the window reached its minimum.
struct AdaptiveRow<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                leading()
                Spacer(minLength: 8)
                trailing()
            }
            VStack(alignment: .leading, spacing: 6) {
                leading()
                trailing()
            }
        }
    }
}

/// The settings-page scaffold: flat cards on the window ground, capped to a readable
/// width and centered.
struct SettingsPage<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        // Scroll indicators stay automatic (the system default): in a short window a page
        // that hides them gives no sign that more content sits below the fold.
        // The column is fluid: capped at pageWidth, but never wider than the pane.
        // The window floor leaves a 480pt pane; a fixed 680pt column centred itself
        // over the sidebar at small window sizes and lost its container.
        // No GeometryReader around the ScrollView: sizing the scroll view
        // from a reader proposal left the wheel dead in these pages (the
        // scrollbar still dragged). A flexible maxWidth cap centres the
        // same column and keeps standard wheel scrolling.
        // No header fade: the old opt-in overlay sat over the first 76pt at
        // rest, washing the mode editor title, subtitle, and Use This Mode
        // button to near-invisible (QA3 048/071). Content cuts clean at the
        // pane top, like every other page.
        // Lazy stack: build each card only as it nears the view.
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.gap) { content() }
                .padding(20)
                .frame(maxWidth: Metrics.pageWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
    }
}

/// The hover-aware well fill. Keep hover state in the modifier.
/// A disabled control keeps the rest fill.
private struct HoverWellModifier: ViewModifier {
    var radius: CGFloat = 8
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(hovering && isEnabled ? NothingColor.cardHover : NothingColor.cardAlt))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(NothingColor.line, lineWidth: 1))
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onHover { hovering = $0 && isEnabled }
    }
}

extension View {
    /// The flat standalone card surface (panel fill, hairline border) for
    /// one-off cards that are not CardSections.
    func flatCardSurface() -> some View {
        background(RoundedRectangle(cornerRadius: NothingRadius.card, style: .continuous)
            .fill(NothingColor.panel))
            .overlay(RoundedRectangle(cornerRadius: NothingRadius.card, style: .continuous)
                .strokeBorder(NothingColor.lineSoft, lineWidth: 1))
    }

    /// THE single flat inner-surface style, for anything nested INSIDE a card: inset elements
    /// (icon badges, text wells, fields, tiles). One step below the card: cardAlt fill
    /// with a hairline border. Do not use this for a standalone card or row on a page;
    /// standalone cards use `flatCardSurface`.
    func innerWell(radius: CGFloat = 8) -> some View {
        self
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(NothingColor.cardAlt))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(NothingColor.line, lineWidth: 1))
    }

    /// The `innerWell` surface for a clickable label. The fill steps up
    /// to `cardHover` while the pointer is over the label. Pair this
    /// with `pointerCursor` or `clickableHover` on the control.
    func hoverWell(radius: CGFloat = 8) -> some View {
        modifier(HoverWellModifier(radius: radius))
    }

    /// Rounded well for TextEditors so they sit inside cards, in the shared surface style.
    func editorBox(minHeight: CGFloat) -> some View {
        self
            .scrollContentBackground(.hidden)
            .padding(6)
            .frame(minHeight: minHeight)
            .innerWell(radius: Metrics.innerRadius)
    }
}

/// A compact inline search field used to filter lists (commands, dictionary entries).
struct SearchField: View {
    @Binding var text: String
    var prompt: String = String(localized: "Search")

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(NothingColor.faint)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(NothingFont.ui(13))
                .foregroundStyle(NothingColor.ink)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(NothingColor.faint)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("Clear search")
                .clickableHover(cornerRadius: 6)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: NothingRadius.button, style: .continuous)
            .fill(NothingColor.cardAlt))
        .overlay(RoundedRectangle(cornerRadius: NothingRadius.button, style: .continuous)
            .strokeBorder(NothingColor.line, lineWidth: 1))
    }
}

/// The standard explanatory caption placed under a control.
struct Caption: View {
    let text: Text
    /// A literal is a localizable key, the way SwiftUI's own Text treats one.
    init(_ key: LocalizedStringKey) { self.text = Text(key) }
    /// A computed string is shown as it is.
    init<S: StringProtocol>(verbatim text: S) { self.text = Text(text) }
    var body: some View {
        // soft, not faint: captions are body text and must keep near-secondary contrast.
        text.font(NothingFont.ui(12)).foregroundStyle(NothingColor.soft)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A caption with links that wrap WITH the sentence, not beside it. Markdown links whose
/// URL is `yap://<destination>` jump to that sidebar page ("dictation", "quickEdit",
/// "models", ...). A long caption next to a separate link Button put the link on its own,
/// vertically centred beside a wrapped block, which read as a stray right-aligned button.
struct LinkCaption: View {
    let markdown: String
    /// A literal is a localizable key; the translation is the markdown shown.
    init(_ markdown: LocalizedStringResource) { self.markdown = String(localized: markdown) }
    init(verbatim markdown: String) { self.markdown = markdown }
    var body: some View {
        Text(attributed)
            .font(NothingFont.ui(12)).foregroundStyle(NothingColor.soft)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "yap", let page = url.host, !page.isEmpty else { return .systemAction }
                NotificationCenter.default.post(name: .yapShowDestination, object: page)
                return .handled
            })
    }
    private var attributed: AttributedString {
        (try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(markdown)
    }
}

/// A changelog point, with any [label](yap://page) in it as a working link. The notes name
/// where a setting lives, and naming a place the reader then has to hunt for is worse than
/// not naming it.
struct ChangelogPoint: View {
    let text: String
    var font: Font = .callout

    var body: some View {
        Text(attributed)
            .font(font)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "yap", let page = url.host, !page.isEmpty else { return .systemAction }
                NotificationCenter.default.post(name: .yapShowDestination, object: page)
                return .handled
            })
    }

    private var attributed: AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

/// Small flat status marker: tinted mono text on the cardAlt fill, hairline border.
struct StatusPill: View {
    let text: String
    var tint: Color = .accentColor
    var body: some View {
        Text(text)
            .font(NothingFont.mono(10, weight: .medium))
            .tracking(0.5)
            .lineLimit(1)
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: NothingRadius.button, style: .continuous)
                .fill(NothingColor.cardAlt))
            .overlay(RoundedRectangle(cornerRadius: NothingRadius.button, style: .continuous)
                .strokeBorder(tint, lineWidth: 1))
    }
}

/// A glance stat: small tertiary label under a monospaced semibold value,
/// used for the Home dictation stats.
struct StatPill: View {
    let value: String
    let label: String
    init(_ value: String, _ label: String) {
        self.value = value
        self.label = label
    }
    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
                // No numericText roll: these values update every 2s (the Energy
                // sampler), and rolling digits overlap into a smeared ghost
                // mid-animation (QA3 091). A clean jump stays legible.
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

/// A titled row with a leading badge and trailing accessory.
struct BadgeRow<Trailing: View>: View {
    let symbol: String
    var tint: Color = .accentColor
    let title: String
    var subtitle: String?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: Space.m + 2) {
            IconBadge(symbol: symbol, tint: tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Space.s)
            trailing()
        }
    }
}

/// Hover-lift feature tile on glass: gradient icon, soft glass fill that brightens, gentle
/// scale on hover (respecting Reduce Motion).
struct FeatureCardButton: View {
    let icon: String
    let title: String
    let detail: String
    var tint: Color = .accentColor
    let action: () -> Void

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: Space.m) {
                Image(systemName: icon)
                    .font(.system(size: 18))
                    .foregroundStyle(hovering ? AnyShapeStyle(Color.accentColor)
                                              : AnyShapeStyle(Color.secondary.opacity(0.6)))
                    .frame(width: 24, height: 24)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
            .innerWell(radius: Metrics.innerRadius + 2)
            .overlay(RoundedRectangle(cornerRadius: Metrics.innerRadius + 2, style: .continuous)
                .stroke(hovering ? Color.accentColor.opacity(0.5) : .clear, lineWidth: 1))
            .scaleEffect(hovering && !reduceMotion ? 1.02 : 1.0)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .contentShape(RoundedRectangle(cornerRadius: Metrics.innerRadius + 2))
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .pointerCursor()
        .help(detail)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityHint(detail)
    }
}

/// Tip / callout row with a gradient-tinted leading icon.
struct TipRow: View {
    var icon: String = "lightbulb.fill"
    var tint: Color = .accentColor
    let title: String
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: Space.m) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 22, alignment: .center)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption.weight(.semibold))
                Text(message).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The modern replacement for the legacy segmented Picker: a row of capsule chips in the same
/// language as the dictation panel's mode chips - the selected chip gets the accent-tinted capsule
/// and stroke, the rest stay quiet neutral capsules. Use for tab rows and filter bars.
struct CapsuleSegments<Value: Hashable>: View {
    var options: [(value: Value, label: String)]
    @Binding var selection: Value
    var font: Font = .caption

    var body: some View {
        HStack(spacing: 5) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let isCurrent = option.value == selection
                Button { selection = option.value } label: {
                    Text(option.label)
                        .font(font.weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent ? .primary : .secondary)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(isCurrent ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.06),
                                    in: Capsule())
                        .overlay(Capsule().stroke(isCurrent ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.12),
                                                  lineWidth: 0.5))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .clickableHover(cornerRadius: 14)
                .accessibilityAddTraits(isCurrent ? [.isSelected] : [])
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// A single on/off filter chip in the same capsule language (e.g. "AI only").
struct CapsuleToggleChip: View {
    let label: String
    @Binding var isOn: Bool
    var font: Font = .caption

    var body: some View {
        Button { isOn.toggle() } label: {
            Text(label)
                .font(font.weight(isOn ? .semibold : .regular))
                .foregroundStyle(isOn ? .primary : .secondary)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(isOn ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.06), in: Capsule())
                .overlay(Capsule().stroke(isOn ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.12),
                                          lineWidth: 0.5))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .clickableHover(cornerRadius: 14)
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
    }
}

/// One flat button look across the whole app. Use a solid fill. Use no gradient. Use no glass sheen.
/// Prominent uses the prominent fill pair. Secondary uses a subtle neutral fill.
/// A custom tint gives a prominent button that solid fill. It gives a secondary button that label color.
struct SolidButton: ButtonStyle {
    var tint: Color? = nil
    var prominent: Bool = true
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        // A secondary button with a custom tint (e.g. .red for destructive) shows the tint
        // in the label on the neutral capsule. That form matches the destructive-text idiom.
        let foreground: AnyShapeStyle = if prominent {
            AnyShapeStyle(tint?.readableForeground ?? Color.yapOnProminent)
        } else if let tint {
            AnyShapeStyle(tint)
        } else {
            AnyShapeStyle(.primary)
        }
        let background: AnyShapeStyle = prominent
            ? AnyShapeStyle(tint ?? Color.yapProminentFill)
            : AnyShapeStyle(Color.secondary.opacity(0.16))
        return SolidButtonLabel(configuration: configuration, foreground: foreground,
                                background: background, prominent: prominent,
                                isEnabled: isEnabled)
    }
}

/// The rendered `SolidButton` label. Keep hover state here. A
/// `ButtonStyle` value can hold no state.
private struct SolidButtonLabel: View {
    let configuration: ButtonStyle.Configuration
    let foreground: AnyShapeStyle
    let background: AnyShapeStyle
    let prominent: Bool
    let isEnabled: Bool
    @State private var hovering = false

    var body: some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(foreground)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(background, in: Capsule())
            .overlay {
                if prominent { Capsule().stroke(Color.primary.opacity(0.14), lineWidth: 0.5) }
            }
            .overlay {
                Capsule()
                    .fill(hovering && isEnabled ? NothingColor.ink.opacity(prominent ? 0.10 : 0.06) : Color.clear)
                    .allowsHitTesting(false)
            }
            .contentShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.72 : 1.0) : 0.4)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .modifier(PointerCursorModifier())
            .onHover { hovering = $0 && isEnabled }
    }
}

extension ButtonStyle where Self == SolidButton {
    static var solid: SolidButton { SolidButton(prominent: true) }
    static var solidSecondary: SolidButton { SolidButton(prominent: false) }
}

extension Color {
    /// A calm, muted red for the recording state - not the harsh bright system red.
    static let yapRecord = Color(red: 0.80, green: 0.31, blue: 0.33)
    /// The solid fill for a prominent control. Use this fill only with `yapOnProminent`.
    /// The accent keeps the ink and tint jobs. This fill keeps the solid-background job.
    static let yapProminentFill = Color("ProminentFill")
    /// The label color on `yapProminentFill`. The asset pair holds contrast in each mode.
    static let yapOnProminent = Color("OnProminentFill")
}

// MARK: Stored color values

extension Color {
    /// Parse "#RRGGBB" / "RRGGBB" into a Color. An invalid string returns nil.
    /// The caller uses a safe fallback value.
    init?(hexString: String) {
        var hex = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }

    /// "#RRGGBB" for storage. The conversion uses sRGB. System colors resolve first.
    var hexString: String {
        let ns = NSColor(self).usingColorSpace(.sRGB) ?? .controlAccentColor
        return String(format: "#%02X%02X%02X",
                      Int(round(ns.redComponent * 255)),
                      Int(round(ns.greenComponent * 255)),
                      Int(round(ns.blueComponent * 255)))
    }

    var srgbComponents: (red: Double, green: Double, blue: Double)? {
        guard let ns = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        return (Double(ns.redComponent), Double(ns.greenComponent), Double(ns.blueComponent))
    }

    var relativeLuminance: Double? {
        guard let c = srgbComponents else { return nil }
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(c.red) + 0.7152 * linear(c.green) + 0.0722 * linear(c.blue)
    }

    static func contrastRatio(luminance a: Double, luminance b: Double) -> Double {
        (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    var readableForeground: Color {
        guard let lum = relativeLuminance else { return .white }
        return Self.contrastRatio(luminance: lum, luminance: 1) >= 3 ? .white : .black
    }
}

extension AppSettings {
    /// The stored accent from an old file. The fixed theme does not use it. The value
    /// stays in storage so old files load without loss.
    var customAccent: Color? {
        guard let hex = accentColorHex else { return nil }
        return Color(hexString: hex)
    }
    /// The pop-up wave color. A nil value follows the app accent.
    var waveTint: Color? {
        switch waveColorStyle {
        case .accent: return customAccent
        case .rgb:    return nil
        case .custom: return waveColorHex.flatMap { Color(hexString: $0) }
        }
    }
    /// True when the wave cycles the spectrum.
    var waveIsRGB: Bool { waveColorStyle == .rgb }
    /// The wave treatment for the dictation pop-up.
    var waveStyle: WaveStyle {
        WaveStyle(tint: waveTint, rainbow: waveIsRGB, strength: waveStrength,
                  rgbSpeed: waveRGBSpeed, rgbSpread: waveRGBSpread)
    }
    /// The wave and glass treatment for the Quick Edit card.
    var quickEditWaveStyle: WaveStyle {
        let tint: Color?
        switch quickEditWaveColorStyle {
        case .accent: tint = customAccent
        case .rgb: tint = nil
        case .custom: tint = quickEditWaveColorHex.flatMap { Color(hexString: $0) }
        }
        return WaveStyle(tint: tint, rainbow: quickEditWaveColorStyle == .rgb, strength: quickEditWaveStrength,
                         rgbSpeed: quickEditWaveRGBSpeed, rgbSpread: quickEditWaveRGBSpread)
    }
    var quickEditTint: Color? {
        guard quickEditTintStrength > 0.01 else { return nil }
        switch quickEditTintStyle {
        case .off: return nil
        case .accent: return customAccent ?? .accentColor
        case .custom: return quickEditTintHex.flatMap { Color(hexString: $0) }
        case .rainbow:
            let hue = (Date().timeIntervalSinceReferenceDate * quickEditRGBSpeed / 12).truncatingRemainder(dividingBy: 1)
            return Color(hue: hue < 0 ? hue + 1 : hue, saturation: 0.85, brightness: 1)
        }
    }
    var panelTint: Color? {
        guard panelTintStrength > 0.01 else { return nil }
        switch panelTintStyle {
        case .off: return nil
        case .accent: return customAccent ?? .accentColor
        case .custom: return panelTintHex.flatMap { Color(hexString: $0) }
        case .rainbow:
            // The live panel runs its own hue cycle. This value feeds previews only.
            let hue = (Date().timeIntervalSinceReferenceDate * panelRGBSpeed / 12).truncatingRemainder(dividingBy: 1)
            return Color(hue: hue < 0 ? hue + 1 : hue, saturation: 0.85, brightness: 1)
        }
    }
}

/// Debug-only "older macOS" look preview: launching with YAP_LEGACY_LOOK=1 forces every
/// macOS 26 availability gate down its fallback branch, so the pre-26 appearance (real
/// materials instead of Liquid Glass, static gradients instead of mesh) can be eyeballed
/// on this machine. Compiled to a constant false in Release.
enum CompatPreview {
    #if DEBUG
    static let legacy = ProcessInfo.processInfo.environment["YAP_LEGACY_LOOK"] == "1"
    #else
    static let legacy = false
    #endif
}

/// Shows its content only in light mode; renders nothing in dark mode.
private struct LightModeOnly: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        if scheme == .light { content } else { EmptyView() }
    }
}

extension View {
    func lightModeOnly() -> some View { modifier(LightModeOnly()) }

    /// Thin-material window background where the placement API exists (macOS 15+); older
    /// systems keep the default popover chrome, which is already a material.
    @ViewBuilder
    func yapWindowBackground() -> some View {
        if #available(macOS 15.0, *), !CompatPreview.legacy {
            self.containerBackground(.ultraThinMaterial, for: .window)
        } else {
            self
        }
    }

    /// Liquid Glass on macOS 26, a thin material in the same shape on older systems - the
    /// single compat point for every card/panel/button glass in the app.
    @ViewBuilder
    func yapGlass<S: Shape>(in shape: S) -> some View {
        if #available(macOS 26.0, *), !CompatPreview.legacy {
            self.glassEffect(.regular, in: shape)
                // A hairline edge that only shows in light mode, where a white card on a
                // pale ground had no visible boundary at all.
                .overlay(shape.stroke(Color.primary.opacity(0.10), lineWidth: 0.5).lightModeOnly())
        } else {
            self.background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(.white.opacity(0.12), lineWidth: 0.8))
        }
    }

    /// The prominent interactive glass for the Welcome CTA. The tint is the prominent fill.
    /// The label uses the paired label color. A pre-26 system uses a solid prominent capsule.
    @ViewBuilder
    func yapGlassProminent<S: Shape>(in shape: S) -> some View {
        if #available(macOS 26.0, *), !CompatPreview.legacy {
            self.glassEffect(.regular.tint(.yapProminentFill).interactive(), in: shape)
        } else {
            self.background(Color.yapProminentFill.opacity(0.9), in: shape)
        }
    }
}

/// Name capture that can't saw off its own branch: typing into a field bound straight to
/// settings.userName flipped the "name is empty" condition on the FIRST keystroke, and SwiftUI
/// removed the very field being typed into. This edits a local draft and commits on Return
/// (or when the field leaves the screen), so the row stays put while you type.
struct NameCaptureField: View {
    @Environment(AppState.self) private var state
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            TextField("Your name, e.g. Ryleigh", text: $draft).accessibilityLabel("Your name")
                .textFieldStyle(.plain)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .innerWell(radius: 7)
                .frame(maxWidth: 260)
                .onSubmit { commit() }
            if !draft.trimmingCharacters(in: .whitespaces).isEmpty {
                Text("Press Return to save.")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .onDisappear { commit() }
    }

    private func commit() {
        let name = draft.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        state.settings.userName = name
    }
}

/// The one flat selection chip: filled one step up with a checkmark when selected.
/// With no action it renders as a label only (menu labels).
struct FlatChip: View {
    var label: String
    var selected: Bool
    var icon: String?
    var action: (() -> Void)?

    var body: some View {
        // The checkmark owns no space until selected: its slot width and
        // the gap after it animate 0 -> 12 (+5), so the chip width, label
        // position, and check fade move together. The glyph hugs the
        // slot's leading edge, so it fades in place instead of sliding as
        // the slot widens. The label weight stays constant: a weight swap
        // would jump the text width instantly, so the deselected chip
        // would snap narrower instead of gliding with the selected one.
        let content = HStack(spacing: 0) {
            Image(systemName: "checkmark").font(.system(size: 9, weight: .semibold))
                .frame(width: selected ? 12 : 0, alignment: .leading)
                .opacity(selected ? 1 : 0)
                .clipped()
                .padding(.trailing, selected ? 5 : 0)
            if let icon {
                Image(systemName: icon).font(.system(size: 11))
                    .padding(.trailing, 5)
            }
            // Chip labels stay on one line (the History mode filter shows a
            // user mode name): wrap would stretch the whole filter bar tall.
            Text(label).lineLimit(1)
        }
        .font(NothingFont.ui(12.5, weight: .medium))
        .foregroundStyle(selected ? NothingColor.ink : NothingColor.soft)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: NothingRadius.button, style: .continuous)
            .fill(selected ? NothingColor.cardHover : NothingColor.cardAlt))
        .overlay(RoundedRectangle(cornerRadius: NothingRadius.button, style: .continuous)
                .strokeBorder(selected ? NothingColor.line : NothingColor.lineSoft, lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: NothingRadius.button, style: .continuous))
        // The press runs in an explicit transaction, so the chip that
        // gains selection and the chip that loses it animate their
        // widths in the same motion and the whole row shuffles
        // together. The implicit animation at the root covers changes
        // that arrive without a press here (menu labels).
        Group {
            if let action {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { action() }
                } label: {
                    content
                }
                .buttonStyle(.plain)
                .clickableHover(cornerRadius: NothingRadius.button)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            } else {
                content
            }
        }
        .animation(.easeOut(duration: 0.2), value: selected)
    }
}

/// The one hairline rule.
struct FlatHairline: View {
    var body: some View {
        Rectangle().fill(NothingColor.lineSoft).frame(height: 1)
    }
}

/// A keycap: a key name in a small bordered cap.
struct FlatKeycap: View {
    enum Size { case standard, small }
    var text: String
    var size: Size = .standard

    var body: some View {
        switch size {
        case .standard:
            Text(text)
                .font(NothingFont.ui(12, weight: .semibold))
                .foregroundStyle(NothingColor.soft)
                .frame(minWidth: 34, minHeight: 26)
                .background(NothingColor.cardAlt, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(NothingColor.line, lineWidth: 1))
        case .small:
            Text(text)
                .font(NothingFont.mono(10.5, weight: .medium))
                .foregroundStyle(NothingColor.soft)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 4).fill(NothingColor.cardAlt))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(NothingColor.line, lineWidth: 1))
        }
    }
}

/// A caption whose folder-name phrase reads as a link and reveals that folder in Finder.
/// For every settings line that says "…in the app's data folder" - the folder name is the
/// obvious thing to click, so it is one.
struct FolderCaption: View {
    var prefix: String
    var linkText: String
    var url: URL
    var suffix: String = ""

    var body: some View {
        (Text(prefix)
         + Text(linkText).foregroundColor(.accentColor).underline()
         + Text(suffix))
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .onTapGesture { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            .pointerCursor()
            .help("Open in Finder")
    }
}
