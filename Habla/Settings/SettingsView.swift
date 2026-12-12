import SwiftUI

/// The Settings page, shown inside the main window (not a separate popup).
/// Flat tab chips over a switch of section views. Modes live in the sidebar
/// and History in a toolbar sheet, so this page is just preferences - now
/// including the engine pages (dictation keys and behavior in General,
/// Quick Edit in Advanced, models and energy as their own tabs).
struct SettingsView: View {
    @Binding var tab: SettingsTab

    init(tab: Binding<SettingsTab> = .constant(.general)) {
        self._tab = tab
    }

    enum SettingsTab: String, CaseIterable, Identifiable {
        case general = "General"
        case advanced = "Advanced"
        case models = "AI Models"
        case energy = "Energy"
        case about = "About"
        var id: String { rawValue }
        var label: String {
            switch self {
            case .general: return String(localized: "General")
            case .advanced: return String(localized: "Advanced")
            case .models: return String(localized: "AI Models")
            case .energy: return String(localized: "Energy")
            case .about: return String(localized: "About")
            }
        }
        /// The tab to show at launch: the saved raw value, else General.
        static func restored(fromRaw raw: String?) -> SettingsTab {
            raw.flatMap(SettingsTab.init(rawValue:)) ?? .general
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach(SettingsTab.allCases) { settingsTab in
                    FlatChip(label: settingsTab.label, selected: tab == settingsTab) { tab = settingsTab }
                }
                Spacer()
            }
            // Same column and side padding as the settings cards below.
            .padding(.horizontal, 20)
            .frame(maxWidth: Metrics.pageWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Group {
                switch tab {
                case .general: GeneralSettingsView()
                case .advanced: AdvancedSettingsView()
                case .models: ModelsSettingsView()
                case .energy: EnergySettingsView()
                case .about: AboutView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

}
