import SwiftUI

/// The Settings page, shown inside the main window (not a separate popup). Uses a segmented Picker (not a TabView) over a switch of section views. Modes live in the sidebar
/// and History in a toolbar sheet, so this page is just preferences.
struct SettingsView: View {
    @Binding var tab: SettingsTab
    /// Open one page with no rail item. Nil hides the index.
    var onOpenPage: ((AppDestination) -> Void)?

    init(tab: Binding<SettingsTab> = .constant(.general),
         onOpenPage: ((AppDestination) -> Void)? = nil) {
        self._tab = tab
        self.onOpenPage = onOpenPage
    }

    enum SettingsTab: String, CaseIterable, Identifiable {
        case general = "General"
        case advanced = "Advanced"
        case about = "About"
        var id: String { rawValue }
        var label: String {
            switch self {
            case .general: return String(localized: "General")
            case .advanced: return String(localized: "Advanced")
            case .about: return String(localized: "About")
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // One link per hidden page. Remove this index in the Engine diff.
            if let onOpenPage {
                VStack(alignment: .leading, spacing: 2) {
                    Text("More pages")
                        .font(NothingFont.mono(10, weight: .medium))
                        .tracking(1)
                        .foregroundStyle(NothingColor.faint)
                        .padding(.horizontal, 4)
                        .padding(.bottom, 4)
                    ForEach(ContentView.moreDestinations) { dest in
                        Button { onOpenPage(dest) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: dest.icon).font(.system(size: 14)).frame(width: 18)
                                Text(dest.label).font(NothingFont.ui(13.5, weight: .medium))
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(NothingColor.faint)
                            }
                            .foregroundStyle(NothingColor.ink)
                            .padding(.horizontal, 10)
                            .frame(height: 36)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(dest.label)
                    }
                }
                .frame(maxWidth: Metrics.pageWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.top, 14)
            }
            // Modern capsule chips instead of the legacy segmented Picker.
            CapsuleSegments(options: SettingsTab.allCases.map { ($0, $0.label) },
                            selection: $tab, font: .callout)
                .accessibilityLabel("Settings section")
                .padding(.top, 14)
                .padding(.bottom, 10)

            Group {
                switch tab {
                case .general: GeneralSettingsView()
                case .advanced: AdvancedSettingsView()
                case .about: AboutView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Settings")
    }
}
