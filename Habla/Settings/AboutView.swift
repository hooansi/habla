import SwiftUI
import AppKit

struct AboutView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        SettingsPage {
            hero
            changelogRow
            fork
            story
            communityRow
            diagnosticsRow
        }
    }

    // MARK: Changelog

    @State private var showChangelog = false
    private var changelogRow: some View {
        Button { showChangelog = true } label: {
            HStack(spacing: Space.m) {
                Image(systemName: "sparkles").foregroundStyle(NothingColor.soft).frame(width: 22)
                Text("View Changelog")
                    .font(NothingFont.ui(13)).foregroundStyle(NothingColor.ink)
                Spacer(minLength: 0)
                Text(Changelog.currentVersion)
                    .font(NothingFont.mono(10.5)).foregroundStyle(NothingColor.faint)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(NothingColor.faint)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(Metrics.cardPad)
        .flatCardSurface()
        .popover(isPresented: $showChangelog, arrowEdge: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("What's new").font(NothingFont.ui(15, weight: .semibold)).foregroundStyle(NothingColor.ink)
                    ForEach(Changelog.entries) { entry in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(entry.version).font(NothingFont.ui(13, weight: .semibold)).foregroundStyle(NothingColor.ink)
                            ForEach(entry.texts, id: \.self) { point in
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text("\u{2022}").foregroundStyle(NothingColor.faint)
                                    ChangelogPoint(text: point)
                                }
                            }
                        }
                    }
                }
                .padding(16)
                .frame(minWidth: 300, idealWidth: 380, maxWidth: 440, alignment: .leading)
            }
            .frame(maxHeight: 460)
            // Opaque ground behind the text. Without it the popover shows the
            // system vibrancy material and the window text behind it bleeds
            // through the changelog (QA3 082).
            .background(NothingColor.panel)
        }
        .accessibilityLabel("View changelog, current version \(Changelog.currentVersion)")
    }

    // MARK: Hero

    private var hero: some View {
        VStack(spacing: 12) {
            AboutHero()
            VStack(spacing: 4) {
                Text("Habla").font(NothingFont.ui(28, weight: .semibold)).foregroundStyle(NothingColor.ink)
                Text("Version \(version) (\(build))")
                    .font(NothingFont.mono(11)).foregroundStyle(NothingColor.faint).monospacedDigit()
                Text("Bundle version. Fork release tags are listed in the changelog.")
                    .font(NothingFont.mono(10.5)).foregroundStyle(NothingColor.faint)
                    .multilineTextAlignment(.center)
            }
            Text("Free, local, private dictation for Mac. Speech and cleanup run on your Mac.")
                .font(NothingFont.ui(13)).foregroundStyle(NothingColor.soft)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: This fork

    private var fork: some View {
        CardSection("This fork") {
            Text("Habla is a fork. Ryleigh Newman made the first version. This fork keeps the same dictation core. It changes the speed, the sound, and the defaults.")
                .font(NothingFont.ui(13)).foregroundStyle(NothingColor.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text("Text lands faster. The app transcribes finished chunks at your pauses. On a build with the bundled models, the speech encoder runs on the Neural Engine.")
                .font(NothingFont.ui(13)).foregroundStyle(NothingColor.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text("Music keeps playing. The app muffles other sound while you dictate. It does not pause the music.")
                .font(NothingFont.ui(13)).foregroundStyle(NothingColor.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text("The defaults are simple. The app saves no audio on a fresh install. It keeps text history only. Model downloads have a fixed version and a checked hash.")
                .font(NothingFont.ui(13)).foregroundStyle(NothingColor.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text("The app lives in the menu bar. Close the window and the Dock icon goes away. Speech and cleanup run on your Mac. The only download is a model download that you start.")
                .font(NothingFont.ui(13)).foregroundStyle(NothingColor.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text("Habla is free software under GPL-3.0. The source of this fork is at hooansi/habla on GitHub.")
                .font(NothingFont.ui(13)).foregroundStyle(NothingColor.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Why Habla exists

    private var story: some View {
        CardSection("Why Habla exists") {
            Text("Ryleigh Newman built the first version of Habla as an accessibility tool. Newman depends on dictation apps because typing is extremely difficult. Dictation is a need, not a convenience.")
                .font(NothingFont.ui(13)).foregroundStyle(NothingColor.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text("The existing apps out there were either expensive, missing important features, or not really built for the people using them.")
                .font(NothingFont.ui(13)).foregroundStyle(NothingColor.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text("The goal: a free dictation app that runs fully on device. This fork keeps that goal. Send problem reports and suggestions to the fork on GitHub: hooansi/habla.")
                .font(NothingFont.ui(13)).foregroundStyle(NothingColor.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text("Ryleigh Newman, original author").font(NothingFont.ui(13, weight: .semibold)).foregroundStyle(NothingColor.ink)
                .padding(.top, 4)
        }
    }

    private var communityRow: some View {
        HStack(spacing: Space.m) {
            Image(systemName: "person.2.fill").foregroundStyle(NothingColor.soft).frame(width: 22)
            Text("To everyone who suggested features, tested rough builds, and said exactly where it hurt: this app is shaped by you. Without this community, Habla would not exist. Thank you.")
                .font(NothingFont.ui(13)).foregroundStyle(NothingColor.ink).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(Metrics.cardPad)
        .flatCardSurface()
    }

    @State private var diagnosticsCopied = false
    @State private var diagnosticsCopyFailed = false
    private var diagnosticsRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: Space.m) {
                Image(systemName: "stethoscope").foregroundStyle(NothingColor.soft).frame(width: 22)
                Text("Something misbehaving? Copy a diagnostics report (Mac model, versions, model setup, latency stats - no transcript text) for a bug report.")
                    .font(NothingFont.ui(13)).foregroundStyle(NothingColor.ink).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Space.m)
                Button(diagnosticsCopied ? "Copied!" : "Copy Diagnostics") {
                    if Diagnostics.copyToClipboard(state: state) {
                        diagnosticsCopied = true
                        diagnosticsCopyFailed = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { diagnosticsCopied = false }
                    } else {
                        diagnosticsCopyFailed = true
                        diagnosticsCopied = false
                    }
                }
                .buttonStyle(FlatSmallButtonStyle())
            }
            if diagnosticsCopied {
                Caption("Diagnostics copied to the clipboard.")
            }
            if diagnosticsCopyFailed {
                Caption("Could not copy the diagnostics report. Try again.")
                    .foregroundStyle(NothingColor.alert)
            }
        }
        .padding(Metrics.cardPad)
        .flatCardSurface()
    }

    // MARK: Version helpers

    private var version: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0"
    }

    private var build: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "1"
    }

}

/// The About hero: the Habla dot-waveform mark alive (a soft emphasis wave travels across
/// its dots) - no enclosing disc and no glow, just the mark itself.
private struct AboutHero: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    var body: some View {
        // 10fps is plenty for the slow emphasis wave; the full display rate was pure
        // waste while the About pane is open.
        TimelineView(.animation(minimumInterval: 1.0 / 10.0, paused: reduceMotion || activeState == .inactive)) { _ in
            AnimatedMark(size: 84, tint: NothingColor.ink)
                .frame(width: 104, height: 104)
                .accessibilityHidden(true)
        }
    }
}
