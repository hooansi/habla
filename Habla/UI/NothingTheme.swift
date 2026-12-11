import SwiftUI
import AppKit
import CoreText

// The flat Nothing theme. Keep every value in this file.
// Get colours, radii, and fonts from here. Set no hex value in a view.
// Dark is the primary scheme. Light uses the same roles.
// Yellow marks the live microphone only. Use it for no other state.

enum NothingRadius {
    static let panel: CGFloat = 20
    static let card: CGFloat = 14
    static let button: CGFloat = 6
    static let strip: CGFloat = 8
}

enum NothingColor {
    static let ground = dynamic(dark: 0x121212, light: 0xF4F4F2)
    static let panel = dynamic(dark: 0x1C1C1C, light: 0xFFFFFF)
    static let panelAlt = dynamic(dark: 0x181818, light: 0xFBFBFA)
    static let card = dynamic(dark: 0x292929, light: 0xF2F2EF)
    static let cardAlt = dynamic(dark: 0x232323, light: 0xF6F6F3)
    static let cardHover = dynamic(dark: 0x2E2E2E, light: 0xEAEAE6)
    static let ink = dynamic(dark: 0xF2F2F2, light: 0x1C1C1C)
    static let soft = dynamic(dark: 0x9B9B9B, light: 0x6B6B68)
    static let faint = dynamic(dark: 0x6E6E6E, light: 0x8F8F8A)
    static let line = dynamic(dark: 0x3A3A3A, light: 0xD9D9D6)
    static let lineSoft = dynamic(dark: 0x2C2C2C, light: 0xE4E4E1)
    // Accent fills shapes. AccentText sets text. Keep the two apart.
    // Light text uses a dark gold. Raw gold fails contrast on white.
    static let accent = dynamic(dark: 0xFFC700, light: 0xE0A800)
    static let accentText = dynamic(dark: 0xFFC700, light: 0x8A6D00)
    // The strip wash. Keep it faint in each scheme.
    static let accentSoft = dynamic(dark: 0xFFC700, light: 0xE0A800, darkAlpha: 0.07, lightAlpha: 0.10)
    static let ready = dynamic(dark: 0x8AA88A, light: 0x7BA05B)
    // The one alert colour. Use it for the error dot and error marks only.
    static let alert = dynamic(dark: 0xFF9F0A, light: 0xE67700)
    static let chrome = dynamic(dark: 0x1E1E1E, light: 0xECECEA)

    // One token serves both schemes. The provider reads the appearance.
    private static func dynamic(dark: UInt32, light: UInt32, darkAlpha: CGFloat = 1, lightAlpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return Self.color(isDark ? dark : light, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }

    private static func color(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: alpha)
    }
}

enum NothingFont {
    // UI text. Map each weight to one static file.
    // Clamp weights with no file to the nearest file.
    static func ui(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        let name: String
        switch weight {
        case .medium: name = "Geist-Medium"
        case .semibold: name = "Geist-SemiBold"
        case .bold, .heavy, .black: name = "Geist-Bold"
        default: name = "Geist-Regular"
        }
        return .custom(name, size: size)
    }

