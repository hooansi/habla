import SwiftUI
import AppKit

struct AboutView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        SettingsPage {
            hero
            changelogRow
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
            }
            Text("A free, open-source accessibility tool that runs entirely on your Mac.")
                .font(NothingFont.ui(13)).foregroundStyle(NothingColor.soft)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Why did I build this?

    private var story: some View {
        CardSection("Why did I build this?") {
            Text("I built Habla as an accessibility tool, simply because I needed one. My hands don't work that well, which makes typing extremely difficult, so I'm dependent on dictation apps.")
                .font(NothingFont.ui(13)).foregroundStyle(NothingColor.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text("The existing apps out there were either expensive, missing important features, or not really built for the people using them.")
                .font(NothingFont.ui(13)).foregroundStyle(NothingColor.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text("So I made the dictation app of my dreams: free, fully on device, and endlessly customizable. I hope it's helpful for you too. If you run into any problems, or have suggestions, please let me know.")
                .font(NothingFont.ui(13)).foregroundStyle(NothingColor.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text("Ryleigh Newman").font(NothingFont.ui(13, weight: .semibold)).foregroundStyle(NothingColor.ink)
                .padding(.top, 4)
        }
    }

    private var communityRow: some View {
        HStack(spacing: Space.m) {
            Image(systemName: "person.2.fill").foregroundStyle(NothingColor.soft).frame(width: 22)
            Text("To everyone who suggested features, tested rough builds, and told me exactly where it hurt: this app is shaped by you. Without this community, Habla wouldn't exist. Thank you.")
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
