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
        .navigationTitle("About")
    }

    // MARK: Changelog

    @State private var showChangelog = false
    private var changelogRow: some View {
        Button { showChangelog = true } label: {
            HStack(spacing: Space.m) {
                Image(systemName: "sparkles").iconTint(Color.accentColor).frame(width: 22)
                Text("View Changelog")
                    .font(.callout)
                Spacer(minLength: 0)
                Text(Changelog.currentVersion)
                    .font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(Metrics.cardPad)
        .yapGlass(in: RoundedRectangle(cornerRadius: Metrics.sectionRadius, style: .continuous))
        .popover(isPresented: $showChangelog, arrowEdge: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("What's new").font(.headline)
                    ForEach(Changelog.entries) { entry in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(entry.version).font(.subheadline.weight(.semibold))
                            ForEach(entry.texts, id: \.self) { point in
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text("\u{2022}").foregroundStyle(.secondary)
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
        }
        .accessibilityLabel("View changelog, current version \(Changelog.currentVersion)")
    }

    // MARK: Hero

    private var hero: some View {
        VStack(spacing: 12) {
            AboutHero()
            VStack(spacing: 4) {
                Text("Habla").font(.largeTitle)
                Text("Version \(version) (\(build))")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Text("A free, open-source accessibility tool that runs entirely on your Mac.")
                .font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    // MARK: Why did I build this?

    private var story: some View {
        CardSection("Why did I build this?") {
            Text("I built Habla as an accessibility tool, simply because I needed one. My hands don't work that well, which makes typing extremely difficult, so I'm dependent on dictation apps.")
                .fixedSize(horizontal: false, vertical: true)
            Text("The existing apps out there were either expensive, missing important features, or not really built for the people using them.")
                .fixedSize(horizontal: false, vertical: true)
            Text("So I made the dictation app of my dreams: free, fully on device, and endlessly customizable. I hope it's helpful for you too. If you run into any problems, or have suggestions, please let me know.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Ryleigh Newman").font(.callout.weight(.semibold))
                .padding(.top, 4)
        }
    }

    private var communityRow: some View {
        HStack(spacing: Space.m) {
            Image(systemName: "person.2.fill").iconTint(.orange).frame(width: 22)
            Text("To everyone who suggested features, tested rough builds, and told me exactly where it hurt: this app is shaped by you. Without this community, Habla wouldn't exist. Thank you.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(Metrics.cardPad)
        .yapGlass(in: RoundedRectangle(cornerRadius: Metrics.sectionRadius, style: .continuous))
    }

    @State private var diagnosticsCopied = false
    private var diagnosticsRow: some View {
        HStack(spacing: Space.m) {
            Image(systemName: "stethoscope").iconTint(Color.accentColor).frame(width: 22)
            Text("Something misbehaving? Copy a diagnostics report (Mac model, versions, model setup, latency stats - no transcript text) for a bug report.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.m)
            Button(diagnosticsCopied ? "Copied!" : "Copy Diagnostics") {
                Diagnostics.copyToClipboard(state: state)
                diagnosticsCopied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { diagnosticsCopied = false }
            }
            .buttonStyle(.solidSecondary).controlSize(.small)
        }
        .padding(Metrics.cardPad)
        .yapGlass(in: RoundedRectangle(cornerRadius: Metrics.sectionRadius, style: .continuous))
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
/// its dots) over a soft accent glow - no enclosing disc, just the mark itself.
private struct AboutHero: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    var body: some View {
        // 15fps is plenty for a ~7.85s glow pulse feeding a blur recomposite; the full display rate
        // was pure waste while the About pane is open.
        TimelineView(.animation(minimumInterval: 1.0 / 10.0, paused: reduceMotion || activeState == .inactive)) { timeline in
            let t = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
            let glow = 0.5 + 0.5 * sin(t * 0.8)
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.14 + 0.10 * glow))
                    .frame(width: 116, height: 116)
                    .blur(radius: 28)
                AnimatedMark(size: 84, tint: .accentColor)
            }
            .frame(width: 104, height: 104)
        }
    }
}