    // Code, keys, and micro-labels.
    static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        let name: String
        switch weight {
        case .medium: name = "GeistMono-Medium"
        case .semibold, .bold, .heavy, .black: name = "GeistMono-SemiBold"
        default: name = "GeistMono-Regular"
        }
        return .custom(name, size: size)
    }

    // Display headings only. Set no body text in this font.
    static func display(_ size: CGFloat, italic: Bool = false) -> Font {
        .custom(italic ? "InstrumentSerif-Italic" : "InstrumentSerif-Regular", size: size)
    }

    // Timers, tile numerals, and step numbers only.
    static func dot(_ size: CGFloat) -> Font {
        .custom("NothingFont5x7", size: size)
    }

    // Register each bundled font file with this process.
    // Call this once at launch. Call it before the first view draws.
    // The Info.plist font path does the same job. Keep both paths.
    // A missed folder layout then breaks no text.
    static func registerBundledFonts() {
        let types = ["ttf", "otf"]
        var urls: [URL] = []
        for type in types {
            urls += Bundle.main.urls(forResourcesWithExtension: type, subdirectory: "Fonts") ?? []
            urls += Bundle.main.urls(forResourcesWithExtension: type, subdirectory: nil) ?? []
        }
        for url in urls {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}

// One sheet with each token and each typeface.
// Open it with the yap.debug.theme hook. Check dark and light by eye.
struct NothingSpecimenView: View {
    // Name, colour, dark hex, light hex. The hex text proves close values.
    private struct Swatch {
        var name: String
        var color: Color
        var darkHex: String
        var lightHex: String
    }
    private let swatches: [Swatch] = [
        Swatch(name: "ground", color: NothingColor.ground, darkHex: "121212", lightHex: "F4F4F2"),
        Swatch(name: "panel", color: NothingColor.panel, darkHex: "1C1C1C", lightHex: "FFFFFF"),
        Swatch(name: "panelAlt", color: NothingColor.panelAlt, darkHex: "181818", lightHex: "FBFBFA"),
        Swatch(name: "card", color: NothingColor.card, darkHex: "292929", lightHex: "F2F2EF"),
        Swatch(name: "cardAlt", color: NothingColor.cardAlt, darkHex: "232323", lightHex: "F6F6F3"),
        Swatch(name: "cardHover", color: NothingColor.cardHover, darkHex: "2E2E2E", lightHex: "EAEAE6"),
        Swatch(name: "ink", color: NothingColor.ink, darkHex: "F2F2F2", lightHex: "1C1C1C"),
        Swatch(name: "soft", color: NothingColor.soft, darkHex: "9B9B9B", lightHex: "6B6B68"),
        Swatch(name: "faint", color: NothingColor.faint, darkHex: "6E6E6E", lightHex: "8F8F8A"),
        Swatch(name: "line", color: NothingColor.line, darkHex: "3A3A3A", lightHex: "D9D9D6"),
        Swatch(name: "lineSoft", color: NothingColor.lineSoft, darkHex: "2C2C2C", lightHex: "E4E4E1"),
        Swatch(name: "accent", color: NothingColor.accent, darkHex: "FFC700", lightHex: "E0A800"),
        Swatch(name: "accentText", color: NothingColor.accentText, darkHex: "FFC700", lightHex: "8A6D00"),
        Swatch(name: "accentSoft", color: NothingColor.accentSoft, darkHex: "FFC700/7", lightHex: "E0A800/10"),
        Swatch(name: "ready", color: NothingColor.ready, darkHex: "8AA88A", lightHex: "7BA05B"),
        Swatch(name: "alert", color: NothingColor.alert, darkHex: "FF9F0A", lightHex: "E67700"),
        Swatch(name: "chrome", color: NothingColor.chrome, darkHex: "1E1E1E", lightHex: "ECECEA")
    ]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Nothing theme specimen")
                    .font(NothingFont.display(30))
                    .foregroundStyle(NothingColor.ink)
                Text("Instrument Serif italic, for headings with emphasis")
                    .font(NothingFont.display(18, italic: true))
                    .foregroundStyle(NothingColor.soft)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                    ForEach(swatches, id: \.name) { swatch in
                        VStack(alignment: .leading, spacing: 4) {
                            RoundedRectangle(cornerRadius: NothingRadius.button)
                                .fill(swatch.color)
                                .frame(height: 36)
                                .overlay(RoundedRectangle(cornerRadius: NothingRadius.button)
                                    .strokeBorder(NothingColor.line, lineWidth: 1))
                            Text(swatch.name)
                                .font(NothingFont.mono(11))
                                .foregroundStyle(NothingColor.soft)
                            Text(scheme == .dark ? swatch.darkHex : swatch.lightHex)
                                .font(NothingFont.mono(10))
                                .foregroundStyle(NothingColor.faint)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Geist Regular — press the key to talk.")
                        .font(NothingFont.ui(15))
                    Text("Geist Medium — press the key to talk.")
                        .font(NothingFont.ui(15, weight: .medium))
                    Text("Geist SemiBold — press the key to talk.")
                        .font(NothingFont.ui(15, weight: .semibold))
                    Text("Geist Bold — press the key to talk.")
                        .font(NothingFont.ui(15, weight: .bold))
                    Text("Geist Mono — RIGHT COMMAND · AUTO · 14:32")
                        .font(NothingFont.mono(13))
                    Text("Geist Mono Medium — RIGHT COMMAND · AUTO · 14:32")
                        .font(NothingFont.mono(13, weight: .medium))
                    Text("Geist Mono SemiBold — TAP TO TALK")
                        .font(NothingFont.mono(13, weight: .semibold))
                }
                .foregroundStyle(NothingColor.ink)

                HStack(spacing: 16) {
                    Text("0:12")
                        .font(NothingFont.dot(28))
                        .foregroundStyle(NothingColor.accentText)
                    Text("2,847")
                        .font(NothingFont.dot(28))
                        .foregroundStyle(NothingColor.ink)
                    Text("01 / 08")
                        .font(NothingFont.dot(16))
                        .foregroundStyle(NothingColor.soft)
                }

                // The rail, card, and strip shapes at final radii.
                HStack(alignment: .center, spacing: 12) {
                    RoundedRectangle(cornerRadius: NothingRadius.panel)
                        .fill(NothingColor.card)
                        .frame(width: 150, height: 90)
                        .overlay(RoundedRectangle(cornerRadius: NothingRadius.panel)
                            .strokeBorder(NothingColor.line, lineWidth: 1))
                        .overlay(Text("panel 20").font(NothingFont.mono(11)).foregroundStyle(NothingColor.soft))
                    RoundedRectangle(cornerRadius: NothingRadius.card)
                        .fill(NothingColor.cardAlt)
                        .frame(width: 150, height: 90)
                        .overlay(RoundedRectangle(cornerRadius: NothingRadius.card)
                            .strokeBorder(NothingColor.line, lineWidth: 1))
                        .overlay(Text("card 14").font(NothingFont.mono(11)).foregroundStyle(NothingColor.soft))
                    RoundedRectangle(cornerRadius: NothingRadius.button)
                        .strokeBorder(NothingColor.accentText, lineWidth: 1)
                        .frame(width: 220, height: 44)
                        .overlay(Text("TAP TO TALK").font(NothingFont.dot(15)).foregroundStyle(NothingColor.accentText))
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Ground, not panel: the panel swatch must lift off the sheet.
        .background(NothingColor.ground)
        // Pin the sheet size. A bare ScrollView collapses in a plain window.
        .frame(width: 720, height: 720)
    }
}
