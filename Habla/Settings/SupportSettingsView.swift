import SwiftUI
import AppKit

/// Support window of this fork. This fork has no payment or StoreKit code.
/// The view shows links to the project repository on GitHub.
struct SupportSettingsView: View {
    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                Image(systemName: "heart.fill")
                    .font(.system(size: 36))
                    .iconTint(.pink)
                Text("Support Habla")
                    .font(.title2.weight(.semibold))
                Text("This build is a private fork with no in-app tips.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 8) {
                Link("Habla on GitHub", destination: SupportLinks.repo)
                Link("Report an issue", destination: SupportLinks.issues)
                Link("Releases", destination: SupportLinks.releases)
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
