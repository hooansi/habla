import SwiftUI
import AppKit

/// Support window of this fork. The upstream Tip Jar uses StoreKit products of
/// the upstream App Store account. Those products do not exist for this fork.
/// This fork has no payment code. Do not add StoreKit code to this view.
/// The view shows only links to the upstream project.
struct SupportSettingsView: View {
    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                Image(systemName: "heart.fill")
                    .font(.system(size: 36))
                    .iconTint(.pink)
                Text("Support YapToText")
                    .font(.title2.weight(.semibold))
                Text("This build is a private fork. In-app tips are off. The upstream project accepts support on its own pages.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 8) {
                Link("Upstream project on GitHub", destination: SupportLinks.repo)
                Link("Report an upstream issue", destination: SupportLinks.issues)
                Link("Upstream releases", destination: SupportLinks.releases)
            }
            .font(.callout)

            HStack {
                Spacer()
                Button("Close") {
                    SupportWindowController.shared.close()
                }
                .buttonStyle(.solidSecondary)
                .keyboardShortcut(.cancelAction)
            }
        }
        .frame(width: 480)
        .padding(20)
    }
}
