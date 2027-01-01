import AppUIKit
import HotkeyService
import SwiftUI

struct SettingsHotkeysPanel: View {
    @EnvironmentObject private var coordinator: AppCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OFSettingsGroup(
                title: OffsendStrings.settingsTabHotkeys,
                hint: OffsendStrings.onboardingHotkeysSubtitle
            ) {
                OFSettingsRow(label: OffsendStrings.settingsHotkeySafePaste, hint: nil) {
                    recorder(.safePaste, title: OffsendStrings.settingsHotkeySafePaste)
                }
                OFSettingsGroupDivider()
                OFSettingsRow(
                    label: OffsendStrings.settingsHotkeyDirectMaskAndPaste,
                    hint: OffsendStrings.settingsHotkeyDirectHint
                ) {
                    recorder(.directMaskAndPaste, title: OffsendStrings.settingsHotkeyDirectMaskAndPaste)
                }
                OFSettingsGroupDivider()
                OFSettingsRow(label: OffsendStrings.settingsHotkeyRestorePlaceholders, hint: nil) {
                    recorder(.restorePlaceholders, title: OffsendStrings.settingsHotkeyRestorePlaceholders)
                }
            }

            OFSettingsGroup(title: OffsendStrings.settingsHotkeysPopupSection, hint: OffsendStrings.settingsHotkeysPopupHint) {
                OFSettingsRow(label: OffsendStrings.settingsHotkeysMaskAndPaste, hint: nil) {
                    OFKeyCap(text: "↩")
                }
                OFSettingsGroupDivider()
                OFSettingsRow(label: OffsendStrings.settingsHotkeysPasteOriginal, hint: nil) {
                    HStack(spacing: 4) {
                        OFKeyCap(text: "⌥")
                        OFKeyCap(text: "↩")
                    }
                }
                OFSettingsGroupDivider()
                OFSettingsRow(label: OffsendStrings.settingsHotkeysCancel, hint: nil) {
                    OFKeyCap(text: "esc")
                }
            }

            HStack {
                Spacer()
                OFCompactButton(title: OffsendStrings.settingsResetToDefaults, variant: .ghost) {
                    coordinator.hotkeyService.resetDefaults()
                }
            }
        }
    }

    private func recorder(_ kind: HotkeyKind, title: String) -> some View {
        HotkeyShortcutRecorder(kind, title: title, conflictMessage: OffsendStrings.settingsHotkeyConflict)
    }
}
