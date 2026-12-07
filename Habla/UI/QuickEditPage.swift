import SwiftUI

/// The dedicated "Quick Edit" page: everything about editing text by voice - the key
/// and whether it is on, spoken corrections after a dictation, where the pop-up appears,
/// the model that applies the edits, and how the flow works.
struct QuickEditPage: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var settings = state.settings
        ScrollView {
            VStack(alignment: .leading, spacing: Space.l) {
                CardSection("How it works", subtitle: "Select text anywhere, press your Quick Edit key, and say the change.") {
                    QuickEditTutorial.QuickEditDemo()
                    Caption("Works with rewrites (\u{201C}make this formal\u{201D}), fixes (\u{201C}capitalize this\u{201D}), and \u{201C}add this to my dictionary\u{201D} to teach spellings forever.")
                }

                CardSection("Key") {
                    Toggle("Quick Edit key", isOn: Binding(
                        get: { settings.quickEditTrigger != .off },
                        set: { on in
                            settings.quickEditTrigger = on ? settings.quickEditPreferredTrigger : .off
                            AppDelegate.shared?.reloadQuickEditKey()
                        }))
                        .toggleStyle(.switch).controlSize(.small)
                    if settings.quickEditTrigger != .off {
                        SubOptions {
                            AdaptiveRow {
                                HStack(spacing: 8) {
                                    Image(systemName: "pencil.line").font(.caption).iconTint(Color.accentColor).frame(width: 16)
                                    Text("Responds to")
                                    Picker("Responds to", selection: $settings.quickEditTrigger) {
                                        ForEach(ModifierTrigger.allCases.filter { $0 != .off }) { Text($0.label).tag($0) }
                                    }
                                    .labelsHidden().fixedSize()
                                    .onChange(of: settings.quickEditTrigger) {
                                        if settings.quickEditTrigger != .off { settings.quickEditPreferredTrigger = settings.quickEditTrigger }
                                        AppDelegate.shared?.reloadQuickEditKey()
                                    }
                                }
                            } trailing: {
                                ModifierKeyRecorderField(key: $settings.quickEditTriggerKey, role: .quickEdit, onTurnOff: {
                                    settings.quickEditTrigger = .off
                                    AppDelegate.shared?.reloadQuickEditKey()
                                })
                                    .frame(width: 156, height: 24)
                                    .onChange(of: settings.quickEditTriggerKey) { AppDelegate.shared?.reloadQuickEditKey() }
                            }
                            Caption(settings.quickEditTrigger == .pushToTalk
                                    ? "Hold the key while you speak the change; release to apply. Press Escape to cancel a running edit."
                                    : "Tap to start listening, tap again to apply. Press Escape to cancel a running edit.")
                        }
                    } else {
                        SubOptions {
                            Caption("Turn it on to edit selected text by voice with a key press.")
                        }
                    }
                }

                CardSection("Corrections by voice") {
                    Toggle("Fix a dictation by speaking again", isOn: $settings.quickEditDetection)
                        .toggleStyle(.switch).controlSize(.small)
                    SubOptions {
                        Caption(settings.quickEditDetection
                                ? "Right after text lands, \u{201C}scratch that\u{201D} removes it and \u{201C}replace X with Y\u{201D} fixes it, no key needed. Only an exact whole phrase counts, within 30 seconds."
                                : "Spoken phrases like \u{201C}scratch that\u{201D} are inserted as ordinary text.")
                        if settings.quickEditDetection, !settings.autoInsert {
                            Caption("Needs Insert text automatically, which is off on the Dictation page.")
                        }
                    }
                }

                CardSection("Position") {
                    AdaptiveRow {
                        HStack(spacing: 8) {
                            Image(systemName: "rectangle.bottomthird.inset.filled").font(.caption).iconTint(Color.accentColor).frame(width: 16)
                            Text("Pop-up opens at")
                            Picker("Pop-up opens at", selection: $settings.quickEditPosition) {
                                ForEach(PanelPosition.allCases) { Text($0.label).tag($0) }
                            }
                            .labelsHidden().fixedSize()
                            .onChange(of: settings.quickEditPosition) {
                                settings.quickEditDraggedX = nil
                                settings.quickEditDraggedY = nil
                                if QuickEditWindow.shared.isPreviewing { QuickEditWindow.shared.preview() }
                            }
                        }
                    } trailing: {
                        Button("Show pop-up") { QuickEditWindow.shared.preview() }
                            .buttonStyle(.solidSecondary).controlSize(.small)
                    }
                    Toggle("Snap back to this position", isOn: $settings.quickEditSnapsBack)
                        .toggleStyle(.switch).controlSize(.small)
                    SubOptions {
                        Caption(settings.quickEditSnapsBack
                                ? "The pop-up opens here every time, even after you drag it."
                                : "The pop-up stays wherever you drag it, across edits and launches.")
                        if !settings.quickEditSnapsBack, settings.quickEditDraggedX != nil {
                            Button("Reset position") {
                                settings.quickEditDraggedX = nil
                                settings.quickEditDraggedY = nil
                                if QuickEditWindow.shared.isPreviewing { QuickEditWindow.shared.preview() }
                            }
                            .buttonStyle(.solidSecondary).controlSize(.small)
                        }
                    }
                }

                CardSection("Pop-up") {
                    // The real card, cycling listening -> applying -> done. The theme is
                    // fixed black with a grey wave. No color control exists.
                    QuickEditPopupPreview(settings: settings)
                }

                CardSection("Intelligence") {
                    // Only models that are actually ON DISK are offered - picking a model
                    // that isn't downloaded would silently fall back and confuse.
                    let downloaded = state.models.languageModels.filter {
                        state.models.downloads.localURL(for: $0) != nil
                    }
                    Picker("Model for edits", selection: Binding(
                        get: {
                            let id = settings.quickEditModelID ?? ""
                            return downloaded.contains(where: { $0.id == id }) ? id : ""
                        },
                        set: { settings.quickEditModelID = $0.isEmpty ? nil : $0 })) {
                        Text("Same as dictation").tag("")
                        ForEach(downloaded) { model in
                            Text(model.displayName).tag(model.id)
                        }
                    }
                    SubOptions {
                        Caption(settings.quickEditModelID == nil
                                ? "Edits use the same on-device model as dictation cleanup."
                                : "Edits use this model; dictation cleanup keeps its own.")
                        LinkCaption("Want a different model? [Download more in AI Models](yap://models).")
                    }
                }
            }
            .padding(Space.l)
            .frame(maxWidth: Metrics.pageWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Quick Edit")
    }
}
