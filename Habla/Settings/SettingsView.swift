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
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach(SettingsTab.allCases) { settingsTab in
                    tabChip(settingsTab)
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
        .navigationTitle("Settings")
    }

    /// One flat tab chip: selected one filled one step up with a checkmark.
    private func tabChip(_ settingsTab: SettingsTab) -> some View {
        let selected = tab == settingsTab
        return Button { tab = settingsTab } label: {
            HStack(spacing: 5) {
                Image(systemName: "checkmark").font(.system(size: 9, weight: .semibold)).frame(width: 12).opacity(selected ? 1 : 0)
                Text(settingsTab.label)
            }
            .font(NothingFont.ui(12.5, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected ? NothingColor.ink : NothingColor.soft)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: NothingRadius.button, style: .continuous)
                .fill(selected ? NothingColor.cardHover : NothingColor.cardAlt))
            .overlay(RoundedRectangle(cornerRadius: NothingRadius.button, style: .continuous)
                .strokeBorder(selected ? NothingColor.line : NothingColor.lineSoft, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: NothingRadius.button, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(settingsTab.label)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
